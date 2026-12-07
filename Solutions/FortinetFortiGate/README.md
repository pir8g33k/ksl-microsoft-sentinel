# Fortinet FortiGate for Microsoft Sentinel (CEF via AMA)

Gets Fortinet FortiGate firewall logs into Microsoft Sentinel through a Linux syslog forwarder running the Azure Monitor Agent, then turns them into detections. The Microsoft solution's device-specific *Fortinet via AMA* connector is deprecated and the solution ships no analytic rules or parser; this solution covers the collection side end to end with the generic **CEF via AMA** connector and adds a normalizing parser, 11 analytic rules and 7 hunting queries.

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

```
# 4. FortiGate (CLI or FortiManager CLI template)
config log syslogd setting
    set status enable
    set server "<forwarder-ip>"
    set port 514
    set mode reliable
    set facility local7
    set format cef
end
```

Then apply the logging baseline in [FortiGate/fortigate-logging-baseline.conf](FortiGate/fortigate-logging-baseline.conf), verify with the queries in [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md#step-7-verify-ingestion) and enable the rules.

## Contents

| Folder | What is in it |
| --- | --- |
| [Data Connectors](Data%20Connectors) | Connector definition for FortiGate via CEF (AMA): instructions, sample queries, connectivity check |
| [Parsers](Parsers) | `FortiGateEvents`: normalizes FortiGate CEF from `CommonSecurityLog` into one schema (event type, admin and VPN logins, config changes, IPS, antivirus, traffic) |
| [Analytic Rules](Analytic%20Rules) | 11 scheduled rules: admin and SSL VPN brute force, success after failures, admin login from a public IP, new admin account, logging tampering, firmware change, critical IPS, malware, scans against the firewall, firewall gone silent |
| [Hunting Queries](Hunting%20Queries) | 7 queries: failed logins, VPN logins by country, new admin login sources, config change timeline, top denied sources, top IPS signatures, log volume and cost |
| [DCR](DCR) | ARM templates for the CEF data collection rule and the AMA install plus association, and a deploy script |
| [Forwarder](Forwarder) | rsyslog listener, rule that keeps FortiGate logs on `/data/syslog/fortigate/<firewall-ip>/<date>.log` instead of `/var/log`, housekeeping job, install script (AppArmor/SELinux handled) |
| [FortiGate](FortiGate) | FortiOS CLI: syslog to the forwarder, SOC logging baseline, login hardening |
| [Watchlists](Watchlists) | Optional `FortiGateAdminSources` watchlist of approved management IPs |
| [Package](Package) | ARM templates built from the YAML: `mainTemplate.json`, or `parser.json`, `analyticRules.json`, `huntingQueries.json` separately |
| [docs](docs) | [Deployment guide](docs/DEPLOYMENT.md), [detections](docs/DETECTIONS.md), [troubleshooting](docs/TROUBLESHOOTING.md) |

## The FortiGateEvents parser

Every rule and hunting query reads from `FortiGateEvents()`, not from `CommonSecurityLog` directly. The parser:

- keeps only FortiGate rows (`DeviceVendor == "Fortinet"`, `DeviceProduct` starting with `Fortigate`);
- uses the 5-digit FortiOS message ID in `DeviceEventClassID` (32001, 32002, 44546, 44547, 32103, 39424, 39426) and the `type:subtype` category to classify each row into an `EventType` such as `AdminLogonFailure`, `ConfigChange`, `VpnLogonFailure`, `IpsDetection` or `TrafficDeny`;
- extracts Fortinet-only fields from `AdditionalExtensions` (`FTNTFGT*` keys): VDOM, log level, configuration path and object, SSL VPN remote IP, source country, IPS signature and severity;
- resolves the user from `SourceUserName` or `DestinationUserName` (admin logins use `duser`).

## TCP or UDP

Microsoft's Fortinet connector instructions ask for TCP 514, and TCP (`set mode reliable`) does not lose events silently on a busy link, so the examples here use it. UDP (`set mode udp`) is the FortiGate default and is fully supported by the forwarder: change one line in [FortiGate/fortigate-syslog.conf](FortiGate/fortigate-syslog.conf) and open UDP 514 instead.

## Running alongside the VMware ESXi solution

Both solutions can share one forwarder. The FortiGate rule (`12-`) runs before the ESXi catch-all (`15-`), the installer never loads the listener modules twice, and each solution has its own DCR and facility. See [DEPLOYMENT.md](docs/DEPLOYMENT.md#running-alongside-the-vmware-esxi-solution).

## Relationship to the Microsoft solution

The [Azure-Sentinel Fortinet FortiGate solution](https://github.com/Azure/Azure-Sentinel/tree/master/Solutions/Fortinet%20FortiGate%20Next-Generation%20Firewall%20connector%20for%20Microsoft%20Sentinel) ships data connectors (its *Fortinet via AMA* connector is now deprecated), a workbook and playbooks, but no analytic rules or parser. Install it from the Content hub as well to get the workbook and playbooks; this solution adds collection, parsing and detections.

## Validation status

The parser and rules were written against FortiOS 7.x CEF output and the documented FortiOS log message IDs, and have not been tested against every FortiOS build. Fortinet-specific fields in `AdditionalExtensions` can differ between releases. Validate against your own data before relying on the detections (see [DEPLOYMENT.md](docs/DEPLOYMENT.md#step-7-verify-ingestion) and [TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md)). Pull requests with sample messages from other builds are welcome.

## Related guide

Full write-up with background: [How to Ingest FortiGate Firewall Logs into Microsoft Sentinel (CEF via AMA): The Complete Guide](https://www.jameseduard.com/how-to-ingest-fortigate-firewall-logs-into-microsoft-sentinel-cef-via-ama-the-complete-guide/).
