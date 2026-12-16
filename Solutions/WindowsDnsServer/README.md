# Windows DNS Server for Microsoft Sentinel (Azure Arc + AMA)

Detects DNS-based attacks from on-premises **Windows DNS servers** in Microsoft Sentinel: DNS tunneling, DGA-style NXDOMAIN storms, threat intelligence domain matches, unexpected zone transfers, ADIDNS wildcard and WPAD records, and DNS server tampering. It adds what DNS needs on top of the [On-Prem Windows Server](../WindowsServerOnPrem) foundation: enabling the DNS analytical log, the **Windows DNS Events via AMA** query DCR with exclusion filters, a separate DCR for the DNS audit log, a parser that joins both, 8 analytic rules and 8 hunting queries.

Full walkthrough on the blog: [How to Monitor Windows DNS Servers with Microsoft Sentinel (Azure Arc + AMA): The Complete Guide](https://www.jameseduard.com/how-to-monitor-windows-dns-servers-with-microsoft-sentinel-azure-arc-ama/)

![Architecture](docs/images/architecture.png)

## Quick start

1. Onboard every DNS server with [WindowsServerOnPrem](../WindowsServerOnPrem) and tag its Arc resource `DnsServer=true`. Domain controllers that run DNS keep their [WindowsDomainController](../WindowsDomainController) DCR as well.
2. On each DNS server:

   ```powershell
   .\DNS\Enable-DnsAnalyticalLog.ps1
   .\DNS\Get-DnsLoggingStatus.ps1
   ```

3. In Sentinel, install **Windows Server DNS** from Content hub, then:

   ```bash
   ./DCR/deploy-dns-dcr.sh rg-sentinel <workspace-resource-id>
   ./Policy/assign-dns-dcr-policy.sh rg-arc-dns southeastasia <query-dcr-id> <audit-dcr-id>
   az deployment group create -g rg-sentinel --template-file Package/mainTemplate.json \
     --parameters workspace=<workspace-name> enableRules=false
   ```

4. Validate with [docs/DEPLOYMENT.md, Step 7](docs/DEPLOYMENT.md#step-7-validate), set the allow lists ([Step 8](docs/DEPLOYMENT.md#step-8-tune-and-enable-the-rules)) and enable the rules.

## Contents

| Folder | What is in it |
| --- | --- |
| [DNS](DNS) | `Enable-DnsAnalyticalLog.ps1` (analytical log on, circular, 1 GB; audit log 256 MB; idempotent), `Get-DnsLoggingStatus.ps1` (log settings, DNS extension, query load, zone transfer and dynamic update settings, forwarders, wildcard/WPAD records) |
| [DCR](DCR) | `dcr-windows-dns-queries.json` (MicrosoftDnsAgent extension, `ASimDnsActivityLogs`, exclusion filters), `dcr-windows-dns-audit.json` (DNS audit channel to `Event`), `deploy-dns-dcr.sh` (deploy both and associate by tag) |
| [Policy](Policy) | `assign-dns-dcr-policy.sh`: DCR association policies for both DCRs on the DNS resource group |
| [Data Connectors](Data%20Connectors) | Connector definition with steps, sample queries and connectivity checks |
| [Parsers](Parsers) | `WindowsDnsEvents`: queries and audit changes with one schema, plus `ParentDomain`, `Subdomain`, `RecordName`, `Zone` |
| [Analytic Rules](Analytic%20Rules) | 8 rules: tunneling, NXDOMAIN storm, threat intelligence match, unexpected zone transfer, wildcard/WPAD/ISATAP record, zone deleted or transfer opened, server configuration or policy changed, server stopped sending queries |
| [Hunting Queries](Hunting%20Queries) | 8 queries: top talkers, abused TLDs, TXT/NULL volume, newly observed domains, long query names, change timeline, manual record changes, volume |
| [Package](Package) | ARM templates built from the YAML |
| [docs](docs) | [Deployment guide](docs/DEPLOYMENT.md), [detections](docs/DETECTIONS.md), [troubleshooting](docs/TROUBLESHOOTING.md) |

## What is collected

| Source | Events | Table | Filter |
| --- | --- | --- | --- |
| DNS analytical log | 257, 258, 259, 262, 263-278 (responses, failures, timeouts, dynamic updates, zone transfers) | `ASimDnsActivityLogs` | Excludes 256, 260, 261, 279, 280 |
| DNS audit log | 513-582 (zones, records, forwarders, settings, policies, DNSSEC) | `Event` | None |

## Notes

- **The analytical log is off by default.** Without it the connector receives nothing.
- **The DNS connector collects analytical events only.** Audit events need `dcr-windows-dns-audit.json`.
- **Connector filters exclude** what they match: AND inside a filter, OR between filters.
- **The portal shows one DNS DCR per workspace;** extra DCRs deployed by ARM still work.
- Never exclude your internal zones or broad parent domains such as `*.microsoft.com`.

## Rebuild the package

```bash
pip install pyyaml
python3 tools/build_package.py Solutions/WindowsDnsServer
```
