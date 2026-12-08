# Troubleshooting

Work hop by hop, in pipeline order. A problem upstream makes everything downstream look broken. On the server, `Server/Test-AmaCollection.ps1` checks hops 1 to 4 in one run.

| Hop | What can go wrong | Fastest check |
| --- | --- | --- |
| 1. Windows writes the event | Audit subcategory not enabled, GPO overwrites local auditpol, Security log too small | `AuditPolicy/Get-AuditPolicyStatus.ps1` |
| 2. Arc agent connected | Outbound 443 blocked, proxy not set, clock skew, expired after 45 days offline | `azcmagent show`, `azcmagent check` |
| 3. AMA installed and running | Extension failed, blocked by AppLocker/EDR, legacy MMA conflict | Arc machine > Extensions; `Get-Process MonAgent*` |
| 4. AMA has the DCR | DCR not associated, association to the wrong DCR | `C:\WindowsAzure\Resources\AMADataStore.*\mcs\configchunks` not empty |
| 5. XPath matches | Typo, wrong channel name, filter excludes everything | `Get-WinEvent -LogName Security -FilterXPath "<filter>" -MaxEvents 5` |
| 6. Data lands in the right table | Security queries in a plain Windows Event Logs DCR (lands in `Event`), wrong workspace | DCR > Data sources (stream `Microsoft-SecurityEvent`) and Destinations |
| 7. Parser returns the rows | `_ResourceId` not an Arc machine (Azure VM), parser not deployed yet | `SecurityEvent \| take 5 \| project Computer, _ResourceId` |

## Common problems

| Symptom | Cause and fix |
| --- | --- |
| Arc **Connected**, nothing in Sentinel | No AMA or no DCR association. Run `DCR/deploy-dcr.sh` or check Policy > Remediation |
| `Heartbeat` works, `SecurityEvent` empty | DCR not associated, XPath excludes everything, or audit policy off. Run `Server/Test-AmaCollection.ps1` |
| Security events in `Event`, not `SecurityEvent` | Security channel collected through a Windows Event Logs DCR (`Microsoft-Event`). Move those queries to `dcr-windows-security-onprem.json` |
| `OnPremWindowsEvents()` empty but `SecurityEvent` has rows | Rows come from Azure VMs, or `_ResourceId` is empty because the data still comes from MMA. Use `OnPremWindowsEvents(true)` or finish the MMA removal |
| Some Event IDs never arrive | Audit subcategory missing (see `AuditPolicy/GPO-SETTINGS.md`). 1102, 4719, 4697, 4698 are rare by nature |
| `CommandLine` empty on 4688 | *Include command line in process creation events* not enabled |
| Duplicate events | Two DCRs with the same XPath on one server, or MMA still installed. Check `az monitor data-collection rule association list --resource <arc-id>` |
| Arc **Disconnected** | Server offline or endpoints blocked. `azcmagent check --location <region>`; fix the firewall or proxy |
| Arc **Expired** | Offline for 45+ days. `azcmagent disconnect --force-local-only`, delete the Azure resource, onboard again |
| `azcmagent connect` fails with AuthorizationFailed | Service principal lacks *Azure Connected Machine Onboarding* on the resource group, or the secret expired |
| Policy compliant but no AMA | Remediation task not run for existing machines. **Policy > Remediation > Create remediation task** |
| Logs from network shares or WEF missing | AMA reads local event logs only. For Windows Event Forwarding, install AMA on the collector and collect `ForwardedEvents` |

## Useful commands

```powershell
# Arc
azcmagent show
azcmagent check --location southeastasia
azcmagent logs --full                     # zip for Microsoft support

# AMA
Get-Process MonAgent* | Select-Object Name, StartTime
Get-ChildItem "C:\WindowsAzure\Resources\AMADataStore.*\mcs\configchunks"
Get-ChildItem "C:\ProgramData\GuestConfig\extension_logs"

# Audit policy
auditpol /get /category:*
.\AuditPolicy\Get-AuditPolicyStatus.ps1
```

```bash
az connectedmachine show -g <arc-rg> -n <server> --query "{status:status, agent:agentVersion, lastStatus:lastStatusChange}"
az connectedmachine extension list -g <arc-rg> --machine-name <server> -o table
az monitor data-collection rule association list --resource $(az connectedmachine show -g <arc-rg> -n <server> --query id -o tsv) -o table
```
