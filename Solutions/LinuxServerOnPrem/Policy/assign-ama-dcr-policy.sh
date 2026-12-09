#!/usr/bin/env bash
# Assigns the built-in Azure Policies that install AMA on Linux Arc machines and associate them with the Syslog DCR,
# so every server onboarded to Arc later is covered without running deploy-dcr.sh again.
#
# Usage:
#   ./assign-ama-dcr-policy.sh <scope> <location> <dcr-resource-id>
#
#   scope     subscription or resource group ID, e.g. /subscriptions/<sub>/resourceGroups/rg-arc-linux
#   location  region for the policy's managed identity, e.g. southeastasia
#
# The policies use DeployIfNotExists. New machines are handled automatically; existing ones need the
# remediation tasks this script starts at the end. Scope it to the resource group of the servers only:
# a log forwarder in the same scope would also receive this DCR.
set -euo pipefail

SCOPE="${1:?scope (subscription or resource group ID)}"
LOCATION="${2:?location}"
DCR_ID="${3:?DCR resource ID}"

# Look the built-in definitions up by display name so the script does not depend on hard-coded GUIDs.
AMA_DEF=$(az policy definition list \
  --query "[?policyType=='BuiltIn' && displayName=='Configure Linux Arc-enabled machines to run Azure Monitor Agent'].name | [0]" -o tsv)
DCRA_DEF=$(az policy definition list \
  --query "[?policyType=='BuiltIn' && displayName=='Configure Linux Machines to be associated with a Data Collection Rule or a Data Collection Endpoint'].name | [0]" -o tsv)

if [[ -z "$AMA_DEF" || -z "$DCRA_DEF" ]]; then
  echo "Could not find the built-in policy definitions by name. Search the portal (Policy > Definitions) for" >&2
  echo "'Configure Linux Arc-enabled machines to run Azure Monitor Agent' and" >&2
  echo "'Configure Linux Machines to be associated with a Data Collection Rule' and assign them manually." >&2
  exit 1
fi

echo "Assigning AMA policy ($AMA_DEF) at $SCOPE"
az policy assignment create --name "ksl-ama-arc-linux" \
  --display-name "Install AMA on Linux Arc machines (Sentinel on-prem)" \
  --policy "$AMA_DEF" --scope "$SCOPE" \
  --mi-system-assigned --location "$LOCATION" --role "Azure Connected Machine Resource Administrator" \
  --identity-scope "$SCOPE" -o none

echo "Assigning DCR association policy ($DCRA_DEF) at $SCOPE"
az policy assignment create --name "ksl-dcra-arc-linux" \
  --display-name "Associate Linux machines with the on-prem Syslog DCR (Sentinel)" \
  --policy "$DCRA_DEF" --scope "$SCOPE" \
  --params "{\"dcrResourceId\": {\"value\": \"$DCR_ID\"}}" \
  --mi-system-assigned --location "$LOCATION" --role "Monitoring Contributor" \
  --identity-scope "$SCOPE" -o none

echo "Starting remediation for existing machines"
az policy remediation create --name "ksl-ama-arc-linux-remediation" \
  --policy-assignment "ksl-ama-arc-linux" --resource-discovery-mode ReEvaluateCompliance -o none || true
az policy remediation create --name "ksl-dcra-arc-linux-remediation" \
  --policy-assignment "ksl-dcra-arc-linux" --resource-discovery-mode ReEvaluateCompliance -o none || true

echo "Done. Compliance can take up to 30 minutes to evaluate. Check Policy > Compliance and Policy > Remediation."
echo "The DCR association policy also needs the Log Analytics Contributor role on the workspace if the DCR is in another subscription."
