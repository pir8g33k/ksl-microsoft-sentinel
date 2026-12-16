# On-Prem Windows Server for Microsoft Sentinel (Azure Arc + AMA)

Gets Security events from **on-premises Windows Servers** into Microsoft Sentinel through **Azure Arc**, the **Azure Monitor Agent (AMA)** and **Data Collection Rules**, then turns them into detections. It covers the whole path for servers that never left the data centre: pre-flight checks, the audit policy Windows needs, at-scale Arc onboarding, DCRs, Azure Policy for new servers, a parser scoped to Arc machines, 12 analytic rules, 9 hunting queries and agent health monitoring.

Full walkthrough on the blog: [How to Ingest On-Prem Windows Server Logs into Microsoft Sentinel (Azure Arc + AMA): The Complete Guide](https://www.jameseduard.com/how-to-ingest-on-prem-windows-server-logs-into-microsoft-sentinel-azure-arc-ama/)

![Architecture](docs/images/architecture.png)

## Quick start

```powershell
# On each server (as Administrator)
.\Arc\Invoke-ArcPreflight.ps1 -Region southeastasia
.\Arc\Install-ArcAgent.ps1 -TenantId <tenant> -SubscriptionId <sub> -ResourceGroup rg-arc-servers `
    -Location southeastasia -ServicePrincipalId <appId> -ServicePrincipalSecret (Read-Host -AsSecureString)
```

```bash
# From a workstation with Azure CLI
./Arc/New-ArcOnboardingServicePrincipal.sh <sub> rg-arc-servers                      # once, before onboarding
./DCR/deploy-dcr.sh rg-sentinel <workspace-resource-id> rg-arc-servers --with-system-app
./Policy/assign-ama-dcr-policy.sh /subscriptions/<sub>/resourceGroups/rg-arc-servers southeastasia <dcr-id>
az deployment group create -g rg-sentinel --template-file Package/mainTemplate.json \
  --parameters workspace=<workspace-name> enableRules=false
```

Set the audit policy from [AuditPolicy/GPO-SETTINGS.md](AuditPolicy/GPO-SETTINGS.md) first, validate with [docs/DEPLOYMENT.md, Step 7](docs/DEPLOYMENT.md#step-7-validate), then enable the rules.

## Contents

| Folder | What is in it |
| --- | --- |
| [Arc](Arc) | `Invoke-ArcPreflight.ps1` (OS, TLS, endpoints, proxy, MMA check), `Install-ArcAgent.ps1` (silent install + service principal connect, proxy, tags), `New-ArcOnboardingServicePrincipal.sh` (least-privilege onboarding identity) |
| [AuditPolicy](AuditPolicy) | `GPO-SETTINGS.md` (advanced audit policy per Event ID), `Set-AuditPolicyBaseline.ps1` (language-independent auditpol baseline), `Get-AuditPolicyStatus.ps1` (compliance check) |
| [DCR](DCR) | Security DCR with XPath for every Event ID the rules use (`SecurityEvent`), optional System/Application DCR (`Event`), AMA + association template for Arc machines, `deploy-dcr.sh` for a whole resource group |
| [Policy](Policy) | `assign-ama-dcr-policy.sh`: built-in Azure Policies that install AMA and associate the DCR on every new Arc server |
| [Server](Server) | `Test-AmaCollection.ps1`: on-server check of Arc, AMA, downloaded DCR config and XPath matches |
| [Data Connectors](Data%20Connectors) | Connector definition: instructions, sample queries, connectivity check |
| [Parsers](Parsers) | `OnPremWindowsEvents`: SecurityEvent rows from Arc machines with a readable `EventType` and `LogonTypeName` |
| [Analytic Rules](Analytic%20Rules) | 12 rules: success after failures, password spray, lockout surge, log cleared, privileged group add, account created, suspicious service, explicit credential fan-out, suspicious PowerShell, audit policy change, server stopped sending Security events, Arc heartbeat lost |
| [Hunting Queries](Hunting%20Queries) | 9 queries: Arc/AMA health, data freshness, missing Event IDs, ingestion cost, RDP logons, new logon sources, rare processes, services and tasks, servers that never reported |
| [Watchlists](Watchlists) | Optional `OnPremWindowsServers` inventory |
| [Package](Package) | ARM templates built from the YAML: `mainTemplate.json`, or `parser.json`, `analyticRules.json`, `huntingQueries.json` separately |
| [docs](docs) | [Deployment guide](docs/DEPLOYMENT.md), [detections](docs/DETECTIONS.md), [troubleshooting](docs/TROUBLESHOOTING.md) |

## Event IDs collected

| Event ID | Meaning | Used by |
| --- | --- | --- |
| 4624 / 4625 | Logon success / failure | Success after failures, password spray, RDP and new-source hunting |
| 4648 | Logon with explicit credentials | Explicit credential fan-out |
| 4672 | Special privileges assigned | Hunting (drop on busy DCs to save cost) |
| 4688 | Process created (with command line) | Suspicious PowerShell, rare processes |
| 4697 / 4698 | Service installed / scheduled task created | Suspicious service, persistence timeline |
| 4719 | Audit policy changed | Audit policy change |
| 4720, 4722, 4724, 4725, 4726, 4738 | User account lifecycle | Account created |
| 4728 / 4732 / 4756 | Member added to a security group | Privileged group add |
| 4740 | Account locked out | Lockout surge |
| 1102 | Security log cleared | Log cleared |

## Notes

- **On-prem only.** The parser keeps rows whose `_ResourceId` is an Azure Arc machine. Azure VMs use the VM extension, not Arc; call `OnPremWindowsEvents(true)` to include them.
- **Security events must use the `Microsoft-SecurityEvent` stream.** Sent through a plain Windows Event Logs DCR they land in `Event`, where Sentinel's built-in content and these rules do not look.
- **Audit policy decides what exists.** XPath only filters what Windows already writes.
- **Remove the legacy MMA agent** once AMA is confirmed, or every event is ingested twice.
- For any Windows server with an XPath DCR (Azure VMs included), see [Windows Security Events](../WindowsSecurityEvents). Do not deploy the overlapping rules from both solutions.

## Rebuild the package

```bash
pip install pyyaml
python3 tools/build_package.py Solutions/WindowsServerOnPrem
```
