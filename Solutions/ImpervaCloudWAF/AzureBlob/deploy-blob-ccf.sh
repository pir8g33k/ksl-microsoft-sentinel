#!/usr/bin/env bash
# Deploys Path C (Azure-only, no VM): Imperva SFTP push -> Azure Blob -> Event Grid -> CCF Blob connector.
#
# Usage:
#   ./deploy-blob-ccf.sh <sentinel-resource-group> <workspace-name> <new-storage-account-name> [imperva-cidr ...]
#
#   imperva-cidr   Optional. Imperva's published IP ranges. When given, the storage firewall only
#                  allows these ranges (plus trusted Azure services). Without them the account accepts
#                  connections from all networks (SFTP still needs the local user's password).
#
# Example:
#   ./deploy-blob-ccf.sh rg-sentinel law-sentinel stimpervawaf01
#
# Needs: Azure CLI, Owner (or Contributor + User Access Administrator) on the resource group,
#        Microsoft Sentinel Contributor on the workspace, and rights to create a service principal
#        for a Microsoft multi-tenant app (Application Administrator, or tenant admin consent).
set -euo pipefail

RG="${1:?sentinel resource group}"
WS="${2:?workspace name}"
SA="${3:?new storage account name (3-24 lowercase letters and digits)}"
shift 3
CIDRS=("$@")
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COLLECTOR_APP_ID="4f05ce56-95b6-4612-9d98-a45c8cc33f9f"   # Microsoft Sentinel storage collector (Azure Commercial)
LOCAL_USER="imperva"

echo "[1/5] Resource providers"
for ns in Microsoft.EventGrid Microsoft.Insights Microsoft.Storage; do
  state=$(az provider show -n "$ns" --query registrationState -o tsv 2>/dev/null || echo NotRegistered)
  if [[ "$state" != "Registered" ]]; then
    az provider register -n "$ns" --wait -o none
  fi
done

echo "[2/5] Service principal of Microsoft's storage collector app ($COLLECTOR_APP_ID)"
SP_ID=$(az ad sp show --id "$COLLECTOR_APP_ID" --query id -o tsv 2>/dev/null || true)
if [[ -z "$SP_ID" ]]; then
  SP_ID=$(az ad sp create --id "$COLLECTOR_APP_ID" --query id -o tsv)
  echo "  Created. A tenant administrator may still need to grant consent for this app."
fi
echo "  Object ID: $SP_ID"

echo "[3/5] Deploying azuredeploy.json into $RG"
if [[ ${#CIDRS[@]} -gt 0 ]]; then
  RANGES=$(printf '"%s",' "${CIDRS[@]}"); RANGES="[${RANGES%,}]"
else
  RANGES="[]"
fi
az deployment group create -g "$RG" -n imperva-blob-ccf \
  --template-file "$DIR/azuredeploy.json" \
  --parameters workspaceName="$WS" storageAccountName="$SA" sftpLocalUserName="$LOCAL_USER" \
               collectorServicePrincipalObjectId="$SP_ID" allowedSourceIpRanges="$RANGES" \
  -o none

echo "[4/5] Generating the SFTP password for $SA.$LOCAL_USER"
PASSWORD=$(az storage account local-user regenerate-password -g "$RG" --account-name "$SA" -n "$LOCAL_USER" --query sshPassword -o tsv)

echo "[5/5] Imperva connection settings"
cat <<EOF

  Imperva console: Account Management > SIEM Logs > Log Configuration > Add connection
    Delivery method      SFTP
    Host                 $SA.blob.core.windows.net
    User name            $SA.$LOCAL_USER
    Password             $PASSWORD
    Destination folder   /waf
  Then Test connection, create it, and add log type Cloud WAF: format CEF, compression OFF, encryption OFF.

  The password is shown only now. Store it in your password vault. To rotate it:
    az storage account local-user regenerate-password -g $RG --account-name $SA -n $LOCAL_USER
  and update the Imperva connection (Imperva keeps undelivered logs for 48 hours).

  Verify after 10 to 15 minutes:
    ImpervaWAFAzure_CL | take 10
EOF
