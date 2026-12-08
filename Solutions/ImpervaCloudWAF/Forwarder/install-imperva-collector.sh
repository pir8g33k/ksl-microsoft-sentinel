#!/usr/bin/env bash
# Prepares a Linux VM as the Imperva Cloud WAF -> Microsoft Sentinel collector (Path B: syslog / CEF via AMA).
#
# Imperva Cloud WAF cannot send syslog. This collector pulls the SIEM log files from Imperva's
# log repository (Imperva API delivery method) with Imperva's own incapsula-logs-downloader,
# and replays every CEF event to the local rsyslog on 127.0.0.1:514 (TCP). The Azure Monitor
# Agent then sends them to the CommonSecurityLog table through the CEF DCR (../DCR).
#
# What it does
#   1. Installs rsyslog, git and Python 3 (plus build tools when --with-decryption is used)
#   2. Creates the 'imperva' service account and the working folders
#   3. Installs incapsula-logs-downloader at a pinned commit in /opt/imperva/logs-downloader (venv)
#   4. Writes /etc/incapsula/logs/config/Settings.Config (required by the script, values come from the env file)
#      and /etc/imperva/logs-downloader.env (API credentials, mode 0640) if it does not exist yet
#   5. Installs the rsyslog config:
#        05-imperva-listener.conf   TCP 514 on 127.0.0.1 only (skipped if a listener is already loaded,
#                                   e.g. by Microsoft's installer or the FortiGate / ESXi solutions)
#        12-imperva-drop-local.conf keeps Imperva events out of /var/log/syslog and /var/log/messages
#   6. Installs and enables the imperva-logs systemd service (started once the env file is filled in)
#
# What it does NOT do
#   - Install the Azure Monitor Agent: AMA installs when this machine is associated with the DCR (../DCR).
#     On-premises machines must be onboarded to Azure Arc first.
#
# Usage:
#   sudo ./install-imperva-collector.sh                    # unencrypted Imperva logs (recommended)
#   sudo ./install-imperva-collector.sh --with-decryption  # Imperva log encryption on: adds M2Crypto + pycryptodome
#   sudo ./install-imperva-collector.sh --ref <commit|tag> # different downloader version
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_URL="https://github.com/imperva/incapsula-logs-downloader.git"
REF="03cdb86f93aecfe2f9efbc0465ec7db511540c3f"   # master on 2025-04-28, tested layout: script/LogsDownloader.py
INSTALL_DIR="/opt/imperva/logs-downloader"
CONFIG_DIR="/etc/incapsula/logs/config"
ENV_FILE="/etc/imperva/logs-downloader.env"
DATA_DIR="/var/lib/imperva"
LOG_DIR="/var/log/incapsula/logsDownloader"
DECRYPTION=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --with-decryption) DECRYPTION=true; shift ;;
    --ref) REF="$2"; shift 2 ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

if [[ $EUID -ne 0 ]]; then
  echo "Run as root (sudo)." >&2
  exit 1
fi

echo "[1/6] Installing packages"
if command -v apt-get >/dev/null 2>&1; then
  apt-get update -y
  apt-get install -y rsyslog git python3 python3-venv python3-pip
  if [[ "$DECRYPTION" == true ]]; then
    apt-get install -y swig build-essential python3-dev libssl-dev
  fi
elif command -v dnf >/dev/null 2>&1; then
  dnf install -y rsyslog git python3 python3-pip
  if [[ "$DECRYPTION" == true ]]; then
    dnf install -y swig gcc gcc-c++ make python3-devel openssl-devel
  fi
else
  echo "Unsupported package manager (need apt-get or dnf)." >&2
  exit 1
fi
systemctl enable --now rsyslog

echo "[2/6] Service account and folders"
id imperva >/dev/null 2>&1 || useradd --system --home-dir "$DATA_DIR" --shell /usr/sbin/nologin imperva
install -d -m 0750 -o imperva -g imperva "$DATA_DIR" "$DATA_DIR/incoming" "$DATA_DIR/process" "$LOG_DIR"
install -d -m 0750 -o imperva -g imperva /etc/incapsula /etc/incapsula/logs "$CONFIG_DIR" "$CONFIG_DIR/keys"
install -d -m 0750 -o root -g imperva /etc/imperva

echo "[3/6] Installing incapsula-logs-downloader ($REF)"
if [[ ! -d "$INSTALL_DIR/.git" ]]; then
  git clone "$REPO_URL" "$INSTALL_DIR"
