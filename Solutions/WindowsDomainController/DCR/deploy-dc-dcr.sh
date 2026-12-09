#!/usr/bin/env bash
# Deploys the DC-only DCR and associates it with every Azure Arc machine tagged Role=DomainController.
#
# Usage:
#   ./deploy-dc-dcr.sh <dcr-resource-group> <workspace-resource-id> [tag-value]
#
#   tag-value  value of the Role tag that marks DCs (default: DomainController)
#
# Prerequisites: the DCs are onboarded to Azure Arc and have AMA (WindowsServerOnPrem/DCR/deploy-dcr.sh
# or the AMA Azure Policy). Tag them first:
#   az connectedmachine update -g <arc-rg> -n <dc-name> --tags Role=DomainController
set -euo pipefail

DCR_RG="${1:?DCR resource group}"
WS_ID="${2:?workspace resource id}"
TAG_VALUE="${3:-DomainController}"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "Deploying dcr-win-dc-onprem to $DCR_RG"
DCR_ID=$(az deployment group create -g "$DCR_RG" \
  --template-file "$DIR/dcr-windows-dc-onprem.json" \
  --parameters workspaceResourceId="$WS_ID" \
  --query properties.outputs.dataCollectionRuleId.value -o tsv)
echo "DCR: $DCR_ID"

DCS=$(az resource list --resource-type Microsoft.HybridCompute/machines --tag "Role=$TAG_VALUE" --query "[].id" -o tsv)
if [[ -z "$DCS" ]]; then
  echo "No Arc machines tagged Role=$TAG_VALUE. Tag the DCs and run again." >&2
  exit 1
fi

for ID in $DCS; do
  NAME="${ID##*/}"
  AMA=$(az connectedmachine extension list --machine-name "$NAME" -g "$(echo "$ID" | cut -d/ -f5)" \
        --query "[?name=='AzureMonitorWindowsAgent'].provisioningState | [0]" -o tsv 2>/dev/null || true)
  if [[ "$AMA" != "Succeeded" ]]; then
    echo "WARNING: $NAME has no healthy AMA extension (state: ${AMA:-missing}). Install AMA first." >&2
  fi
  echo "Associating $NAME"
  az monitor data-collection rule association create --name dcra-dcr-win-dc-onprem \
    --rule-id "$DCR_ID" --resource "$ID" -o none
done

echo "Done. Events appear in SecurityEvent within 10-20 minutes. Validate with docs/DEPLOYMENT.md, Step 8."
