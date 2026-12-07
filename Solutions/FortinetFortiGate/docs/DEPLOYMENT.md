# Deployment guide: Fortinet FortiGate to Microsoft Sentinel (CEF via AMA)

This guide deploys the full solution: content (parser, rules, hunting queries), the Linux log forwarder, the data collection rule (DCR), and the FortiGate configuration. Plan for about an hour, plus time to tune the rules against a few days of real data.

![Architecture](images/architecture.png)

Data path: FortiGate sends syslog in CEF format to rsyslog on the forwarder (port 514). rsyslog hands every message to the Azure Monitor Agent on `localhost:28330`; the CEF DCR sends the FortiGate facility to the `CommonSecurityLog` table. The `12-fortigate-custom-partition.conf` rule also keeps a local copy on `/data/syslog/fortigate/<firewall-ip>/<date>.log` and stops the messages from reaching `/var/log`.

## Step 1: Prerequisites

| Item | Notes |
| --- | --- |
| Microsoft Sentinel workspace | Contributor (or Microsoft Sentinel Contributor + Log Analytics Contributor) on the workspace resource group |
| Linux forwarder | A distro supported by the Azure Monitor Agent (for example Ubuntu 22.04/24.04 LTS, RHEL 8/9), Python 3, `sudo` |
| Azure Arc | On-premises or other-cloud forwarders must be onboarded to Azure Arc first. Azure VMs need nothing extra |
| `/data` partition | A dedicated disk mounted on `/data` for the local archive (skip with `--no-archive`) |
| Network | FortiGate to forwarder on TCP (recommended) or UDP 514; forwarder outbound HTTPS 443 to Azure Monitor and Arc endpoints |
| Permissions for the DCR | Monitoring Contributor on the resource group that holds the DCR and the forwarder |
| Azure CLI | For `az deployment group create` (Package and DCR) |

Microsoft Sentinel is moving into the Microsoft Defender portal and, after 31 March 2027, is available only there. The steps use Azure portal names; in the Defender portal the same pages sit under **Microsoft Sentinel > Configuration**.

## Step 2: Deploy the content

```bash
az deployment group create -g <sentinel-rg> \
  --template-file Package/mainTemplate.json \
  --parameters workspace=<workspace-name> enableRules=false
```

This deploys the `FortiGateEvents` parser, 11 analytic rules (disabled, so you can tune them first) and 7 hunting queries. To deploy the pieces separately, use `Package/parser.json` first, then `Package/analyticRules.json` and `Package/huntingQueries.json`.

Optional: create the **FortiGateAdminSources** watchlist ([Watchlists/README.md](../Watchlists/README.md)) with the public IPs allowed to manage your firewalls.

Also install the Microsoft solution **Fortinet FortiGate Next-Generation Firewall connector for Microsoft Sentinel** from the Content hub if you want its workbook and playbooks. It ships no analytic rules or parser, so it does not overlap with this solution.

## Step 3: Prepare the /data partition

Attach a data disk (in Azure: a managed data disk on the VM) and mount it on `/data`:

```bash
lsblk                                   # find the new disk, e.g. /dev/sdc
sudo parted /dev/sdc --script mklabel gpt mkpart primary xfs 0% 100%
sudo mkfs.xfs /dev/sdc1
sudo mkdir -p /data
echo "UUID=$(sudo blkid -s UUID -o value /dev/sdc1) /data xfs defaults,nofail 0 2" | sudo tee -a /etc/fstab
sudo mount -a && df -h /data
```

Size it from your daily volume times the retention (default 30 days), plus headroom. After a full day: `du -sh /data/syslog/fortigate/*/$(date +%F).log`.

## Step 4: Build the forwarder

Copy the `Forwarder` folder to the forwarder and run:

```bash
sudo ./install-forwarder.sh                  # local archive on /data (default)
sudo ./install-forwarder.sh --retention 60   # keep 60 days
sudo ./install-forwarder.sh --no-archive     # no local copy; FortiGate logs only go to Sentinel
```

