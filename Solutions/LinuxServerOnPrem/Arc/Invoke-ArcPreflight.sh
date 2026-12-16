#!/usr/bin/env bash
# Pre-flight checks before onboarding an on-premises Linux server to Azure Arc and AMA.
# Read-only: changes nothing on the server.
#
# Usage (as root):
#   ./Invoke-ArcPreflight.sh <region> [proxy-url]
#   ./Invoke-ArcPreflight.sh southeastasia
#   ./Invoke-ArcPreflight.sh southeastasia http://proxy.contoso.local:8080
#
# Exit code: 0 when nothing FAILed, 1 otherwise.
set -uo pipefail

REGION="${1:?region, e.g. southeastasia}"
PROXY="${2:-}"
FAILS=0

result() {  # status check detail
  printf '%-5s %-28s %s\n' "$1" "$2" "$3"
  [[ "$1" == "FAIL" ]] && FAILS=$((FAILS + 1))
  return 0
}

[[ $EUID -eq 0 ]] && result PASS "Running as root" "" || result FAIL "Running as root" "run with sudo"

# OS
if [[ -r /etc/os-release ]]; then
  . /etc/os-release
  result INFO "Operating system" "$PRETTY_NAME ($(uname -m))"
  case "$ID" in
    ubuntu|rhel|centos|rocky|almalinux|ol|debian|sles|sle_hpc|amzn|azurelinux|mariner) result PASS "Distribution family" "$ID is a supported family; check the exact version on the Arc prerequisites page" ;;
    *) result WARN "Distribution family" "$ID is not on the usual Arc/AMA list; check the prerequisites page" ;;
  esac
else
  result FAIL "Operating system" "/etc/os-release not found"
fi
[[ "$(uname -m)" =~ ^(x86_64|aarch64)$ ]] && result PASS "Architecture" "$(uname -m)" || result FAIL "Architecture" "$(uname -m) is not supported"

# Tools
[[ -d /run/systemd/system ]] && result PASS "systemd" "" || result FAIL "systemd" "the Arc agent needs systemd"
for t in wget openssl gnupg curl; do
  command -v "$t" >/dev/null 2>&1 && result PASS "Tool: $t" "" || \
    { [[ "$t" == "curl" ]] && result WARN "Tool: $t" "not installed; endpoint checks below are skipped" || result FAIL "Tool: $t" "install it before onboarding"; }
done

# Syslog daemon
if systemctl is-active --quiet rsyslog 2>/dev/null; then
  result PASS "Syslog daemon" "rsyslog $(rsyslogd -v 2>/dev/null | head -1 | awk '{print $2}' | tr -d ,) active"
elif systemctl is-active --quiet syslog-ng 2>/dev/null; then
  result PASS "Syslog daemon" "syslog-ng active"
else
  result FAIL "Syslog daemon" "neither rsyslog nor syslog-ng is running; AMA collects Syslog through them (install rsyslog)"
fi

# Disk space
FREE_VAR=$(df -Pm /var | awk 'NR==2 {print $4}')
[[ "${FREE_VAR:-0}" -ge 1024 ]] && result PASS "Free space on /var" "${FREE_VAR} MB" || result WARN "Free space on /var" "${FREE_VAR} MB; AMA caches up to 10 GB under /var/opt when offline, and a full disk stops it"

# Time
if command -v timedatectl >/dev/null 2>&1; then
  SYNC=$(timedatectl show -p NTPSynchronized --value 2>/dev/null)
  [[ "$SYNC" == "yes" ]] && result PASS "Clock synchronised" "" || result WARN "Clock synchronised" "NTP not synchronised; keep skew under 5 minutes or token requests fail"
fi

# Existing agents
if command -v azcmagent >/dev/null 2>&1; then
  result INFO "Arc agent" "already installed: $(azcmagent show 2>/dev/null | grep -i 'Agent Status' | sed 's/.*: *//')"
else
  result PASS "Arc agent" "not installed yet"
fi
[[ -d /opt/microsoft/omsagent ]] && result WARN "Legacy Log Analytics agent" "OMS agent found; it is retired. Remove it after AMA works or events are ingested twice" || result PASS "Legacy Log Analytics agent" "not present"
[[ -d /opt/microsoft/azuremonitoragent ]] && result INFO "Azure Monitor Agent" "already installed" || result PASS "Azure Monitor Agent" "not installed yet (deployed as an Arc extension)"

# Not an Azure VM: Arc is for machines outside Azure
if command -v curl >/dev/null 2>&1; then
  if curl -s -m 2 -H Metadata:true --noproxy '*' "http://169.254.169.254/metadata/instance?api-version=2021-02-01" | grep -q azEnvironment; then
    result FAIL "Not an Azure VM" "Azure Instance Metadata answered; use the AMA VM extension, not Arc"
  else
    result PASS "Not an Azure VM" ""
  fi
fi

# Endpoints
if command -v curl >/dev/null 2>&1; then
  CURL_PROXY=()
  [[ -n "$PROXY" ]] && CURL_PROXY=(--proxy "$PROXY")
  for url in \
    https://packages.microsoft.com \
    https://download.microsoft.com \
    https://login.microsoftonline.com \
    https://pas.windows.net \
    https://management.azure.com \
    https://gbl.his.arc.azure.com \
    "https://$REGION.his.arc.azure.com" \
    https://agentserviceapi.guestconfiguration.azure.com \
    "https://$REGION-gas.guestconfiguration.azure.com" \
    https://global.handler.control.monitor.azure.com \
    "https://$REGION.handler.control.monitor.azure.com"; do
    CODE=$(curl -s -o /dev/null -m 10 -w '%{http_code}' "${CURL_PROXY[@]}" "$url")
    if [[ "$CODE" != "000" ]]; then
      result PASS "HTTPS reachable" "$url ($CODE)"
    else
      result FAIL "HTTPS reachable" "$url (no TLS connection: firewall, proxy or DNS)"
    fi
  done
  result INFO "Workspace endpoints" "AMA also needs <workspace-id>.ods.opinsights.azure.com; azcmagent check covers it after onboarding"
fi

echo
if [[ $FAILS -gt 0 ]]; then
  echo "$FAILS check(s) FAILED. Fix them before running Install-ArcAgent.sh."
  exit 1
fi
echo "Pre-flight passed. Next: Install-ArcAgent.sh"
