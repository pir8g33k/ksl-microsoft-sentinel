#!/usr/bin/env bash
# Prepares a Linux VM as the syslog forwarder for Fortinet FortiGate -> Microsoft Sentinel (CEF via AMA).
#
# What it does
#   1. Installs and enables rsyslog
#   2. Prepares the custom log partition: /data/syslog/fortigate
#      (ownership, AppArmor on Ubuntu/Debian, SELinux label on RHEL)
#   3. Installs the rsyslog config:
#        05-fortigate-listener.conf          UDP/TCP 514 listeners (skipped if already loaded,
#                                             e.g. by Microsoft's installer or 05-esxi-listener.conf)
#        12-fortigate-custom-partition.conf  FortiGate logs -> /data/syslog/fortigate/<firewall-ip>/<date>.log,
#                                             never /var/log/syslog or /var/log/messages
#   4. Installs daily housekeeping (gzip + 30-day expiry) in /etc/cron.d
#   5. Opens 514/tcp and 514/udp in ufw or firewalld if either is active
#
# Safe to run on a forwarder that already runs the VMware ESXi solution: the
# FortiGate rule (12-) runs before the ESXi catch-all (15-), and AppArmor/SELinux
# entries for /data/syslog are not duplicated.
#
# What it does NOT do
#   - Create or mount the /data partition (do that first, e.g. a separate disk in /etc/fstab)
#   - Install the Azure Monitor Agent: AMA installs when the forwarder is associated
#     with the DCR (../DCR). On-premises machines must be onboarded to Azure Arc first.
#
# Usage:
#   sudo ./install-forwarder.sh                   # requires /data to be a mount point
#   sudo ./install-forwarder.sh --allow-rootfs    # lab only: allow /data on the root filesystem
#   sudo ./install-forwarder.sh --retention 60    # keep 60 days locally (default 30)
#   sudo ./install-forwarder.sh --no-archive      # no local copy: install the drop-local alternative
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DATA_MOUNT="/data"
LOG_ROOT="/data/syslog/fortigate"
ALLOW_ROOTFS=false
RETENTION=30
ARCHIVE=true

while [[ $# -gt 0 ]]; do
  case "$1" in
    --allow-rootfs) ALLOW_ROOTFS=true; shift ;;
    --retention) RETENTION="$2"; shift 2 ;;
    --no-archive) ARCHIVE=false; shift ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

if [[ $EUID -ne 0 ]]; then
  echo "Run as root (sudo)." >&2
  exit 1
fi

echo "[1/5] Installing rsyslog"
if command -v apt-get >/dev/null 2>&1; then
  FAMILY=debian
  apt-get update -y && apt-get install -y rsyslog
elif command -v dnf >/dev/null 2>&1; then
  FAMILY=rhel
  dnf install -y rsyslog policycoreutils-python-utils
elif command -v yum >/dev/null 2>&1; then
  FAMILY=rhel
  yum install -y rsyslog policycoreutils-python-utils
else
  echo "Unsupported package manager. Install rsyslog manually." >&2
  exit 1
fi
systemctl enable --now rsyslog

if [[ "$ARCHIVE" == true ]]; then
  echo "[2/5] Preparing $LOG_ROOT"
  if ! mountpoint -q "$DATA_MOUNT"; then
    if [[ "$ALLOW_ROOTFS" != true ]]; then
      echo "  $DATA_MOUNT is not a mount point. Mount the dedicated partition on $DATA_MOUNT first," >&2
      echo "  re-run with --allow-rootfs for a lab, or with --no-archive to keep no local copy." >&2
      exit 1
    fi
    echo "  WARNING: $DATA_MOUNT is not a separate partition (--allow-rootfs)."
  fi

  if [[ "$FAMILY" == debian ]] && id syslog >/dev/null 2>&1; then
    OWNER="syslog"; GROUP="adm"   # Ubuntu/Debian rsyslog drops privileges to syslog
  else
    OWNER="root"; GROUP="root"
  fi
  install -d -m 0750 -o "$OWNER" -g "$GROUP" "$DATA_MOUNT/syslog" "$LOG_ROOT"

  # Ubuntu/Debian: the rsyslogd AppArmor profile only allows writes under /var/log by default
  if [[ -d /etc/apparmor.d ]] && [[ -f /etc/apparmor.d/usr.sbin.rsyslogd ]]; then
    mkdir -p /etc/apparmor.d/local
    LOCAL=/etc/apparmor.d/local/usr.sbin.rsyslogd
    if ! grep -q "$DATA_MOUNT/syslog/" "$LOCAL" 2>/dev/null; then
      {
        echo "# Syslog on the custom partition (ksl-microsoft-sentinel)"
        echo "$DATA_MOUNT/syslog/ r,"
        echo "$DATA_MOUNT/syslog/** rw,"
      } >> "$LOCAL"
    fi
    if command -v apparmor_parser >/dev/null 2>&1; then
      apparmor_parser -r /etc/apparmor.d/usr.sbin.rsyslogd || true
    fi
    echo "  AppArmor: rsyslogd allowed to write under $DATA_MOUNT/syslog/"
  fi

  # RHEL: label the directory as a log location so SELinux lets rsyslog write to it
  if command -v semanage >/dev/null 2>&1 && command -v getenforce >/dev/null 2>&1 && [[ "$(getenforce)" != "Disabled" ]]; then
    semanage fcontext -a -t var_log_t "$DATA_MOUNT/syslog(/.*)?" 2>/dev/null \
      || semanage fcontext -m -t var_log_t "$DATA_MOUNT/syslog(/.*)?"
    restorecon -Rv "$DATA_MOUNT/syslog" >/dev/null
    echo "  SELinux: $DATA_MOUNT/syslog labelled var_log_t"
  fi