The script installs rsyslog, prepares `/data/syslog/fortigate` (ownership, AppArmor on Ubuntu/Debian, SELinux on RHEL), installs the listener (unless one is already loaded) and the FortiGate rule, adds the daily cleanup job, and opens 514 in ufw or firewalld.

### Files on the forwarder

| File | Created by | What it does |
| --- | --- | --- |
| `/etc/rsyslog.conf` or `/etc/rsyslog.d/05-fortigate-listener.conf` | OS + Microsoft installer, or this solution | UDP and TCP listeners on 514, `maxMessageSize=64k` |
| `/etc/rsyslog.d/10-azuremonitoragent-omfwd.conf` | Azure Monitor Agent | Forwards every message to AMA on `127.0.0.1:28330`. Do not edit |
| `/etc/rsyslog.d/12-fortigate-custom-partition.conf` | This solution | FortiGate CEF to `/data/syslog/fortigate/<ip>/<date>.log`, then `stop` |
| `/etc/rsyslog.d/15-esxi-custom-partition.conf` | VMware ESXi solution, if installed | All other remote messages to the ESXi folder |
| `/etc/rsyslog.d/50-default.conf` | OS | Local system logs only; FortiGate never reaches it |
| `/etc/cron.d/fortigate-log-cleanup` | This solution | Daily gzip and expiry |

**File order matters.** The AMA file must sort before `12-fortigate-...`, or `stop` blocks forwarding to Sentinel. The FortiGate rule must sort before `15-esxi-...`, or FortiGate logs end up in the ESXi folder. Check after Step 5 with `ls /etc/rsyslog.d/`.

## Step 5: Create the DCR and associate the forwarder

```bash
./DCR/deploy-dcr.sh <sentinel-rg> <workspace-resource-id> <AzureVM|ArcServer> <forwarder-name> [forwarder-rg] [--skip-agent]
```

`--skip-agent` leaves an existing AMA installation alone (for example when the ESXi solution already installed it). The DCR collects facility `local7` at `Info` and above into `CommonSecurityLog`.

Portal alternative: **Data connectors > Common Event Format (CEF) via AMA > Open connector page > + Create data collection rule**. Select the forwarder under **Resources**. If the wizard shows a **Collect** tab, set `LOG_LOCAL7` to `LOG_INFO` and every other facility to none; if not, the rule collects CEF from all facilities.

Do not collect `local7` in a Syslog via AMA DCR on the same forwarder, or every event is stored twice (once in `Syslog`, once in `CommonSecurityLog`).

## Step 6: Configure the FortiGates

Apply, in order (CLI or FortiManager CLI template):

1. [FortiGate/fortigate-syslog.conf](../FortiGate/fortigate-syslog.conf): CEF to the forwarder on 514, facility `local7`. TCP (`set mode reliable`) is what Microsoft's Fortinet instructions specify; UDP (`set mode udp`) is the FortiGate default and works, but drops silently under load.
2. [FortiGate/fortigate-logging-baseline.conf](../FortiGate/fortigate-logging-baseline.conf): implicit-deny and local-in logging, event categories, syslog filter at `information`, policy and security-profile logging.
3. [FortiGate/fortigate-login-hardening.conf](../FortiGate/fortigate-login-hardening.conf): admin and SSL VPN lockouts.

Which logs the SOC needs, and why:

| Log group | FortiOS type / subtype | Used by | Priority | Volume |
| --- | --- | --- | --- | --- |
| Admin and system events | event / system | Admin brute force, admin from public IP, config and firmware changes, logging tampering | Must have | Low |
| VPN events | event / vpn | SSL VPN brute force, success after failures, VPN logins by country | Must have | Low |
| User authentication | event / user | Investigations, user-to-IP mapping | Must have | Low |
| Local-in traffic | traffic / local | Scan or probing against the firewall | Must have | Medium |
| Denied traffic | traffic / forward (deny) | Top denied sources | Must have | Medium to high |
| IPS | utm / ips | Critical or high IPS detection, top IPS signatures | Must have | Low to medium |
| Antivirus, web filter, DNS filter, application control | utm / virus, webfilter, dns, app-ctrl | Malware detected, investigations | Recommended | Medium |
| Allowed traffic | traffic / forward (accept) | Investigations, threat-intelligence matching | Recommended, consider a lower-cost table plan | Very high |

