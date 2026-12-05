#!/usr/bin/env bash
# Deploys workbenchiq (web + api Container Apps, storage, identity, budget) as a deployment stack.
#
# Needs: `az login`, and these platform values:
#   PLATFORM_ACR, PLATFORM_ACR_RESOURCE_GROUP, PLATFORM_CONTAINER_APP_ENV_ID
# Optional: AZURE_SUBSCRIPTION_ID (passed to every az call; never runs `az account set`),
#   IMAGE_TAG (skip nothing, just names the images), SKIP_CU_SETUP=1 (skip Content Understanding defaults/analyzers),
#   SEED=1 (load the demo data again; by default it is loaded on the first deploy only),
#   BUDGET_EMAIL (defaults to the owner in .platform/request.yaml), OPENAI_API_VERSION.
#
# Secrets (API_KEY, AUTH_SECRET, the demo login) are generated with `openssl rand` on the first deploy only
# and afterwards read back from the existing Container App secrets, so redeploys never rotate them.
set -euo pipefail
cd "$(dirname "$0")/.."

SUB="${AZURE_SUBSCRIPTION_ID:-}"
az() { if [ -n "$SUB" ]; then command az "$@" --subscription "$SUB"; else command az "$@"; fi; }

req() { sed -n "s/^$1: *//p" .platform/request.yaml | head -1 | tr -d '"\r'; }
APP="$(req app)"; CLASS="$(req class)"; OWNER="$(req owner)"; LOCATION="${LOCATION:-$(req location)}"
LIFECYCLE="$(req review_on)"
RG="rg-${APP}-${CLASS}"; STACK="stack-${APP}-${CLASS}"
API_APP="ca-${APP}-api-${CLASS}"; WEB_APP="ca-${APP}-web-${CLASS}"

for v in PLATFORM_ACR PLATFORM_ACR_RESOURCE_GROUP PLATFORM_CONTAINER_APP_ENV_ID; do
  [ -n "${!v:-}" ] || { echo "missing $v" >&2; exit 1; }
done
[ -n "$LIFECYCLE" ] || { echo "review_on is missing from .platform/request.yaml" >&2; exit 1; }

# The platform creates the resource group. Create it only when missing (standalone use).
if [ "$(az group exists --name "$RG")" != "true" ]; then
  az group create --name "$RG" --location "$LOCATION" --output none \
    --tags app="$APP" class="$CLASS" owner="$OWNER" reviewOn="$LIFECYCLE" managedBy=bicep
fi

# --- stable secrets -----------------------------------------------------------------------------
existing_secret() { # $1 container app, $2 secret name
  az containerapp secret list --name "$1" --resource-group "$RG" --show-values \
    --query "[?name=='$2'].value | [0]" -o tsv 2>/dev/null | tr -d '\r' || true
}
API_KEY="$(existing_secret "$WEB_APP" api-key)"
AUTH_SECRET="$(existing_secret "$WEB_APP" auth-secret)"
AUTH_USER_1="$(existing_secret "$WEB_APP" auth-user-1)"
NEW_LOGIN=""
[ -n "$API_KEY" ] || API_KEY="$(openssl rand -hex 32)"
[ -n "$AUTH_SECRET" ] || AUTH_SECRET="$(openssl rand -hex 32)"
if [ -z "$AUTH_USER_1" ]; then
  NEW_LOGIN="demo:$(openssl rand -hex 12)"
  AUTH_USER_1="$NEW_LOGIN"
fi

# --- images -------------------------------------------------------------------------------------
TAG="${IMAGE_TAG:-$(git rev-parse --short HEAD 2>/dev/null || date -u +%Y%m%d%H%M%S)}"
if [ -z "${IMAGE_TAG:-}" ] && [ -n "$(git status --porcelain 2>/dev/null || true)" ]; then
  TAG="${TAG}-$(date -u +%Y%m%d%H%M%S)"   # uncommitted changes: make the tag unique
