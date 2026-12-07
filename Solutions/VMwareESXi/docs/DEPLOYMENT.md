# Deployment guide: VMware ESXi to Microsoft Sentinel (Syslog via AMA)

This guide takes ESXi logs from the hosts to working detections in seven steps. Every file it mentions is in this solution folder.

![Architecture](images/architecture.png)

ESXi hosts send syslog to a Linux forwarder running rsyslog and the Azure Monitor Agent (AMA). A data collection rule (DCR) sends the selected facilities to the **Syslog** table. The **ESXiEvents** function normalizes those rows, and the analytic rules and hunting queries read from it.

There is no ESXi-specific table. Everything lands in `Syslog`; `ESXiEvents` is a saved KQL function over it.

| Step | What | Files |
| --- | --- | --- |
| 1 | Deploy the parser, rules and hunting queries | `Package/` |
| 2 | Build the Linux syslog forwarder (ESXi logs kept on `/data/syslog/exsivmware`) | `Forwarder/` |
| 3 | Create and associate the DCR | `DCR/` |
| 4 | Configure syslog on the ESXi hosts | `ESXi/` |
| 5 | Confirm which hosts the parser sees | `Watchlists/` |
| 6 | Verify ingestion | queries below |
| 7 | Tune and switch on the rules | `Analytic Rules/` |

## Prerequisites

- **Log forwarder:** a Linux VM on an OS that AMA supports (Ubuntu 22.04/24.04 or RHEL 8/9). It must be a separate machine from the ESXi hosts. Size it at 2 vCPU and 4 GB RAM for a few dozen hosts, with a separate data disk mounted on `/data` for the local ESXi log copy.
- **Azure Arc:** an on-premises forwarder must be onboarded to Azure Arc before it can be associated with a DCR.
- **Azure roles:** Microsoft Sentinel Contributor (content), Monitoring Contributor (DCRs), Virtual Machine Contributor or Azure Connected Machine Resource Administrator (AMA extension).
- **ESXi access:** root or administrator through the Host Client, vCenter, SSH or PowerCLI.
- **Tools:** Azure CLI for the templates, VMware PowerCLI for the bulk host script.

| Flow | Source | Destination | Port |
| --- | --- | --- | --- |
| Syslog | ESXi hosts (vmk0 management IP) | Forwarder | TCP 514 (recommended) or UDP 514 |
| Agent upload | Forwarder | Azure Monitor / Log Analytics endpoints | TCP 443 outbound |
| Arc (on-prem only) | Forwarder | Azure Arc endpoints | TCP 443 outbound |

Allow 514 on any firewall between the ESXi management network and the forwarder.

## Step 1: Deploy the parser, rules and hunting queries

Deploy the content first, so the parser exists when data arrives. `Package/mainTemplate.json` deploys the `ESXiEvents` parser, 15 analytic rules and 8 hunting queries in one go. The rules depend on the parser, so the template creates it first.

```bash
az deployment group create \
  --resource-group <sentinel-rg> \
  --template-file Package/mainTemplate.json \
  --parameters workspace=<workspace-name> enableRules=false
```

`enableRules=false` creates the rules disabled so you can tune them first (Step 7). Allow 10 to 15 minutes before the `ESXiEvents` function is callable.

Prefer the portal? Go to **Deploy a custom template > Build your own template in the editor**, paste the template, and fill in the workspace name.

**Optional: the `VMwareESXi` function.** `Package/parser-VMwareESXi.json` deploys a `VMwareESXi` function (source: `Parsers/VMwareESXi.yaml`). It has the same name as the function in Microsoft's **VMware ESXi** Content hub solution, so that solution's rules, hunting queries and workbook keep working on data collected with Syslog via AMA. It is an independent implementation that keeps all Syslog columns and adds `Message`, `SubComponent`, `OperationId` and `SrcUserName`. Deploy either this one or Microsoft's: whichever is deployed last wins. The rules in this repo use `ESXiEvents` and do not depend on it.

```bash
az deployment group create -g <sentinel-rg> --template-file Package/parser-VMwareESXi.json --parameters workspace=<workspace-name>
```

## Step 2: Build the Linux syslog forwarder

The forwarder receives ESXi syslog on 514, hands every message to AMA, and keeps a local copy of the ESXi logs on a dedicated partition. ESXi logs never go to `/var/log/syslog` or `/var/log/messages`.