fi
git -C "$INSTALL_DIR" fetch --quiet origin
git -C "$INSTALL_DIR" checkout --quiet "$REF"
[[ -f "$INSTALL_DIR/script/LogsDownloader.py" ]] || { echo "script/LogsDownloader.py not found at $REF" >&2; exit 1; }
python3 -m venv "$INSTALL_DIR/venv"
"$INSTALL_DIR/venv/bin/pip" install --quiet --upgrade pip
# Only requests is needed for unencrypted logs; the crypto libraries are imported only for encrypted files.
"$INSTALL_DIR/venv/bin/pip" install --quiet "requests>=2.32" "urllib3>=2.2" certifi
if [[ "$DECRYPTION" == true ]]; then
  "$INSTALL_DIR/venv/bin/pip" install --quiet pycryptodome M2Crypto
fi
chown -R root:root "$INSTALL_DIR"

echo "[4/6] Configuration"
# The script requires Settings.Config with every key present; values set in the env file override it.
if [[ ! -f "$CONFIG_DIR/Settings.Config" ]]; then
  install -m 0640 -o imperva -g imperva "$INSTALL_DIR/config/Settings.Config.template" "$CONFIG_DIR/Settings.Config"
  # Neutralise the template's sample credentials; the real ones live in the env file.
  sed -i -e 's/^IMPERVA_API_ID=.*/IMPERVA_API_ID=/' -e 's/^IMPERVA_API_KEY=.*/IMPERVA_API_KEY=/' \
         -e 's#^IMPERVA_API_URL=.*#IMPERVA_API_URL=#' "$CONFIG_DIR/Settings.Config"
fi
if [[ ! -f "$ENV_FILE" ]]; then
  install -m 0640 -o root -g imperva "$SCRIPT_DIR/logs-downloader.env.example" "$ENV_FILE"
  ENV_CREATED=true
else
  ENV_CREATED=false
fi

echo "[5/6] rsyslog configuration"
if grep -Eqs '^\s*(module\(load="imtcp"|\$ModLoad imtcp)' /etc/rsyslog.conf /etc/rsyslog.d/*.conf; then
  echo "  imtcp already loaded (Microsoft installer or another solution). Skipping 05-imperva-listener.conf."
  if ! grep -Eqs 'maxMessageSize' /etc/rsyslog.conf /etc/rsyslog.d/*.conf; then
    sed -i '1i global(maxMessageSize="64k")' /etc/rsyslog.conf
    echo "  Added global(maxMessageSize=\"64k\") to the top of /etc/rsyslog.conf (Imperva events exceed 8 KB)."
  fi
else
  install -m 0644 "$SCRIPT_DIR/rsyslog/05-imperva-listener.conf" /etc/rsyslog.d/05-imperva-listener.conf
fi
install -m 0644 "$SCRIPT_DIR/rsyslog/12-imperva-drop-local.conf" /etc/rsyslog.d/12-imperva-drop-local.conf
rsyslogd -N1
systemctl restart rsyslog

echo "[6/6] systemd service"
install -m 0644 "$SCRIPT_DIR/imperva-logs.service" /etc/systemd/system/imperva-logs.service
systemctl daemon-reload
systemctl enable imperva-logs
if [[ "$ENV_CREATED" == true ]] || grep -q '^IMPERVA_API_ID=<' "$ENV_FILE"; then
  echo "  $ENV_FILE needs your Imperva SIEM API ID, key and log server URL. The service is enabled but not started."
else
  systemctl restart imperva-logs
fi

cat <<EOF

Done. Next steps
  1. Fill in $ENV_FILE (Imperva: Account Management > SIEM Logs > Log Configuration > Imperva API connection),
     then: sudo systemctl restart imperva-logs && sudo systemctl status imperva-logs
  2. Associate this machine with the CEF DCR (../DCR/deploy-dcr.sh). AMA installs on association.
  3. Confirm AMA's rsyslog file sorts BEFORE the Imperva drop rule:
       ls /etc/rsyslog.d/
     Expected order: 10-azuremonitoragent-omfwd.conf, 12-imperva-drop-local.conf, ...
     If the AMA file sorts after 12-, rename the Imperva file (e.g. to 13-...) and restart rsyslog,
     otherwise Imperva events are dropped before they reach Sentinel.
  4. Check:
       journalctl -u imperva-logs -f                       # downloader: index and files processed
       tail -f $LOG_DIR/*.log
       sudo tcpdump -i lo -A -s0 port 514 | grep -m3 'CEF:0|Incapsula'   # downloader -> rsyslog (PRI <30> = daemon.info)
       sudo tcpdump -i lo -A port 28330 -c 5                # rsyslog -> AMA
EOF
