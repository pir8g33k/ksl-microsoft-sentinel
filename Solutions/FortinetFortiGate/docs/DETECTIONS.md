# Detections

All rules and hunting queries read from the `FortiGateEvents()` parser, not from `CommonSecurityLog` directly (except the log volume query, which needs `_BilledSize`). Rules are deployed **disabled** by `Package/mainTemplate.json` when you pass `enableRules=false`: tune them first.

## Analytic rules

| Rule | Severity | Frequency / period | Logic | Tuning |
| --- | --- | --- | --- | --- |
| FortiGate - Multiple failed administrator logins (brute force) | Medium | 10m / 10m | 5+ `AdminLogonFailure` (32002) from one source | `Threshold`; pair with `admin-lockout-threshold` |
| FortiGate - SSL VPN brute force or password spraying | Medium | 10m / 10m | 10+ `VpnLogonFailure` (39426) from one source, or 5+ distinct accounts | `FailureThreshold`, `AccountThreshold`. Quiet if SSL VPN is not used (FortiOS 7.6.3+ removes tunnel mode) |
| FortiGate - Successful login after repeated failures | High | 15m / 1h | 5+ admin or VPN failures, then a success from the same source on the same firewall | `FailureThreshold` |
| FortiGate - Administrator login from a public or unapproved source | High | 15m / 15m | `AdminLogonSuccess` from a non-RFC1918 IP not in `FortiGateAdminSources` | Add approved IPs to the watchlist |
| FortiGate - New administrator account created | Medium | 1h / 1h | `ConfigChange` on `system.admin` with action Add | None usually needed |
| FortiGate - Logging or log forwarding configuration changed | High | 1h / 1h | `ConfigChange` on any `log.*` path | Suppress during approved change windows |
| FortiGate - Firmware upgraded or changed | Medium | 1h / 1h | `FirmwareChange` (32103) | Expected during maintenance |
| FortiGate - Critical or high severity IPS detection | Medium | 15m / 15m | `IpsDetection` with `ThreatSeverity` critical or high, grouped by source, target, signature | Exclude known scanners or test hosts |
| FortiGate - Malware detected by antivirus | Medium | 15m / 15m | `MalwareDetection`, blocked or passed | Raise severity for `DvcAction` = passed |
| FortiGate - Scan or probing against the firewall itself | Low | 10m / 10m | `LocalInDeny`: 10+ ports or 200+ hits from one source | Needs `local-in-deny-unicast enable` |
| FortiGate - Firewall stopped sending logs | Medium | 1h / 1d | A firewall seen in the last day, silent for 1 hour | `SilenceThreshold` for quiet sites |

## Hunting queries

| Query | Use it to |
| --- | --- |
| FortiGate - Failed login summary | Tune brute force thresholds; spot slow password spraying over 7 days |
| FortiGate - SSL VPN logins by country | Find accounts logging in from countries they never use |
| FortiGate - New administrator login source | Admin logins from a source not seen in the previous 14 days |
| FortiGate - Configuration change timeline | Compare every change with change tickets |
| FortiGate - Top denied sources | Spot scanners and misconfigured clients |
| FortiGate - Top IPS signatures | Tune IPS profiles; find attacks that were only monitored |
| FortiGate - Log volume and cost by category | Decide which traffic logs to filter or move to a cheaper table plan |

## Parser fields used by the rules

| Field | Source |
| --- | --- |
| `EventId` | `DeviceEventClassID` (5-digit FortiOS message ID, e.g. 32002) |
| `EventType` | Derived from `EventId`, `DeviceEventCategory` (`cat`) and `DeviceAction` |
| `ActorUsername` | `SourceUserName`, else `DestinationUserName` (admin logins use `duser`) |
| `SrcIpAddr` | `SourceIP`, else `FTNTFGTremip` (SSL VPN remote IP) |
| `AdminInterface` | `SourceProcessName` (`sproc`, e.g. `https(203.0.113.10)`) |
| `CfgPath`, `CfgObject`, `CfgAttribute` | `FTNTFGTcfgpath`, `FTNTFGTcfgobj`, `FTNTFGTcfgattr` |
| `ThreatName`, `ThreatSeverity` | `FTNTFGTattack` or `FTNTFGTvirus`, `FTNTFGTseverity` |
| `SrcCountry`, `Vdom`, `LogId`, `LogLevel` | `FTNTFGTsrccountry`, `FTNTFGTvd`, `FTNTFGTlogid`, `FTNTFGTlevel` |

## Testing a rule end to end

1. Generate the event (see [DEPLOYMENT.md, Step 7](DEPLOYMENT.md#step-7-verify-ingestion)).
2. Run the rule's query in **Logs** over the last hour and confirm it returns a row.
3. In **Analytics**, open the rule and use **Test with current data**, then enable it.
