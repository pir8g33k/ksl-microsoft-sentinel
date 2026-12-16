# Deployment guide: Windows DNS servers to Microsoft Sentinel (Azure Arc + AMA)

Everything in this solution, from a DNS server that is already onboarded to Azure Arc to working DNS detections. The full write-up is on the blog: [How to Monitor Windows DNS Servers with Microsoft Sentinel (Azure Arc + AMA): The Complete Guide](https://www.jameseduard.com/how-to-monitor-windows-dns-servers-with-microsoft-sentinel-azure-arc-ama/).

![Architecture](images/architecture.png)

## Contents

- [Step 0: Prerequisites](#step-0-prerequisites)
- [Step 1: Tag the DNS servers](#step-1-tag-the-dns-servers)
- [Step 2: Enable DNS logging](#step-2-enable-dns-logging)
- [Step 3: Install the connector](#step-3-install-the-connector)
- [Step 4: Deploy the DNS DCRs](#step-4-deploy-the-dns-dcrs)
- [Step 5: Cover new DNS servers with Azure Policy](#step-5-cover-new-dns-servers-with-azure-policy)
- [Step 6: Deploy the Sentinel content](#step-6-deploy-the-sentinel-content)
- [Step 7: Validate](#step-7-validate)
- [Step 8: Tune and enable the rules](#step-8-tune-and-enable-the-rules)
- [Rollback](#rollback)

## Step 0: Prerequisites

| Requirement | Detail |
| --- | --- |
| Foundation | Every DNS server onboarded with [WindowsServerOnPrem](../../WindowsServerOnPrem): Azure Arc, AMA, `Heartbeat` arriving |
| DNS servers | Windows Server 2016 or later; Windows Server 2012 R2 with KB2956577 |
| Content hub | **Windows Server DNS** solution installed (contains *Windows DNS Events via AMA*) |
| Permissions | Local administrator on the DNS servers; Monitoring Contributor (DCRs); Resource Policy Contributor (Step 5); Microsoft Sentinel Contributor (content) |
| Change | Approved change for enabling analytical logging on production DNS servers |

```bash
SUB=<subscription-id>
SENTINEL_RG=rg-sentinel
WS_NAME=law-sentinel
WS_ID=$(az monitor log-analytics workspace show -g $SENTINEL_RG -n $WS_NAME --query id -o tsv)
DNS_RG=rg-arc-dns          # resource group that holds the DNS server Arc resources
LOCATION=southeastasia
```

## Step 1: Tag the DNS servers

```bash
for S in DNS01 DNS02 DC01; do
  az connectedmachine update -g $DNS_RG -n $S --tags DnsServer=true
done
```

Tags are replaced as a set by `az connectedmachine update --tags`: include existing tags (for example `Role=DomainController`) in the same command, or use `az tag update --operation merge`.

## Step 2: Enable DNS logging

On every DNS server, as Administrator:

```powershell
.\DNS\Enable-DnsAnalyticalLog.ps1 -WhatIf
.\DNS\Enable-DnsAnalyticalLog.ps1
.\DNS\Get-DnsLoggingStatus.ps1
```

Many servers at once:

```powershell
Invoke-Command -ComputerName DNS01, DNS02, DC01 -FilePath .\DNS\Enable-DnsAnalyticalLog.ps1
```

| Log | Setting | Why |
| --- | --- | --- |
| `Microsoft-Windows-DNSServer/Analytical` | Enabled, circular, 1 GB | Source of every query event; circular so it never stops when full |
| `Microsoft-Windows-DNSServer/Audit` | Enabled (default), 256 MB | Zone and record changes survive an outage |

`Get-DnsLoggingStatus.ps1` also flags zones that allow transfers to any server, zones with nonsecure dynamic updates, and existing wildcard, WPAD or ISATAP records.

## Step 3: Install the connector

In Microsoft Sentinel: **Content hub > Windows Server DNS > Install**. The connector page (**Data connectors > Windows DNS Events via AMA**) is where filters can also be managed in the portal.

## Step 4: Deploy the DNS DCRs

```bash
./DCR/deploy-dns-dcr.sh $SENTINEL_RG $WS_ID
```

| Template | Source | Table | Notes |
| --- | --- | --- | --- |
| [`dcr-windows-dns-queries.json`](../DCR/dcr-windows-dns-queries.json) | DNS analytical log via the `MicrosoftDnsAgent` extension | `ASimDnsActivityLogs` | Excludes 256, 260, 261, 279, 280 by default (`filters` parameter) |
| [`dcr-windows-dns-audit.json`](../DCR/dcr-windows-dns-audit.json) | `Microsoft-Windows-DNSServer/Audit` | `Event` | Whole channel |

Filter rules: each filter **removes** events that match all of its rules (AND); events matching any filter (OR) are dropped. `DnsQuery` takes a comma-separated list with `*.` wildcards that match subdomains only.

Portal alternative for the query DCR: on the connector page, **Create data collection rule**, add the DNS servers, then **Add data collection filters**. The portal manages one DNS DCR per workspace.

## Step 5: Cover new DNS servers with Azure Policy

```bash
Q=$(az monitor data-collection rule show -g $SENTINEL_RG -n dcr-win-dns-queries --query id -o tsv)
A=$(az monitor data-collection rule show -g $SENTINEL_RG -n dcr-win-dns-audit --query id -o tsv)
./Policy/assign-dns-dcr-policy.sh $DNS_RG $LOCATION $Q $A
```

New DNS servers still need the analytical log enabled (Step 2); the policy only handles the association.

## Step 6: Deploy the Sentinel content

```bash
az deployment group create -g $SENTINEL_RG \
  --template-file Package/mainTemplate.json \
  --parameters workspace=$WS_NAME enableRules=false
```

Deploys the `WindowsDnsEvents` parser, 8 analytic rules (disabled) and 8 hunting queries.

## Step 7: Validate

```kusto
WindowsDnsEvents
| where TimeGenerated > ago(1h)
| summarize Events = count(), LastSeen = max(TimeGenerated) by DnsServer, Kind, EventID
| order by DnsServer asc, Kind asc, EventID asc
```

Expect 257 and 258 from every DNS server; 256, 260, 261, 279 and 280 absent; audit events after the first dynamic update or change. Then run the hunting query **Ingestion volume by DNS server and event type**.

Test events in a lab:

```powershell
Resolve-DnsName "ksl-test-$(Get-Random).invalid-domain-for-test.com" -Server dns01 -ErrorAction SilentlyContinue   # 258 NXDOMAIN
Resolve-DnsName microsoft.com -Type TXT -Server dns01                                                              # 257 TXT
Add-DnsServerResourceRecordA -ZoneName contoso.local -Name ksl-test -IPv4Address 192.0.2.10                       # audit 515
Remove-DnsServerResourceRecord -ZoneName contoso.local -Name ksl-test -RRType A -Force                            # audit 516
```

Acceptance checklist:

- [ ] Analytical log enabled, circular, 1 GB+ on every DNS server
- [ ] Every DNS server tagged and associated with both DCRs
- [ ] `MicrosoftDnsAgent` extension *Succeeded* on every DNS server
- [ ] 257/258 arriving from every server; excluded types absent
- [ ] Test record produces audit 515 and 516
- [ ] Daily volume measured and accepted

## Step 8: Tune and enable the rules

| Rule | Edit | Get the values from |
| --- | --- | --- |
| Zone transfer requested by an unexpected client | `AllowedSecondaries` | Your secondary DNS servers; `Get-DnsServerZone \| Select ZoneName, SecondaryServers` |
| DNS tunneling | `AllowedDomains`, thresholds | Hunting: *TXT and NULL query volume by client*, *Unusually long query names* |
| NXDOMAIN storm | Thresholds | Hunting: *Top talking clients and domains* (failure rate) |
| Query for a domain in threat intelligence | Indicator table | `ThreatIntelIndicators` or the legacy table (DETECTIONS.md) |

Run each rule's query over 7 days in Logs, then enable it in **Analytics**. See [DETECTIONS.md](DETECTIONS.md).

## Rollback

| Undo | How |
| --- | --- |
| Stop collection | Delete the DCR associations (`dcra-dcr-win-dns-queries`, `dcra-dcr-win-dns-audit`) or the DCRs |
| Disable analytical logging | `wevtutil sl "Microsoft-Windows-DNSServer/Analytical" /e:false` |
| Policy | `az policy assignment delete -n ksl-dcra-dns-queries` and `-n ksl-dcra-dns-audit` at the scope |
| Content | Delete the rules in **Analytics** and the `WindowsDnsEvents` function |
