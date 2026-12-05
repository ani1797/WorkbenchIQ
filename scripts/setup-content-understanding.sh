#!/usr/bin/env bash
# One-time, idempotent setup of Content Understanding on the shared hub account:
#  1. registers the default model deployments (PATCH /contentunderstanding/defaults) and verifies with a GET;
#  2. creates the custom analyzers the app expects (the app does not create them itself).
# Uses your `az login` (needs Cognitive Services Contributor on the hub account).
# Note: the hub is shared. The analyzer IDs are hard-coded in app/personas.py (no per-app prefix possible
# without code changes); they are camelCase names such as underwritingAnalyzer / mortgageDocAnalyzer.
set -euo pipefail
cd "$(dirname "$0")/.."
SUB="${AZURE_SUBSCRIPTION_ID:-}"
az() { if [ -n "$SUB" ]; then command az "$@" --subscription "$SUB"; else command az "$@"; fi; }

CU_ENDPOINT="${CU_ENDPOINT:-https://aif-hub-eastus2-35a54.services.ai.azure.com}"
CU_ENDPOINT="${CU_ENDPOINT%/}"
CU_API="2025-11-01"
URL="$CU_ENDPOINT/contentunderstanding/defaults?api-version=$CU_API"

az rest --method patch --url "$URL" --resource https://cognitiveservices.azure.com \
  --headers "Content-Type=application/merge-patch+json" \
  --body '{"modelDeployments":{"gpt-4.1":"gpt-4.1","gpt-4.1-mini":"gpt-4.1-mini","text-embedding-3-large":"text-embedding-3-large"}}' \
  --output none
echo "CU defaults now:"
az rest --method get --url "$URL" --resource https://cognitiveservices.azure.com --query modelDeployments -o json

if [ "${SKIP_ANALYZERS:-0}" = "1" ]; then exit 0; fi
export AZURE_CONTENT_UNDERSTANDING_ENDPOINT="$CU_ENDPOINT"
export AZURE_CONTENT_UNDERSTANDING_USE_AZURE_AD=true
export AZURE_CONTENT_UNDERSTANDING_API_VERSION="$CU_API"
UVRUN=(env -u VIRTUAL_ENV uv run --no-project --python 3.12 --with requests --with azure-identity --with python-dotenv --with pydantic)
for s in setup_persona_analyzers setup_automotive_analyzers setup_mortgage_analyzers setup_broker_analyzers; do
  echo "== $s"
  "${UVRUN[@]}" python "scripts/$s.py" || echo "WARNING: $s failed" >&2
done
