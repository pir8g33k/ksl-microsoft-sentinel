#!/usr/bin/env bash
# Prepares a Linux VM as the syslog forwarder for VMware ESXi -> Microsoft Sentinel.
#
# What it does
#   1. Installs and enables rsyslog
#   2. Prepares the custom log partition: /data/syslog/exsivmware
#      (ownership, AppArmor on Ubuntu/Debian, SELinux label on RHEL)
#   3. Installs the rsyslog config:
#        05-esxi-listener.conf          UDP/TCP 514 listeners
#        15-esxi-custom-partition.conf  ESXi logs -> /data/syslog/exsivmware/<host>/<date>.log,
#                                       never /var/log/syslog or /var/log/messages
#   4. Installs daily housekeeping (gzip + 30-day expiry) in /etc/cron.d
#   5. Opens 514/tcp and 514/udp in ufw or firewalld if either is active
#
# What it does NOT do
#   - Create or mount the /data partition (do that first, e.g. a separate disk in /etc/fstab)
#   - Install the Azure Monitor Agent: AMA installs when the forwarder is associated
#     with the DCR (../DCR). On-premises machines must be onboarded to Azure Arc first.
#
# Usage:
#   sudo ./install-forwarder.sh                 # requires /data to be a mount point
#   sudo ./install-forwarder.sh --allow-rootfs  # lab only: allow /data on the root filesystem
#   sudo ./install-forwarder.sh --retention 60  # keep 60 days locally (default 30)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DATA_MOUNT="/data"
LOG_ROOT="/data/syslog/exsivmware"
ALLOW_ROOTFS=false
RETENTION=30

while [[ $# -gt 0 ]]; do
  case "$1" in
    --allow-rootfs) ALLOW_ROOTFS=true; shift ;;
    --retention) RETENTION="$2"; shift 2 ;;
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

echo "[2/5] Preparing $LOG_ROOT"
if ! mountpoint -q "$DATA_MOUNT"; then
  if [[ "$ALLOW_ROOTFS" != true ]]; then
    echo "  $DATA_MOUNT is not a mount point. Mount the dedicated partition on $DATA_MOUNT first," >&2
    echo "  or re-run with --allow-rootfs for a lab (ESXi logs can then fill the root disk)." >&2
    exit 1
  fi
  echo "  WARNING: $DATA_MOUNT is not a separate partition (--allow-rootfs)."
fi

if [[ "$FAMILY" == debian ]] && id syslog >/dev/null 2>&1; then
  OWNER="syslog"; GROUP="adm"     # Ubuntu/Debian rsyslog drops privileges to syslog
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
      echo "# ESXi logs on the custom partition (ksl-microsoft-sentinel)"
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

echo "[3/5] Installing rsyslog configuration"
if grep -Eq '^\s*(module\(load="imudp"|\$ModLoad imudp)' /etc/rsyslog.conf; then
  echo "  imudp/imtcp already loaded in /etc/rsyslog.conf (Microsoft installer?). Skipping 05-esxi-listener.conf."
else
  install -m 0644 "$SCRIPT_DIR/rsyslog/05-esxi-listener.conf" /etc/rsyslog.d/05-esxi-listener.conf
fi
install -m 0644 "$SCRIPT_DIR/rsyslog/15-esxi-custom-partition.conf" /etc/rsyslog.d/15-esxi-custom-partition.conf
if [[ "$OWNER" == syslog ]]; then
  # Make sure files and folders created by rsyslog keep the right owner
  sed -i 's#createDirs="on"#createDirs="on"\n         dirOwner="syslog" dirGroup="adm" fileOwner="syslog" fileGroup="adm"#' \
    /etc/rsyslog.d/15-esxi-custom-partition.conf
fi
rm -f /etc/rsyslog.d/20-drop-remote-local.conf   # superseded by 15-esxi-custom-partition.conf
rsyslogd -N1
systemctl restart rsyslog

echo "[4/5] Installing housekeeping (gzip + ${RETENTION}-day expiry)"
install -d /opt/esxi-forwarder
install -m 0755 "$SCRIPT_DIR/cleanup-old-logs.sh" /opt/esxi-forwarder/cleanup-old-logs.sh
echo "15 2 * * * root /opt/esxi-forwarder/cleanup-old-logs.sh $RETENTION" > /etc/cron.d/esxi-log-cleanup
chmod 0644 /etc/cron.d/esxi-log-cleanup

echo "[5/5] Opening 514/tcp and 514/udp"
if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
  ufw allow 514/tcp && ufw allow 514/udp
elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
  firewall-cmd --permanent --add-port=514/tcp --add-port=514/udp && firewall-cmd --reload
else
  echo "  No active ufw/firewalld found. Make sure 514 is reachable from the ESXi management network."
fi

ss -tulnp | grep ':514 ' || echo "  WARNING: nothing is listening on 514"
cat <<EOF

Done. Next steps
  1. Associate this machine with the DCR (../DCR/README.md). AMA installs on association.
  2. Then confirm AMA's rsyslog file sorts BEFORE 15-esxi-custom-partition.conf:
         ls /etc/rsyslog.d/
     If it does not, rename 15-esxi-custom-partition.conf (e.g. to 20-...) and restart rsyslog,
     otherwise ESXi logs are written to $LOG_ROOT but never reach Sentinel.
  3. Point the ESXi hosts at this machine (../ESXi).
  4. Check:
         sudo tcpdump -i any port 514 -A -c 20      # ESXi -> forwarder
         sudo tcpdump -i any port 28330 -A -c 20    # rsyslog -> AMA
         ls -R $LOG_ROOT | head                     # one folder per ESXi host
         grep -c . /var/log/syslog                  # should not grow with ESXi traffic
EOF