```
/data/syslog/exsivmware/
├── esx01.contoso.local/
│   ├── 2026-12-06.log.gz
│   └── 2026-12-07.log
└── esx02.contoso.local/
    └── 2026-12-07.log
```

**2.1 Mount the partition.** Add a separate disk, format it, and mount it on `/data` (for example through `/etc/fstab`). Size it for your retention: ESXi hosts typically produce from tens of MB to a few GB per host per day, depending on facilities and activity.

**2.2 Run the install script.** Copy the `Forwarder/` folder to the VM and run:

```bash
sudo ./install-forwarder.sh                  # stops if /data is not a mount point
sudo ./install-forwarder.sh --retention 60   # keep 60 days locally (default 30)
```

The script:

1. installs rsyslog;
2. creates `/data/syslog/exsivmware` owned by the rsyslog user (`syslog:adm` on Ubuntu/Debian, `root` on RHEL), allows writes there in the rsyslogd AppArmor profile (Ubuntu) or labels it `var_log_t` for SELinux (RHEL);
3. installs `rsyslog/05-esxi-listener.conf` (UDP and TCP 514 with a larger queue) and `rsyslog/15-esxi-custom-partition.conf`;
4. installs `cleanup-old-logs.sh` as a daily cron job that gzips finished files and deletes them after the retention period;
5. opens 514 in ufw or firewalld.

Microsoft's installer sets up the 514 listeners too. If you have already run it, the script detects them and skips its own listener file:

```bash
sudo wget -O Forwarder_AMA_installer.py https://raw.githubusercontent.com/Azure/Azure-Sentinel/master/DataConnectors/Syslog/Forwarder_AMA_installer.py && sudo python3 Forwarder_AMA_installer.py
```

**2.3 Why the file order matters.** rsyslog reads `/etc/rsyslog.d/` in file-name order, and the custom partition rule ends with `stop`:

| Order | File | What it does |
| --- | --- | --- |
| 1 | `10-azuremonitoragent-omfwd.conf` | Written by AMA when the DCR is associated (Step 3). Hands every message to AMA. |
| 2 | `15-esxi-custom-partition.conf` | Writes messages from the network (the ESXi hosts) to `/data/syslog/exsivmware/<host>/<date>.log`, then stops processing them. |
| 3 | `50-default.conf` | Distro defaults. Only the forwarder's own local logs reach it. |

After Step 3, check with `ls /etc/rsyslog.d/` that the AMA file sorts before `15-`. If it does not, rename `15-esxi-custom-partition.conf` so it sorts after the AMA file, then `sudo systemctl restart rsyslog`. Otherwise ESXi logs are written to `/data` but never reach Sentinel.

**2.4 No local copy wanted?** Install `rsyslog/20-drop-remote-local.conf.alternative` as `/etc/rsyslog.d/20-drop-remote-local.conf` instead of the custom partition rule. It drops ESXi messages after AMA has them. Do not install both.

## Step 3: Create and associate the DCR

`DCR/dcr-syslog-esxi.json` creates a Linux DCR that sends the chosen facilities to the `Syslog` table. `DCR/dcr-association.json` installs AMA on the forwarder (Azure VM or Arc machine) and associates it. `DCR/deploy-dcr.sh` runs both:

```bash
./DCR/deploy-dcr.sh <sentinel-rg> <workspace-resource-id> <AzureVM|ArcServer> <forwarder-name> [forwarder-rg]
```

Defaults: facilities `auth, authpriv, daemon, local4, user` at `Info` and above.

| Facility | Why |
| --- | --- |
| local4 | Used for hostd/vpxa events in community deployments |
| auth | Logins, SSH and shell activity (login, brute force and shell rules) |
| authpriv | Privileged authentication events |
| daemon | Service events |
| user | Catch-all for processes that do not set a facility |

Facility use varies by ESXi build. For the first day you can deploy with `facilityNames='["*"]'`, run query 2 in Step 6, then redeploy with only the facilities your hosts use. Avoid `Debug`: it multiplies volume and cost.

If the same forwarder also carries CEF (for example FortiGate), do not put the CEF facility in this DCR. The same facility in a Syslog DCR and a CEF DCR causes duplicate ingestion.

Portal alternative: **Microsoft Sentinel > Data connectors > Syslog via AMA > Create data collection rule**, select the forwarder, and set the facilities above.

## Step 4: Configure syslog on the ESXi hosts

Each host needs `Syslog.global.logHost` pointing at the forwarder and the outbound **syslog** firewall ruleset enabled. The value format is `protocol://address:port`, for example `tcp://10.10.10.50:514`. Separate several collectors with commas.