fi
# Build without streaming logs (the log stream crashes az on cp1252 Windows consoles) and poll the run instead.
acr_build() { # args: az acr build args (after --registry)
  local run status
  # The run id is only printed on stderr ("Queued a build with ID: xyz").
  run="$(az acr build --registry "$PLATFORM_ACR" --no-logs --no-wait "$@" 2>&1 | tr -d '' | sed -n 's/.*Queued a build with ID: *//p' | head -1)"
  [ -n "$run" ] || { echo "could not queue ACR build" >&2; return 1; }
  echo "ACR run $run ($1 $2)"
  while :; do
    status="$(az acr task show-run --registry "$PLATFORM_ACR" --run-id "$run" --query status -o tsv | tr -d '\r')"
    case "$status" in
      Succeeded) return 0 ;;
      Failed|Canceled|Error|Timeout) echo "ACR build $run: $status" >&2
        az acr task logs --registry "$PLATFORM_ACR" --run-id "$run" 2>&1 | tail -30 >&2 || true; return 1 ;;
    esac
    sleep 10
  done
}
acr_build --image "$APP-api:$TAG" -f Dockerfile.api .
acr_build --image "$APP-web:$TAG" -f frontend/Dockerfile --build-arg COMMIT_SHA="$TAG" frontend
API_IMAGE="$PLATFORM_ACR.azurecr.io/$APP-api:$TAG"
WEB_IMAGE="$PLATFORM_ACR.azurecr.io/$APP-web:$TAG"

# --- stack --------------------------------------------------------------------------------------
az stack group create --name "$STACK" --resource-group "$RG" \
  --template-file infra/main.bicep \
  --parameters owner="$OWNER" lifecycleDate="$LIFECYCLE" apiImage="$API_IMAGE" webImage="$WEB_IMAGE" \
    acrName="$PLATFORM_ACR" acrResourceGroup="$PLATFORM_ACR_RESOURCE_GROUP" \
    containerAppEnvironmentId="$PLATFORM_CONTAINER_APP_ENV_ID" \
    budgetContactEmail="${BUDGET_EMAIL:-$OWNER}" \
    openAiApiVersion="${OPENAI_API_VERSION:-2024-10-21}" \
    apiKey="$API_KEY" authSecret="$AUTH_SECRET" authUser1="$AUTH_USER_1" \
  --action-on-unmanage deleteAll --deny-settings-mode none --yes --output none

# --- Content Understanding defaults + analyzers (one-time, idempotent) --------------------------
if [ "${SKIP_CU_SETUP:-0}" != "1" ]; then
  bash scripts/setup-content-understanding.sh || echo "WARNING: Content Understanding setup failed; re-run scripts/setup-content-understanding.sh" >&2
fi

# --- demo data (first deploy, or SEED=1) --------------------------------------------------------
SEED_JOB="job-${APP}-seed"
if [ "${SEED:-auto}" = "1" ] || { [ "${SEED:-auto}" = "auto" ] && [ -z "$(az containerapp job execution list --name "$SEED_JOB" --resource-group "$RG" --query '[0].name' -o tsv 2>/dev/null | tr -d '\r')" ]; }; then
  exec_name="$(az containerapp job start --name "$SEED_JOB" --resource-group "$RG" --query name -o tsv | tr -d '\r')"
  echo "Seeding demo data ($SEED_JOB execution $exec_name)"
  for _ in $(seq 1 60); do
    st="$(az containerapp job execution show --name "$SEED_JOB" --resource-group "$RG" --job-execution-name "$exec_name" --query properties.status -o tsv | tr -d '\r')"
    case "$st" in
      Succeeded) echo "  seed: Succeeded"; break ;;
      Failed|Stopped|Degraded) echo "  seed: $st (az containerapp job logs show -n $SEED_JOB -g $RG --execution $exec_name --container seed)" >&2; break ;;
    esac
    sleep 10
  done
fi

URL="$(az stack group show --name "$STACK" --resource-group "$RG" --query "outputs.appUrl.value" -o tsv | tr -d '\r')"
echo "App URL: $URL"
if [ -n "$NEW_LOGIN" ]; then
  echo "Demo login (shown once, stored only as a Container App secret): ${NEW_LOGIN%%:*} / ${NEW_LOGIN#*:}"
fi
