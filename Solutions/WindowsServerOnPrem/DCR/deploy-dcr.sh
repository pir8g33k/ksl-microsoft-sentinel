#!/usr/bin/env bash
# Deploys the on-prem Windows DCRs and associates every Windows Arc machine in a resource group (Azure CLI).
#
# Usage:
#   ./deploy-dcr.sh <dcr-resource-group> <workspace-resource-id> <arc-resource-group> [--with-system-app] [--skip-agent]
#
#   --with-system-app  also deploy and associate the System/Application DCR (Event table)
#   --skip-agent       AMA is already installed on the servers (for example by Azure Policy)
#
# Example:
#   ./deploy-dcr.sh rg-sentinel \
#     /subscriptions/<sub>/resourceGroups/rg-sentinel/providers/Microsoft.OperationalInsights/workspaces/law-sentinel \
#     rg-arc-servers --with-system-app
set -euo pipefail

WITH_SYSAPP=false
INSTALL_AGENT=true
ARGS=()
for a in "$@"; do
  case "$a" in
    --with-system-app) WITH_SYSAPP=true ;;
    --skip-agent) INSTALL_AGENT=false ;;
    *) ARGS+=("$a") ;;
  esac
done
DCR_RG="${ARGS[0]:?DCR resource group}"
WS_ID="${ARGS[1]:?workspace resource id}"
ARC_RG="${ARGS[2]:?Arc machines resource group}"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "Deploying Security DCR to $DCR_RG"
DCR_IDS=("$(az deployment group create -g "$DCR_RG" \
  --template-file "$DIR/dcr-windows-security-onprem.json" \
  --parameters workspaceResourceId="$WS_ID" \
  --query properties.outputs.dataCollectionRuleId.value -o tsv)")

if $WITH_SYSAPP; then
  echo "Deploying System/Application DCR to $DCR_RG"
  DCR_IDS+=("$(az deployment group create -g "$DCR_RG" \
    --template-file "$DIR/dcr-windows-system-application.json" \
    --parameters workspaceResourceId="$WS_ID" \
    --query properties.outputs.dataCollectionRuleId.value -o tsv)")
fi
printf 'DCR: %s\n' "${DCR_IDS[@]}"
IDS_JSON=$(printf '%s\n' "${DCR_IDS[@]}" | python3 -c 'import json,sys; print(json.dumps([l.strip() for l in sys.stdin if l.strip()]))')

MACHINES=$(az resource list -g "$ARC_RG" --resource-type Microsoft.HybridCompute/machines \
  --query "[?properties.osType=='windows' || properties.osType=='Windows'].name" -o tsv)
if [[ -z "$MACHINES" ]]; then
  echo "No Windows Arc machines found in $ARC_RG. Onboard them first (Arc/Install-ArcAgent.ps1)." >&2
  exit 1
fi

for M in $MACHINES; do
  echo "Associating $M (install AMA: $INSTALL_AGENT)"
  az deployment group create -g "$ARC_RG" \
    --name "dcra-${M:0:50}" \
    --template-file "$DIR/dcr-association-arc.json" \
    --parameters machineName="$M" dataCollectionRuleIds="$IDS_JSON" installAgent="$INSTALL_AGENT" \
    -o none
done

echo "Done. Allow 10-20 minutes for the first events, then run the validation queries in docs/DEPLOYMENT.md (Step 7)."
echo "For new servers, assign the Azure Policy in Policy/ so they are covered automatically."
