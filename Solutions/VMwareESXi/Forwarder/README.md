# Forwarder

The Linux VM that receives ESXi and vCenter syslog on port 514, hands every message to the Azure Monitor Agent (AMA), and keeps local copies per host.

## Where to start

| Task | Read |
|---|---|
| Full setup of rsyslog on the forwarder | `rsyslog/README.md` |
| One folder per ESXi host (instead of one folder for all ESXi logs) | `rsyslog-per-host/15-esxi-per-host.conf`, with the steps in `rsyslog/README.md` Step 2 |
| Build the forwarder from scratch | `install-forwarder.sh` |
| Daily cleanup of old local copies | `cleanup-old-logs.sh` (runs from cron, see `rsyslog/README.md` Step 6) |

## Files

| File or folder | Purpose |
|---|---|
| `install-forwarder.sh` | Installs rsyslog, prepares `/data/syslog/esxi`, installs the rsyslog files, adds the cron job and opens the firewall ports |
| `cleanup-old-logs.sh` | Compresses finished daily files and deletes files older than the retention period |
| `rsyslog/` | The rsyslog listener and partition files, plus the setup guide |
| `rsyslog-per-host/` | The optional per-host partition file for ESXi and vCenter |

## Local path

ESXi logs are written under `/data/syslog/esxi/`. Use the generic folder name for any new host or site.

## Before you deploy

- Mount a dedicated partition on `/data`.
- Fill in the device IPs in `rsyslog-per-host/15-esxi-per-host.conf`, if you use it.
- Associate the forwarder with the DCR (see `DCR/README.md`).
