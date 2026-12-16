#!/usr/bin/env bash
# Deploys the DNS query DCR and the DNS audit DCR and associates both with every Azure Arc machine
# tagged DnsServer=true.
#
# Usage:
#   ./deploy-dns-dcr.sh <dcr-resource-group> <workspace-resource-id> [tag-name] [tag-value]
#
#   default tag: DnsServer=true
#
# Prerequisites: DNS servers onboarded to Azure Arc with AMA (WindowsServerOnPrem), analytical log
# enabled (DNS/Enable-DnsAnalyticalLog.ps1), and the Windows Server DNS solution installed from
# Content hub. Tag the servers first:
#   az connectedmachine update -g <arc-rg> -n <dns-server> --tags DnsServer=true
#
# Note: the Sentinel portal shows one Windows DNS DCR per workspace. DCRs deployed here work even if
# the portal shows a different one.
set -euo pipefail

DCR_RG="${1:?DCR resource group}"
WS_ID="${2:?workspace resource id}"
TAG_NAME="${3:-DnsServer}"
TAG_VALUE="${4:-true}"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

declare -A IDS
for T in queries audit; do
  echo "Deploying dcr-win-dns-$T to $DCR_RG"
  IDS[$T]=$(az deployment group create -g "$DCR_RG" \
    --template-file "$DIR/dcr-windows-dns-$T.json" \
    --parameters workspaceResourceId="$WS_ID" \
    --query properties.outputs.dataCollectionRuleId.value -o tsv)
  echo "  ${IDS[$T]}"
done

SERVERS=$(az resource list --resource-type Microsoft.HybridCompute/machines --tag "$TAG_NAME=$TAG_VALUE" --query "[].id" -o tsv)
if [[ -z "$SERVERS" ]]; then
  echo "No Arc machines tagged $TAG_NAME=$TAG_VALUE. Tag the DNS servers and run again." >&2
  exit 1
fi

for ID in $SERVERS; do
  NAME="${ID##*/}"
  for T in queries audit; do
    echo "Associating $NAME with dcr-win-dns-$T"
    az monitor data-collection rule association create --name "dcra-dcr-win-dns-$T" \
      --rule-id "${IDS[$T]}" --resource "$ID" -o none
  done
done

echo "Done. The DNS extension installs on the next AMA sync; query events appear in ASimDnsActivityLogs"
echo "within 10-20 minutes. Validate with docs/DEPLOYMENT.md, Step 7."
