#!/usr/bin/env bash
# Deploys the on-prem Linux Syslog DCR and associates every Linux Arc machine in a resource group (Azure CLI).
#
# Usage:
#   ./deploy-dcr.sh <dcr-resource-group> <workspace-resource-id> <arc-resource-group> [--skip-agent] [--exclude <name>]...
#
#   --skip-agent       AMA is already installed on the servers (for example by Azure Policy)
#   --exclude <name>   skip an Arc machine, for example a CEF/Syslog log forwarder that has its own DCR
#
# Example:
#   ./deploy-dcr.sh rg-sentinel \
#     /subscriptions/<sub>/resourceGroups/rg-sentinel/providers/Microsoft.OperationalInsights/workspaces/law-sentinel \
#     rg-arc-linux --exclude lnx-fwd01
set -euo pipefail

INSTALL_AGENT=true
EXCLUDE=()
ARGS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip-agent) INSTALL_AGENT=false ;;
    --exclude) EXCLUDE+=("${2:?--exclude needs a machine name}"); shift ;;
    *) ARGS+=("$1") ;;
  esac
  shift
done
DCR_RG="${ARGS[0]:?DCR resource group}"
WS_ID="${ARGS[1]:?workspace resource id}"
ARC_RG="${ARGS[2]:?Arc machines resource group}"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "Deploying Syslog DCR to $DCR_RG"
DCR_ID=$(az deployment group create -g "$DCR_RG" \
  --template-file "$DIR/dcr-syslog-linux-onprem.json" \
  --parameters workspaceResourceId="$WS_ID" \
  --query properties.outputs.dataCollectionRuleId.value -o tsv)
echo "DCR: $DCR_ID"

MACHINES=$(az resource list -g "$ARC_RG" --resource-type Microsoft.HybridCompute/machines \
  --query "[?properties.osType=='linux' || properties.osType=='Linux'].name" -o tsv)
if [[ -z "$MACHINES" ]]; then
  echo "No Linux Arc machines found in $ARC_RG. Onboard them first (Arc/Install-ArcAgent.sh)." >&2
  exit 1
fi

for M in $MACHINES; do
  if [[ " ${EXCLUDE[*]-} " == *" $M "* ]]; then
    echo "Skipping $M (excluded)"
    continue
  fi
  echo "Associating $M (install AMA: $INSTALL_AGENT)"
  az deployment group create -g "$ARC_RG" \
    --name "dcra-${M:0:50}" \
    --template-file "$DIR/dcr-association-arc.json" \
    --parameters machineName="$M" dataCollectionRuleIds="[\"$DCR_ID\"]" installAgent="$INSTALL_AGENT" \
    -o none
done

echo "Done. Allow 10-20 minutes for the first events, then run Server/Test-AmaCollection.sh on a server"
echo "and the validation queries in docs/DEPLOYMENT.md (Step 6)."
echo "For new servers, assign the Azure Policy in Policy/ so they are covered automatically."
