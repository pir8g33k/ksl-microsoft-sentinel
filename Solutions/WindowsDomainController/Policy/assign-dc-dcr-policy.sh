#!/usr/bin/env bash
# Assigns the built-in DCR association policy to the resource group that holds the DC Arc resources,
# so every domain controller onboarded there later gets the DC DCR without another deployment.
#
# Usage:
#   ./assign-dc-dcr-policy.sh <dc-arc-resource-group> <location> <dcr-resource-id>
#
# Keep DC Arc resources in their own resource group (for example rg-arc-dc) and onboard new DCs there:
#   Install-ArcAgent.ps1 -ResourceGroup rg-arc-dc -Tags @{ Role = 'DomainController' }
# The AMA policy and the foundation Security DCR policy (WindowsServerOnPrem/Policy) should also cover
# this resource group, so a new DC gets the agent and both DCRs.
set -euo pipefail

DC_RG="${1:?resource group that holds the DC Arc resources}"
LOCATION="${2:?location}"
DCR_ID="${3:?DC DCR resource ID}"
SUB=$(az account show --query id -o tsv)
SCOPE="/subscriptions/$SUB/resourceGroups/$DC_RG"

DEF=$(az policy definition list \
  --query "[?policyType=='BuiltIn' && displayName=='Configure Windows Machines to be associated with a Data Collection Rule or a Data Collection Endpoint'].name | [0]" -o tsv)
if [[ -z "$DEF" ]]; then
  echo "Built-in DCR association policy not found by name. Assign it from Policy > Definitions manually." >&2
  exit 1
fi

echo "Assigning DCR association policy at $SCOPE"
az policy assignment create --name ksl-dcra-dc \
  --display-name "Associate domain controllers with the DC Sentinel DCR" \
  --policy "$DEF" --scope "$SCOPE" \
  --params "{\"dcrResourceId\": {\"value\": \"$DCR_ID\"}}" \
  --mi-system-assigned --location "$LOCATION" \
  --role "Monitoring Contributor" --identity-scope "$SCOPE" -o none

echo "Starting remediation for existing DCs"
az policy remediation create --name ksl-dcra-dc-remediation \
  --policy-assignment ksl-dcra-dc --resource-discovery-mode ReEvaluateCompliance -o none || true

echo "Done. Check Policy > Compliance after about 30 minutes."
