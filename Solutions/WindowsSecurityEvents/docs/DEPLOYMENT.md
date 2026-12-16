# Deployment

The complete guide, with the portal steps, XPath query library, KQL checks and troubleshooting, is on the blog:
[How to Ingest Windows Event Logs into Microsoft Sentinel (Azure Arc, AMA and XPath)](https://www.jameseduard.com/how-to-ingest-windows-event-logs-into-microsoft-sentinel-azure-arc-ama-xpath/)

## Order of work

1. **Prerequisites**: Sentinel workspace, Windows Server 2012 R2 or later, outbound TCP 443 to Azure, roles *Azure Connected Machine Onboarding*, *Monitoring Contributor* and *Microsoft Sentinel Contributor*, advanced audit policy in Group Policy.
2. **Azure Arc**: register `Microsoft.HybridCompute`, `Microsoft.GuestConfiguration` and `Microsoft.HybridConnectivity`, generate the onboarding script from **Azure Arc > Machines**, run it as Administrator, check with `azcmagent check` and `azcmagent show`.
3. **Sentinel solution**: install **Windows Security Events** from Content hub.
4. **DCRs**: deploy `DCR/dcr-windows-security-xpath.json` (and optionally `DCR/dcr-windows-events-xpath.json`) in the workspace region. Adjust the `xPathQueries` parameter to the Event IDs your detections need.
5. **Association**: deploy `DCR/dcr-association.json` per server and DCR, or scope the DCR to the Arc resource group in the portal.
6. **Validate**: run the hunting queries `WinSec-AmaHeartbeat`, `WinSec-EventIdCoverage` and `WinSec-IngestionVolume`.
7. **Detect**: enable the analytic rules and tune their thresholds.

## Where the data lands

| Data | Stream | Table |
| --- | --- | --- |
| Security channel | Microsoft-SecurityEvent | SecurityEvent |
| System, Application, PowerShell, Defender, Sysmon | Microsoft-Event | Event |
| Windows Event Collector (WEF) | Microsoft-WindowsEvent | WindowsEvent |
