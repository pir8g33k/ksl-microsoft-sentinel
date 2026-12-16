# Troubleshooting

Work through the hops in order: the DNS server writes the event, AMA and its DNS extension read it, the DCR sends it, the table receives it. For Arc, AMA and DCR association problems in general, see the foundation [WindowsServerOnPrem troubleshooting](../../WindowsServerOnPrem/docs/TROUBLESHOOTING.md).

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| No rows in `ASimDnsActivityLogs` | Analytical log not enabled | `DNS\Enable-DnsAnalyticalLog.ps1`; check with `DNS\Get-DnsLoggingStatus.ps1` |
| Analytical log enabled, still nothing | DNS extension missing or failed; server not associated with the query DCR | Arc machine > Extensions (`MicrosoftDnsAgent`); `az monitor data-collection rule association list --resource <arc-id>` |
| Logging stopped after some hours | Analytical log in *Do not overwrite* mode and full | Re-run the enable script (it sets circular mode) |
| Analytical channel missing | Windows Server 2012 R2 without KB2956577 | Install the hotfix |
| Only some event types arrive | Exclusion filters remove more than intended | Filters remove matches: AND inside a filter, OR across filters; check the `filters` parameter |
| Queries arrive, audit events do not | Audit DCR missing or not associated | Deploy `dcr-windows-dns-audit.json`; confirm the channel with `Get-WinEvent -ListLog *DNS*` |
| `SrcIpAddr` is 127.0.0.1 | Recursive events (260/261) or a local forwarder | Keep the recursion filter; check client resolver settings |
| All clients appear as one IP | Clients resolve through a firewall DNS proxy, NAT or another resolver | Collect on the resolver clients use, or pivot to Defender for Endpoint DNS events |
| Portal shows only one DNS DCR | Portal limitation | DCRs deployed by ARM still collect |
| Tunneling rule fires on a CDN or AV vendor | Long hashed labels are normal for some services | Add the parent domain to `AllowedDomains` |
| CPU increase on a very busy DNS server | Analytical logging at very high query rates | Check query load in `Get-DnsLoggingStatus.ps1`; exclude more event types |

## Useful commands

```powershell
Get-WinEvent -ListLog 'Microsoft-Windows-DNSServer/*' | Select-Object LogName, IsEnabled, LogMode, MaximumSizeInBytes
wevtutil gl "Microsoft-Windows-DNSServer/Analytical"
Get-DnsServerStatistics | Select-Object -ExpandProperty QueryStatistics
Get-DnsServerZone | Select-Object ZoneName, ZoneType, DynamicUpdate, SecureSecondaries
Get-DnsServerForwarder
```

```kusto
ASimDnsActivityLogs
| where TimeGenerated > ago(1h)
| summarize count() by DnsServer = tostring(split(_ResourceId, "/")[-1]), EventOriginalType
```
