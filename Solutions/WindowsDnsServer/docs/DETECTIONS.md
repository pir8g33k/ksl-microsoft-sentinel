# Detections

All rules and hunting queries read the `WindowsDnsEvents()` parser (`Kind == "Query"` for analytical events, `Kind == "Audit"` for audit events), except the health rule and the volume query, which read `ASimDnsActivityLogs` and `Heartbeat` directly.

## Analytic rules

| Rule | Severity | Frequency / period | Logic | Tuning |
| --- | --- | --- | --- | --- |
| Windows DNS - DNS tunneling: many long, unique subdomains under one domain | High | 1h / 1h | One client, 100+ unique subdomains, average length 30+, same parent domain | `AllowedDomains` (CDNs, AV vendors with hashed labels), thresholds |
| Windows DNS - NXDOMAIN storm from one client (DGA) | Medium | 1h / 1h | One client, 100+ NXDOMAIN for 50+ parent domains | Thresholds; exclude scanners |
| Windows DNS - Query for a domain in threat intelligence | High | 1h / 14d | Query name or parent domain matches an active `domain-name` indicator | Indicator confidence; legacy table below |
| Windows DNS - Zone transfer requested by an unexpected client | High | 1h / 1h | Events 266 (IXFR) or 270 (AXFR) from a client not in `AllowedSecondaries` | `AllowedSecondaries` |
| Windows DNS - Wildcard, WPAD or ISATAP record created (ADIDNS abuse) | High | 15m / 15m | Audit 515/519 for `*`, `wpad`, `isatap` | None; pre-create intended records |
| Windows DNS - Zone deleted or zone transfer or update setting changed | High | 1h / 1h | Audit 513, or 514 touching transfers, notify or dynamic update | Change windows |
| Windows DNS - Forwarder, root hints, server setting or DNS policy changed | Medium | 1h / 1h | Audit 537, 540, 541, 556, 557, 573, 577-582 | Change windows |
| Windows DNS - DNS server stopped sending query logs | Medium | 1h / 1d | Heartbeat in the last 30 minutes, no DNS query for 1 hour after data in the last day | `Silence` for quiet branch servers |

## Hunting queries

| Query | Use it to |
| --- | --- |
| Windows DNS - Top talking clients and domains | Spot new heavy clients and pick exclusion filter candidates |
| Windows DNS - Queries to frequently abused top-level domains | Find phishing and malware domains on cheap TLDs |
| Windows DNS - TXT and NULL query volume by client | Find tunneling below the rule threshold |
| Windows DNS - Domains resolved for the first time in 14 days | Find newly observed domains asked by only a few clients |
| Windows DNS - Unusually long query names | Find encoded payloads at low volume |
| Windows DNS - Record and zone changes timeline | Investigate DNS changes |
| Windows DNS - Manually created or deleted records | Compare manual record changes with change tickets (Powermad, dnstool) |
| Windows DNS - Ingestion volume by DNS server and event type | Measure cost and confirm the filters work |

## Analytical event IDs

| ID | Type | ID | Type |
| --- | --- | --- | --- |
| 256 | Query received | 268 | IXFR response in |
| 257 | Response success | 269 | AXFR request out |
| 258 | Response failure | 270 | AXFR request in |
| 259 | Ignored query | 271 | AXFR response out |
| 260 | Recursive query out | 272 | AXFR response in |
| 261 | Recursive response in | 273 | XFR notification in |
| 262 | Recursive query timeout | 274 | XFR notification out |
| 263 | Dynamic update in | 275 | XFR notify ACK in |
| 264 | Dynamic update response | 276 | XFR notify ACK out |
| 265 | IXFR request out | 277 | Update forward |
| 266 | IXFR request in | 278 | Update response in |
| 267 | IXFR response out | 279 / 280 | Internal lookup (CNAME / additional) |

## Legacy threat intelligence table

Workspaces that have not moved to `ThreatIntelIndicators` can replace the `Indicators` block of the threat intelligence rule with:

```kusto
let Indicators = ThreatIntelligenceIndicator
    | where TimeGenerated > ago(14d)
    | where Active and ExpirationDateTime > now() and isnotempty(DomainName)
    | summarize arg_max(TimeGenerated, ConfidenceScore, IndicatorId) by Domain = tolower(DomainName)
    | project Domain, Confidence = ConfidenceScore, Id = IndicatorId;
```

## Reducing ADIDNS abuse

The wildcard/WPAD rule detects the attack; these settings prevent it:

- Remove *Create all child objects* for **Authenticated Users** on AD-integrated zones where dynamic registration by clients is not needed (DHCP can register on their behalf).
- If WPAD is not used, create a static `wpad` record pointing to `0.0.0.0` (or keep it in the DNS global query block list) so nobody else can claim the name.
- Keep zone transfers limited to named secondaries (`Get-DnsLoggingStatus.ps1` reports zones open to any server).
