# VMware ESXi for Microsoft Sentinel (Syslog via AMA)

Gets VMware ESXi host logs into Microsoft Sentinel through a Linux syslog forwarder running the Azure Monitor Agent, then turns them into detections. This solution replaces the deprecated MMA-based VMware ESXi connector with a full, deployable set: forwarder configs, ESXi scripts, data collection rule templates, a normalizing parser, 15 analytic rules and 8 hunting queries.

![Architecture](docs/images/architecture.png)

## Quick start

```bash
# 1. Content: parser + rules (disabled for tuning) + hunting queries
az deployment group create -g <sentinel-rg> --template-file Package/mainTemplate.json \
  --parameters workspace=<workspace-name> enableRules=false

# 2. Forwarder (on the Linux VM, with the log partition mounted on /data)
sudo ./Forwarder/install-forwarder.sh

# 3. DCR + AMA + association
./DCR/deploy-dcr.sh <sentinel-rg> <workspace-resource-id> <AzureVM|ArcServer> <forwarder-name>
```

```powershell
# 4. ESXi hosts (all hosts in vCenter)
./ESXi/Set-EsxiSyslog.ps1 -VCenter vcenter.contoso.local -LogHost "tcp://<forwarder-ip>:514"
```

Then verify with the queries in [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md#step-6-verify-ingestion) and enable the rules.

## Contents

| Folder | What is in it |
| --- | --- |
| [Data Connectors](Data%20Connectors) | Connector definition for VMware ESXi via Syslog (AMA): instructions, sample queries, connectivity check |
| [Parsers](Parsers) | `ESXiEvents`: normalizes ESXi syslog into one schema (event type, user, source IP, VM, shell command). `VMwareESXi`: drop-in function with the same name as the Microsoft solution's parser, for its rules and workbook |
| [Analytic Rules](Analytic%20Rules) | 15 scheduled rules: root logins, brute force, SSH/shell/lockdown changes, password and account changes, execInstalledOnly, VM kill and mass power-off, logging tampering, unsigned VIBs, host gone silent |
| [Hunting Queries](Hunting%20Queries) | 8 queries: root login baseline, new login sources, failed logins, shell history, remote access timeline, VM power activity, NFC transfers, log volume |
| [DCR](DCR) | ARM templates for the data collection rule and the AMA install plus association, and a deploy script |
| [Forwarder](Forwarder) | rsyslog listener, rule that keeps ESXi logs on `/data/syslog/exsivmware/<host>/<date>.log` instead of `/var/log`, housekeeping job, install script (AppArmor/SELinux handled) |
| [ESXi](ESXi) | PowerCLI scripts to configure and audit every host, and an esxcli script for one host |
| [Watchlists](Watchlists) | Optional `ESXiHosts` watchlist template |
| [Package](Package) | ARM templates built from the YAML: `mainTemplate.json`, or `parser.json`, `analyticRules.json`, `huntingQueries.json` separately, plus the optional `parser-VMwareESXi.json` |
| [docs](docs) | [Deployment guide](docs/DEPLOYMENT.md), [detections](docs/DETECTIONS.md), [troubleshooting](docs/TROUBLESHOOTING.md) |

## The ESXiEvents parser

Every rule and hunting query reads from `ESXiEvents()`, not from `Syslog` directly. The parser:

- keeps only ESXi hosts (from the `ESXiHosts` watchlist, or detected because they emit `hostd`, `vpxa`, `vmkernel` and other ESXi-only processes);
- handles the legacy (`info hostd[123]`) and RFC 5424 (`In(166) Hostd[123]:`) message formats;
- extracts `ActorUsername`, `SrcIpAddr`, `VmPath`, `VmName`, `CommandLine`, `SubComponent` and `OperationId`;
- classifies each row into an `EventType` such as `LogonSuccess`, `LogonFailure`, `SshEnabled`, `ShellCommand` or `VmPoweredOff`.

It runs side by side with a `VMwareESXi` function: either Microsoft's from the Content hub solution, or the one in `Parsers/VMwareESXi.yaml`, which keeps Microsoft's rules and workbook working with Syslog via AMA. Deploy only one of those two, because they share a name.

## Relationship to the Microsoft solution

The [Azure-Sentinel VMwareESXi solution](https://github.com/Azure/Azure-Sentinel/tree/master/Solutions/VMWareESXi) ships a parser, rules and a workbook, but its connector is deprecated and its setup instructions describe the retired Log Analytics agent. This solution covers the collection side end to end with AMA, and adds its own parser and detections. You can install the Microsoft solution as well to get its workbook.

## Validation status

The parser and rules were written against common ESXi 7.0 and 8.0 message formats and have not been tested against every build. Validate them against your own data before relying on them (see [TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md#testing-a-rule-end-to-end)). Pull requests with sample messages from other builds are welcome.

## Related guide

Full write-up with background: [How to Send VMware ESXi Logs to Microsoft Sentinel (Syslog via AMA): The Complete Guide](https://www.jameseduard.com/how-to-send-vmware-esxi-logs-to-microsoft-sentinel-syslog-via-ama/).
