#!/usr/bin/env bash
# Tears the app down: deletes the deployment stack and everything it created, INCLUDING the storage account and all
# stored applications/files (data is wiped). Role assignments on the shared registry and hub are removed too.
# The resource group is created by the platform and is left in place (remove apps/workbenchiq.yaml there).
# Content Understanding analyzers on the shared hub account are NOT removed (delete them with
# scripts/setup_*_analyzers.py --delete if wanted).
set -euo pipefail
cd "$(dirname "$0")/.."
SUB="${AZURE_SUBSCRIPTION_ID:-}"
az() { if [ -n "$SUB" ]; then command az "$@" --subscription "$SUB"; else command az "$@"; fi; }
req() { sed -n "s/^$1: *//p" .platform/request.yaml | head -1 | tr -d '"\r'; }
APP="$(req app)"; CLASS="$(req class)"
RG="rg-${APP}-${CLASS}"; STACK="stack-${APP}-${CLASS}"
if [ "${1:-}" = "--dry-run" ]; then
  echo "would run: az stack group delete --name $STACK --resource-group $RG --action-on-unmanage deleteAll"
  az stack group show --name "$STACK" --resource-group "$RG" --query "resources[].id" -o tsv
  exit 0
fi
az stack group delete --name "$STACK" --resource-group "$RG" --action-on-unmanage deleteAll --yes
if [ "$(az group show --name "$RG" --query tags.managedBy -o tsv 2>/dev/null)" = "opentofu" ]; then
  echo "$RG is managed by the platform repo; remove apps/$APP.yaml there to delete it."
else
  az group delete --name "$RG" --yes
fi
