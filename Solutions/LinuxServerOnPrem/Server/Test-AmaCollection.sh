#!/usr/bin/env bash
# Checks every on-server hop of the pipeline: Arc agent, AMA, downloaded DCR, rsyslog forwarding to AMA,
# then sends a tagged test event to look for in Sentinel. Run as root on the Linux server.
#
# Usage:
#   ./Test-AmaCollection.sh            # checks + test event
#   ./Test-AmaCollection.sh --no-test  # checks only
set -uo pipefail

SEND_TEST=true
[[ "${1:-}" == "--no-test" ]] && SEND_TEST=false
FAILS=0
result() {
  printf '%-5s %-30s %s\n' "$1" "$2" "$3"
  [[ "$1" == "FAIL" ]] && FAILS=$((FAILS + 1))
  return 0
}
[[ $EUID -eq 0 ]] || { echo "Run as root (sudo)." >&2; exit 1; }

# 1. Arc agent
if command -v azcmagent >/dev/null 2>&1; then
  STATUS=$(azcmagent show 2>/dev/null | grep -i 'Agent Status' | sed 's/.*: *//')
  [[ "$STATUS" == "Connected" ]] && result PASS "Arc agent" "Connected ($(azcmagent show 2>/dev/null | grep -i 'Resource Name' | sed 's/.*: *//'))" \
    || result FAIL "Arc agent" "status '$STATUS'; run azcmagent check"
else
  result FAIL "Arc agent" "azcmagent not installed; onboard with Arc/Install-ArcAgent.sh"
fi

# 2. AMA installed and running
if systemctl list-unit-files azuremonitoragent.service >/dev/null 2>&1 && systemctl is-active --quiet azuremonitoragent; then
  VER=$(ls -d /var/lib/waagent/Microsoft.Azure.Monitor.AzureMonitorLinuxAgent-* 2>/dev/null | sed 's/.*-//' | sort -V | tail -1)
  result PASS "Azure Monitor Agent" "active${VER:+ (extension $VER)}"
else
  result FAIL "Azure Monitor Agent" "azuremonitoragent.service not active; check the AzureMonitorLinuxAgent extension on the Arc machine"
fi

# 3. DCR downloaded
CHUNKS=/etc/opt/microsoft/azuremonitoragent/config-cache/configchunks
if ls "$CHUNKS"/*.json >/dev/null 2>&1; then
  if grep -qi 'syslog' "$CHUNKS"/*.json 2>/dev/null; then
    result PASS "DCR config downloaded" "$(ls "$CHUNKS"/*.json | wc -l) chunk(s) with a Syslog data source"
  else
    result FAIL "DCR config downloaded" "config present but no Syslog data source; associate dcr-syslog-linux-onprem"
  fi
else
  result FAIL "DCR config downloaded" "no config in $CHUNKS; the server has no DCR association yet (allow 5 minutes after associating)"
fi

# 4. rsyslog forwards to AMA
if systemctl is-active --quiet rsyslog; then
  result PASS "rsyslog" "active"
  if ls /etc/rsyslog.d/ 2>/dev/null | grep -qi azuremonitor; then
    result PASS "rsyslog -> AMA config" "$(ls /etc/rsyslog.d/ | grep -i azuremonitor | tr '\n' ' ')"
  else
    result FAIL "rsyslog -> AMA config" "no azuremonitoragent file in /etc/rsyslog.d; restart azuremonitoragent, then rsyslog"
  fi
  if rsyslogd -N1 >/dev/null 2>&1; then result PASS "rsyslog config valid" ""; else result FAIL "rsyslog config valid" "rsyslogd -N1 reports errors"; fi
elif systemctl is-active --quiet syslog-ng; then
  result PASS "syslog-ng" "active"
  grep -rqi azuremonitor /etc/syslog-ng/ 2>/dev/null && result PASS "syslog-ng -> AMA config" "" || result FAIL "syslog-ng -> AMA config" "no AMA destination in /etc/syslog-ng"
else
  result FAIL "Syslog daemon" "neither rsyslog nor syslog-ng is running"
fi

if command -v ss >/dev/null 2>&1; then
  if ss -lnt 2>/dev/null | grep -q ':28330 '; then
    result PASS "AMA listener" "TCP 28330 listening (AMA 1.28.11+)"
  elif ls /run/azuremonitoragent/default_syslog.socket >/dev/null 2>&1; then
    result PASS "AMA listener" "Unix socket (older AMA)"
  else
    result WARN "AMA listener" "no TCP 28330 or syslog socket yet; AMA opens it once a Syslog DCR is applied"
  fi
fi

# 5. Recent AMA errors
ERR=/var/opt/microsoft/azuremonitoragent/log/mdsd.err
if [[ -s "$ERR" ]]; then
  result INFO "Recent AMA errors" "last lines of $ERR:"
  tail -n 5 "$ERR" | sed 's/^/      /'
fi

# 6. Disk
USE=$(df -P /var | awk 'NR==2 {gsub("%","",$5); print $5}')
[[ "${USE:-0}" -lt 90 ]] && result PASS "Disk /var" "${USE}% used" || result FAIL "Disk /var" "${USE}% used; a full disk stops AMA"

# 7. Test event
if $SEND_TEST; then
  TAG="ksl-ama-test-$(hostname -s)-$(date +%s)"
  logger -p authpriv.warning -t ksl-test "$TAG"
  echo
  echo "Sent test event '$TAG' (authpriv.warning). In Sentinel > Logs, after up to 20 minutes:"
  echo "  Syslog | where SyslogMessage has \"$TAG\" | project TimeGenerated, Computer, Facility, SeverityLevel, _ResourceId"
fi

echo
[[ $FAILS -eq 0 ]] && echo "All on-server checks passed." || { echo "$FAILS check(s) FAILED. See docs/TROUBLESHOOTING.md."; exit 1; }
