#!/usr/bin/env bash
# Assigns the built-in DCR association policy twice (query DCR and audit DCR) on the resource group
# that holds the DNS servers' Arc resources, so DNS servers onboarded there later are covered.
#
# Usage:
#   ./assign-dns-dcr-policy.sh <dns-arc-resource-group> <location> <query-dcr-id> <audit-dcr-id>
#
# Keep DNS server Arc resources in their own resource group, or use the tag-based deploy script
# (DCR/deploy-dns-dcr.sh) after each new server. Domain controllers that also run DNS can stay in the
# DC resource group: assign this policy there as well.
set -euo pipefail

RG="${1:?resource group that holds the DNS server Arc resources}"
LOCATION="${2:?location}"
QUERY_DCR="${3:?query DCR resource ID}"
AUDIT_DCR="${4:?audit DCR resource ID}"
SUB=$(az account show --query id -o tsv)
SCOPE="/subscriptions/$SUB/resourceGroups/$RG"

DEF=$(az policy definition list \
  --query "[?policyType=='BuiltIn' && displayName=='Configure Windows Machines to be associated with a Data Collection Rule or a Data Collection Endpoint'].name | [0]" -o tsv)
if [[ -z "$DEF" ]]; then
  echo "Built-in DCR association policy not found by name. Assign it from Policy > Definitions manually." >&2
  exit 1
fi

assign() {
  local NAME="$1" DISPLAY="$2" DCR="$3"
  echo "Assigning $NAME at $SCOPE"
  az policy assignment create --name "$NAME" --display-name "$DISPLAY" \
    --policy "$DEF" --scope "$SCOPE" \
    --params "{\"dcrResourceId\": {\"value\": \"$DCR\"}}" \
    --mi-system-assigned --location "$LOCATION" \
    --role "Monitoring Contributor" --identity-scope "$SCOPE" -o none
  az policy remediation create --name "$NAME-remediation" \
    --policy-assignment "$NAME" --resource-discovery-mode ReEvaluateCompliance -o none || true
}

assign ksl-dcra-dns-queries "Associate DNS servers with the DNS query DCR (Sentinel)" "$QUERY_DCR"
assign ksl-dcra-dns-audit   "Associate DNS servers with the DNS audit DCR (Sentinel)" "$AUDIT_DCR"

echo "Done. Check Policy > Compliance after about 30 minutes."
