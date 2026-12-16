#!/usr/bin/env bash
# Creates a service principal that can only onboard servers to Azure Arc, for at-scale onboarding
# with Install-ArcAgent.sh (Ansible, SSH loop, cloud-init or your config management).
#
# Usage:
#   ./New-ArcOnboardingServicePrincipal.sh <subscription-id> <resource-group> [sp-name]
#
# Store the printed secret in a vault and give it a short expiry. Delete or rotate it after the onboarding wave.
set -euo pipefail

SUB="${1:?subscription id}"
RG="${2:?resource group for the Arc machines}"
NAME="${3:-sp-arc-onboarding-$(date +%Y%m%d)}"
SCOPE="/subscriptions/$SUB/resourceGroups/$RG"

echo "Registering resource providers (idempotent)"
for P in Microsoft.HybridCompute Microsoft.GuestConfiguration Microsoft.HybridConnectivity Microsoft.AzureArcData; do
  az provider register --subscription "$SUB" --namespace "$P" -o none
done

echo "Creating $NAME with 'Azure Connected Machine Onboarding' on $SCOPE (secret valid 1 year)"
az ad sp create-for-rbac --name "$NAME" \
  --role "Azure Connected Machine Onboarding" \
  --scopes "$SCOPE" \
  --years 1 \
  --query "{appId:appId, tenant:tenant, password:password}" -o json

echo
echo "Shorten the secret lifetime in Entra ID > App registrations > $NAME > Certificates & secrets if your policy requires it."
echo "Pass appId as --sp-id and the secret through ARC_SP_SECRET (never on the command line) to Install-ArcAgent.sh."