## Step 7: Verify ingestion

On the forwarder:

```bash
sudo tcpdump -i any port 514 -A -c 20        # look for CEF:0|Fortinet|Fortigate
sudo tcpdump -i lo port 28330 -A -c 20       # rsyslog handing messages to AMA
ls /etc/rsyslog.d/                           # 10-azuremonitoragent... before 12-fortigate...
ls -R /data/syslog/fortigate | head          # one folder per firewall
grep -c Fortinet /var/log/syslog             # must not grow with FortiGate traffic
```

In Sentinel (Logs), allow 5 to 20 minutes after the first message:

```kusto
// Events per firewall in the last hour
CommonSecurityLog
| where TimeGenerated > ago(1h)
| where DeviceVendor == "Fortinet" and DeviceProduct startswith "Fortigate"
| summarize Events = count(), LastSeen = max(TimeGenerated) by DeviceName, DeviceExternalID, DeviceVersion

// The parser returns rows and classifies them
FortiGateEvents()
| where TimeGenerated > ago(1h)
| summarize count() by EventType
| order by count_ desc

// Nothing landing as raw syslog (duplication or format not CEF)
Syslog
| where TimeGenerated > ago(1h)
| where SyslogMessage has "CEF:0|Fortinet" or ProcessName =~ "FortiGate"
| take 10

// The forwarder's agent is reporting
Heartbeat
| where Computer has "<forwarder-name>"
| summarize LastHeartbeat = max(TimeGenerated) by Computer, OSType, Version
```

Then generate test events on purpose (wrong admin password two or three times, a successful admin login, a harmless config change such as an address-object comment, a blocked connection, `diagnose log test` on the FortiGate) and confirm each one appears in `FortiGateEvents()` with the expected `EventType`:

| Test | Expected `EventId` / `EventType` |
| --- | --- |
| Wrong admin password | 32002 / AdminLogonFailure |
| Admin login | 32001 / AdminLogonSuccess |
| Config change | 44547 (or 44546) / ConfigChange |
| SSL VPN wrong password (if SSL VPN is used) | 39426 / VpnLogonFailure |
| Connection to a blocked port | TrafficDeny |
| Probe of a closed service on the firewall | LocalInDeny |

Also check that `ActorUsername`, `SrcIpAddr`, `CfgPath` and `ThreatSeverity` are populated where expected. Fortinet-only fields come from `AdditionalExtensions` and can differ between FortiOS releases; adjust the parser if a field is empty on your version.

## Step 8: Tune and enable the rules

Review each rule's threshold against a week of data ([DETECTIONS.md](DETECTIONS.md)), add approved admin sources to the watchlist, then enable the rules in **Analytics** (or redeploy with `enableRules=true`).

## Running alongside the VMware ESXi solution

Both solutions can share one forwarder:

- Install the ESXi solution first or second; `install-forwarder.sh` detects an existing listener and does not load the modules twice.
- `12-fortigate-custom-partition.conf` runs before `15-esxi-custom-partition.conf`, so FortiGate logs go to `/data/syslog/fortigate/` and everything else remote goes to the ESXi folder.
- Use separate DCRs (Syslog via AMA for ESXi on `auth, authpriv, daemon, local4, user`; CEF via AMA for FortiGate on `local7`). Keep the facilities apart.
- Deploy the FortiGate association with `--skip-agent` if AMA is already installed.

## Related guide

Background and the reasoning behind each choice: [How to Ingest FortiGate Firewall Logs into Microsoft Sentinel (CEF via AMA): The Complete Guide](https://www.jameseduard.com/how-to-ingest-fortigate-firewall-logs-into-microsoft-sentinel-cef-via-ama-the-complete-guide/).
