#!/usr/bin/env bash
# Deploys the Path D worker: a Python Azure Function (Flex Consumption) that pulls Imperva Cloud WAF
# SIEM logs and sends them to the Imperva CCF push connector. Secrets go to a new Key Vault and the
# Function reads them through Key Vault references with its managed identity.
#
# Deploy the push connector first (../Data Connectors/ImpervaWAFPush_ccf, then Deploy in the Sentinel
# connector page) and copy its six connection values.
#
# Usage (secrets come from environment variables so they stay out of shell history and arguments):
#   export IMPERVA_LOG_SERVER_URL=https://logs1.incapsula.com/<accountId>_<configId>/
#   export IMPERVA_API_ID=...  IMPERVA_API_KEY=...
#   export AZURE_TENANT_ID=...  PUSH_APP_ID=...  PUSH_APP_SECRET=...
#   export DCE_URI=https://...ingest.monitor.azure.com  DCR_IMMUTABLE_ID=dcr-...
#   export IMPERVA_PRIVATE_KEY_FILE=./Private.pem        # optional, only if Imperva log encryption is on
#   ./deploy-function.sh <resource-group> <location> <function-app-name> <key-vault-name> <storage-account-name>
#
# Needs: Azure CLI 2.60+, Azure Functions Core Tools v4 (func) for the code publish,
#        Contributor + User Access Administrator (or Owner) on the resource group.
set -euo pipefail

RG="${1:?resource group}"
LOC="${2:?location, e.g. southeastasia}"
APP="${3:?function app name}"
KV="${4:?key vault name}"
SA="${5:?storage account name for the function}"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

for v in IMPERVA_LOG_SERVER_URL IMPERVA_API_ID IMPERVA_API_KEY AZURE_TENANT_ID PUSH_APP_ID PUSH_APP_SECRET DCE_URI DCR_IMMUTABLE_ID; do
  [[ -n "${!v:-}" ]] || { echo "Set $v first (see the usage at the top of this script)." >&2; exit 1; }
done

echo "[1/6] Storage account and Function App (Flex Consumption, Python 3.11)"
az storage account create -g "$RG" -n "$SA" -l "$LOC" --sku Standard_LRS --min-tls-version TLS1_2 \
  --allow-blob-public-access false -o none
az functionapp create -g "$RG" -n "$APP" --storage-account "$SA" --flexconsumption-location "$LOC" \
  --runtime python --runtime-version 3.11 -o none
PRINCIPAL=$(az functionapp identity assign -g "$RG" -n "$APP" --query principalId -o tsv)

echo "[2/6] Key Vault (RBAC) and secrets"
az keyvault create -g "$RG" -n "$KV" -l "$LOC" --enable-rbac-authorization true -o none
KV_ID=$(az keyvault show -n "$KV" --query id -o tsv)
ME=$(az ad signed-in-user show --query id -o tsv)
az role assignment create --assignee-object-id "$ME" --assignee-principal-type User \
  --role "Key Vault Secrets Officer" --scope "$KV_ID" -o none 2>/dev/null || true
az role assignment create --assignee-object-id "$PRINCIPAL" --assignee-principal-type ServicePrincipal \
  --role "Key Vault Secrets User" --scope "$KV_ID" -o none
echo "  Waiting 60 seconds for the role assignments to apply"
sleep 60
az keyvault secret set --vault-name "$KV" -n imperva-api-key --value "$IMPERVA_API_KEY" -o none
az keyvault secret set --vault-name "$KV" -n push-app-secret --value "$PUSH_APP_SECRET" -o none
PRIVATE_KEY_SETTING=()
if [[ -n "${IMPERVA_PRIVATE_KEY_FILE:-}" ]]; then
  az keyvault secret set --vault-name "$KV" -n imperva-private-key --file "$IMPERVA_PRIVATE_KEY_FILE" -o none
  PRIVATE_KEY_SETTING=("IMPERVA_PRIVATE_KEY=@Microsoft.KeyVault(VaultName=$KV;SecretName=imperva-private-key)")
fi

echo "[3/6] App settings"
az functionapp config appsettings set -g "$RG" -n "$APP" -o none --settings \
  "IMPERVA_LOG_SERVER_URL=$IMPERVA_LOG_SERVER_URL" \
  "IMPERVA_API_ID=$IMPERVA_API_ID" \
  "IMPERVA_API_KEY=@Microsoft.KeyVault(VaultName=$KV;SecretName=imperva-api-key)" \
  "AZURE_TENANT_ID=$AZURE_TENANT_ID" \
  "PUSH_APP_ID=$PUSH_APP_ID" \
  "PUSH_APP_SECRET=@Microsoft.KeyVault(VaultName=$KV;SecretName=push-app-secret)" \
  "DCE_URI=$DCE_URI" \
  "DCR_IMMUTABLE_ID=$DCR_IMMUTABLE_ID" \
  "STREAM_NAME=${STREAM_NAME:-Custom-ImpervaWAFPush}" \
  "MAX_RUN_SECONDS=${MAX_RUN_SECONDS:-240}" \
  "${PRIVATE_KEY_SETTING[@]}"

echo "[4/6] Publishing the code"
if command -v func >/dev/null 2>&1; then
  (cd "$DIR" && func azure functionapp publish "$APP" --python)
else
  echo "  Azure Functions Core Tools (func) not found. Publish from this folder with:"
  echo "    func azure functionapp publish $APP --python"
fi

echo "[5/6] Key Vault reference status"
az functionapp config appsettings list -g "$RG" -n "$APP" --query "[?contains(value, 'KeyVault')].name" -o tsv

echo "[6/6] Done"
cat <<EOF

  The function runs every 5 minutes. Watch it:
    Portal > $APP > imperva_pull > Invocations / Logs, or Application Insights traces: "Imperva run:"
  First events in Sentinel after 5 to 10 minutes:
    ImpervaWAFPush_CL | take 10
EOF
