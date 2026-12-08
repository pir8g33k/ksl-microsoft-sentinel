#!/usr/bin/env bash
# Deploys the ESXi syslog DCR and associates it with the forwarder (Azure CLI).
#
# Usage:
#   ./deploy-dcr.sh <resource-group> <workspace-resource-id> <AzureVM|ArcServer> <forwarder-name> [forwarder-resource-group]
#
# Example:
#   ./deploy-dcr.sh rg-sentinel \
#     /subscriptions/<sub>/resourceGroups/rg-sentinel/providers/Microsoft.OperationalInsights/workspaces/law-sentinel \
#     ArcServer syslog-fwd-01 rg-arc-servers
set -euo pipefail

RG="${1:?resource group}"
WS_ID="${2:?workspace resource id}"
TYPE="${3:?AzureVM or ArcServer}"
MACHINE="${4:?forwarder name}"
MACHINE_RG="${5:-$RG}"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "Deploying DCR to $RG"
DCR_ID=$(az deployment group create \
  --resource-group "$RG" \
  --template-file "$DIR/dcr-syslog-esxi.json" \
  --parameters workspaceResourceId="$WS_ID" \
  --query properties.outputs.dataCollectionRuleId.value -o tsv)
echo "DCR: $DCR_ID"

echo "Installing AMA and associating $MACHINE ($TYPE) in $MACHINE_RG"
az deployment group create \
  --resource-group "$MACHINE_RG" \
  --template-file "$DIR/dcr-association.json" \
  --parameters machineType="$TYPE" machineName="$MACHINE" dataCollectionRuleId="$DCR_ID" \
  -o none

echo "Done. Allow up to 20 minutes for the first events, then run the checks in docs/DEPLOYMENT.md (Step 6)."