**All hosts in vCenter (PowerCLI):**

```powershell
./ESXi/Set-EsxiSyslog.ps1 -VCenter vcenter.contoso.local -LogHost "tcp://10.10.10.50:514" -WhatIf
./ESXi/Set-EsxiSyslog.ps1 -VCenter vcenter.contoso.local -LogHost "tcp://10.10.10.50:514"
```

The script sets the value, enables the ruleset, reloads syslog, sends a test message from each host and exports a CSV of the result. Run `ESXi/Get-EsxiSyslogStatus.ps1` weekly to catch hosts that drift after upgrades or rebuilds.

**One host over SSH:**

```bash
sh configure-esxi-syslog.sh tcp://10.10.10.50:514
```

**Host Client (ESXi 7/8):** **Host > Manage > System > Advanced settings**, edit `Syslog.global.logHost`, then **Networking > Firewall rules > syslog > Enable**.

**vSphere Client:** host **> Configure > System > Advanced System Settings > Edit**, set `Syslog.global.logHost`; then **Configure > System > Firewall > Edit**, tick **syslog** under outgoing connections.

**Host Profiles:** set the value in the profile so new or rebuilt hosts inherit it.

Disable SSH again when you finish. Otherwise the *SSH enabled on host* rule will fire.

Confirm on the forwarder that each host is sending:

```bash
sudo tcpdump -i any port 514 -A -c 20
```

## Step 5: Confirm which hosts the parser sees

`ESXiEvents` treats a host as ESXi when either:

1. it is listed in the **ESXiHosts** watchlist (see `Watchlists/README.md`), or
2. it sent an ESXi-only process (`hostd`, `vpxa`, `vmkernel`, `vobd`, `vmkwarning`, `hostd-probe`, `fdm`, `vmauthd`) within the lookback (default 1 day).

Auto-detection covers most estates. Add the watchlist if the DCR only collects auth facilities or a host is quiet for long periods.

## Step 6: Verify ingestion

Allow up to 20 minutes after associating the DCR.

**1. Are the hosts reaching the Syslog table?**

```kusto
Syslog
| where TimeGenerated > ago(1h)
| summarize Events = count(), LastSeen = max(TimeGenerated) by Computer, HostIP
| order by Events desc
```

**2. Which facilities and processes do they use?** Use this to trim the DCR.

```kusto
Syslog
| where TimeGenerated > ago(24h)
| where Computer in~ ("esx01.contoso.local", "esx02.contoso.local")
| summarize Events = count() by Facility, SeverityLevel, ProcessName
| order by Events desc
```

**3. Did the test message arrive?**

```kusto
Syslog
| where TimeGenerated > ago(1h)
| where SyslogMessage has "Sentinel syslog test"
```

**4. Does the parser return data, and does it classify events?**

```kusto
ESXiEvents()
| where TimeGenerated > ago(24h)
| summarize Events = count() by DvcHostname, Process, EventType
| order by Events desc
```

**5. Do logins parse correctly?** Log in to a host once over SSH and once in the Host Client, with one wrong password first.

```kusto
ESXiEvents()
| where TimeGenerated > ago(1h)
| where EventType in ("LogonSuccess", "LogonFailure")
| project TimeGenerated, DvcHostname, Process, EventType, ActorUsername, SrcIpAddr, Message
```

**6. Is the forwarder's agent healthy?**

```kusto
Heartbeat
| where Category == "Azure Monitor Agent"
| summarize LastHeartbeat = max(TimeGenerated) by Computer
```

If query 1 shows the hosts but query 4 is empty, see Step 5. If query 4 shows only `Other`, compare `RawMessage` with the patterns in `Parsers/ESXiEvents.yaml`: message wording differs between ESXi builds.

## Step 7: Tune and switch on the rules

See [DETECTIONS.md](DETECTIONS.md) for the full list. Recommended order:

1. Run each rule's query in **Logs** over 7 days and note normal activity, such as backup servers that log in as root or maintenance windows that power off VMs.
2. Add those exceptions to the rule (for example `AllowedSources` in *Direct root login to host*).
3. Enable the High-severity rules first, then the Medium ones.
4. Attach your notification or ticketing playbook under **Automated response**.

The rules are written for common ESXi 7.0 and 8.0 message formats. Test them in a lab or against a week of your own data before relying on them; [TROUBLESHOOTING.md](TROUBLESHOOTING.md) covers what to do when a rule never fires.
