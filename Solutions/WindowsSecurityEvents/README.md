# Windows Security Events via AMA (Azure Arc + XPath)

Collects Windows Security and other event channels from on-premises and multicloud Windows servers into Microsoft Sentinel. Servers are onboarded with Azure Arc, the Azure Monitor Agent (AMA) is deployed through a Data Collection Rule (DCR), and custom XPath queries keep ingestion to the events the detections use.

Full walkthrough: [How to Ingest Windows Event Logs into Microsoft Sentinel (Azure Arc, AMA and XPath)](https://www.jameseduard.com/how-to-ingest-windows-event-logs-into-microsoft-sentinel-azure-arc-ama-xpath/)

![Architecture](docs/images/architecture.png)

## Contents

| Folder | What is in it |
| --- | --- |
| `DCR/` | `dcr-windows-security-xpath.json` (Security channel to `SecurityEvent`), `dcr-windows-events-xpath.json` (System, PowerShell, Defender, Sysmon to `Event`), `dcr-association.json` (AMA extension + DCR association for an Arc server or Azure VM) |
| `Analytic Rules/` | RDP brute force, Security event log cleared, member added to a privileged group |
| `Hunting Queries/` | AMA heartbeat by server, Event ID coverage per server, ingestion volume by server |
| `docs/` | Deployment steps and the architecture diagram |

No parser is needed: the rules query the built-in `SecurityEvent` table directly.

## Quick start

1. Onboard the servers to Azure Arc (`azcmagent show` reports **Connected**).
2. Install the **Windows Security Events** solution from the Sentinel Content hub.
3. Deploy the Security DCR:

   ```bash
   az deployment group create -g <dcr-rg> \
     --template-file DCR/dcr-windows-security-xpath.json \
     --parameters workspaceResourceId=<workspace-resource-id>
   ```

4. Optional: deploy `DCR/dcr-windows-events-xpath.json` the same way for the other channels.
5. Associate each server with the DCR:

   ```bash
   az deployment group create -g <server-rg> \
     --template-file DCR/dcr-association.json \
     --parameters machineType=ArcServer machineName=<server> dataCollectionRuleId=<dcr-resource-id>
   ```

6. Run the hunting queries to confirm heartbeats and Event IDs, then enable the analytic rules.

Test every XPath query on a server before adding it to a DCR:

```powershell
Get-WinEvent -LogName 'Security' -FilterXPath "*[System[(EventID=4625)]]" -MaxEvents 5
```

## Notes

- Security channel queries must go through the `Microsoft-SecurityEvent` stream (the Security DCR). Sent through a plain Windows Event Logs DCR they land in `Event`, where Sentinel's built-in content does not look.
- XPath only filters what Windows logs. Enable the matching advanced audit policy (logon, account management, process creation with command line) through Group Policy first.
