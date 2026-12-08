#!/usr/bin/env bash
# Deploys the Imperva CEF DCR (Path B) and associates it with the collector (Azure CLI).
#
# Usage:
#   ./deploy-dcr.sh <resource-group> <workspace-resource-id> <AzureVM|ArcServer> <collector-name> [collector-resource-group] [--skip-agent]
#
#   --skip-agent   AMA is already installed on the collector (for example by another solution)
#
# Example:
#   ./deploy-dcr.sh rg-sentinel \
#     /subscriptions/<sub>/resourceGroups/rg-sentinel/providers/Microsoft.OperationalInsights/workspaces/law-sentinel \
#     ArcServer imperva-collector-01 rg-arc-servers
set -euo pipefail

INSTALL_AGENT=true
ARGS=()
for a in "$@"; do
  if [[ "$a" == "--skip-agent" ]]; then INSTALL_AGENT=false; else ARGS+=("$a"); fi
done
RG="${ARGS[0]:?resource group}"
WS_ID="${ARGS[1]:?workspace resource id}"
TYPE="${ARGS[2]:?AzureVM or ArcServer}"
MACHINE="${ARGS[3]:?collector name}"
MACHINE_RG="${ARGS[4]:-$RG}"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "Deploying DCR to $RG"
DCR_ID=$(az deployment group create \
  --resource-group "$RG" \
  --template-file "$DIR/dcr-cef-imperva.json" \
  --parameters workspaceResourceId="$WS_ID" \
  --query properties.outputs.dataCollectionRuleId.value -o tsv)
echo "DCR: $DCR_ID"

echo "Associating $MACHINE ($TYPE) in $MACHINE_RG (install AMA: $INSTALL_AGENT)"
az deployment group create \
  --resource-group "$MACHINE_RG" \
  --template-file "$DIR/dcr-association.json" \
  --parameters machineType="$TYPE" machineName="$MACHINE" dataCollectionRuleId="$DCR_ID" installAgent="$INSTALL_AGENT" \
  -o none

echo "Done. Allow up to 20 minutes for the first events, then run the checks in docs/DEPLOYMENT.md (Step B5)."
