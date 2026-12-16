#!/usr/bin/env bash
# Installs the Azure Connected Machine agent on an on-premises Linux server and connects it to Azure Arc
# with a service principal, non-interactively. Run as root. Safe to run again: an already connected server is left alone.
#
# Usage:
#   export ARC_SP_SECRET='<secret>'        # never pass the secret on the command line
#   ./Install-ArcAgent.sh --tenant <tenant-id> --subscription <sub-id> --resource-group rg-arc-linux \
#       --location southeastasia --sp-id <appId> [--proxy http://proxy:8080] [--tags "Site=HK-DC1,Environment=Production"]
#
# Without --sp-id the script falls back to an interactive device login (single servers only).
set -euo pipefail

TENANT="" SUB="" RG="" LOCATION="" SP_ID="" PROXY="" TAGS=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --tenant) TENANT="$2"; shift ;;
    --subscription) SUB="$2"; shift ;;
    --resource-group) RG="$2"; shift ;;
    --location) LOCATION="$2"; shift ;;
    --sp-id) SP_ID="$2"; shift ;;
    --proxy) PROXY="$2"; shift ;;
    --tags) TAGS="$2"; shift ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *) echo "Unknown option $1" >&2; exit 2 ;;
  esac
  shift
done
: "${TENANT:?--tenant}" "${SUB:?--subscription}" "${RG:?--resource-group}" "${LOCATION:?--location}"
[[ $EUID -eq 0 ]] || { echo "Run as root (sudo)." >&2; exit 1; }

if command -v azcmagent >/dev/null 2>&1 && azcmagent show 2>/dev/null | grep -qi 'Agent Status *: *Connected'; then
  echo "Already connected to Azure Arc:"
  azcmagent show | grep -Ei 'Resource Name|Resource Group|Agent Status|Agent Version'
  exit 0
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
echo "Downloading the Connected Machine agent installer"
if [[ -n "$PROXY" ]]; then
  https_proxy="$PROXY" wget -q https://aka.ms/azcmagent -O "$TMP/install_linux_azcmagent.sh"
  bash "$TMP/install_linux_azcmagent.sh" --proxy "$PROXY"
else
  wget -q https://aka.ms/azcmagent -O "$TMP/install_linux_azcmagent.sh"
  bash "$TMP/install_linux_azcmagent.sh"
fi

if [[ -n "$PROXY" ]]; then
  azcmagent config set proxy.url "$PROXY"
fi

CONNECT=(azcmagent connect --tenant-id "$TENANT" --subscription-id "$SUB" --resource-group "$RG" --location "$LOCATION" --cloud AzureCloud)
[[ -n "$TAGS" ]] && CONNECT+=(--tags "$TAGS")
if [[ -n "$SP_ID" ]]; then
  : "${ARC_SP_SECRET:?export ARC_SP_SECRET with the service principal secret}"
  CONNECT+=(--service-principal-id "$SP_ID" --service-principal-secret "$ARC_SP_SECRET")
  echo "Connecting with service principal $SP_ID"
else
  echo "No --sp-id given: interactive device login"
fi
"${CONNECT[@]}"

echo
azcmagent show | grep -Ei 'Resource Name|Resource Group|Agent Status|Agent Version'
echo "Checking endpoints for $LOCATION"
azcmagent check --location "$LOCATION" || echo "azcmagent check reported problems; see /var/opt/azcmagent/log/azcmagent.log" >&2