else
  echo "[2/5] --no-archive: no local copy, skipping $LOG_ROOT"
fi

echo "[3/5] Installing rsyslog configuration"
if grep -Eqs '^\s*(module\(load="imudp"|\$ModLoad imudp)' /etc/rsyslog.conf /etc/rsyslog.d/*.conf; then
  echo "  imudp/imtcp already loaded (Microsoft installer or another solution). Skipping 05-fortigate-listener.conf."
else
  install -m 0644 "$SCRIPT_DIR/rsyslog/05-fortigate-listener.conf" /etc/rsyslog.d/05-fortigate-listener.conf
fi
if [[ "$ARCHIVE" == true ]]; then
  install -m 0644 "$SCRIPT_DIR/rsyslog/12-fortigate-custom-partition.conf" /etc/rsyslog.d/12-fortigate-custom-partition.conf
  if [[ "$OWNER" == syslog ]]; then
    # Make sure files and folders created by rsyslog keep the right owner
    sed -i 's#createDirs="on"#createDirs="on"\n           dirOwner="syslog" dirGroup="adm" fileOwner="syslog" fileGroup="adm"#' \
      /etc/rsyslog.d/12-fortigate-custom-partition.conf
  fi
  rm -f /etc/rsyslog.d/12-fortigate-drop-local.conf
else
  install -m 0644 "$SCRIPT_DIR/rsyslog/12-fortigate-drop-local.conf.alternative" /etc/rsyslog.d/12-fortigate-drop-local.conf
  rm -f /etc/rsyslog.d/12-fortigate-custom-partition.conf
fi
rsyslogd -N1
systemctl restart rsyslog

if [[ "$ARCHIVE" == true ]]; then
  echo "[4/5] Installing housekeeping (gzip + ${RETENTION}-day expiry)"
  install -d /opt/fortigate-forwarder
  install -m 0755 "$SCRIPT_DIR/cleanup-old-logs.sh" /opt/fortigate-forwarder/cleanup-old-logs.sh
  echo "25 2 * * * root /opt/fortigate-forwarder/cleanup-old-logs.sh $RETENTION" > /etc/cron.d/fortigate-log-cleanup
  chmod 0644 /etc/cron.d/fortigate-log-cleanup
else
  echo "[4/5] --no-archive: no housekeeping needed"
fi

echo "[5/5] Opening 514/tcp and 514/udp"
if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
  ufw allow 514/tcp && ufw allow 514/udp
elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
  firewall-cmd --permanent --add-port=514/tcp --add-port=514/udp && firewall-cmd --reload
else
  echo "  No active ufw/firewalld found. Make sure 514 is reachable from the FortiGate source addresses only."
fi

ss -tulnp | grep ':514 ' || echo "  WARNING: nothing is listening on 514"
cat <<EOF

Done. Next steps
  1. Associate this machine with the DCR (../DCR). AMA installs on association.
  2. Then confirm AMA's rsyslog file sorts BEFORE the FortiGate rule:
       ls /etc/rsyslog.d/
     Expected order: 10-azuremonitoragent-omfwd.conf, 12-fortigate-..., (15-esxi-... if installed), 50-default.conf
     If the AMA file sorts after 12-, rename the FortiGate file (e.g. to 13-...) and restart rsyslog,
     otherwise FortiGate logs are kept locally but never reach Sentinel.
  3. Point the FortiGates at this machine (../FortiGate/fortigate-syslog.conf).
  4. Check:
       sudo tcpdump -i any port 514 -A -c 20      # FortiGate -> forwarder (look for CEF:0|Fortinet|Fortigate)
       sudo tcpdump -i lo port 28330 -A -c 20     # rsyslog -> AMA
       ls -R $LOG_ROOT | head                     # one folder per firewall
       grep -c Fortinet /var/log/syslog           # should not grow with FortiGate traffic
EOF
