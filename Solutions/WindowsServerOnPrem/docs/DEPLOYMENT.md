# Deployment guide: on-prem Windows Server to Microsoft Sentinel (Azure Arc + AMA)

Step-by-step deployment of everything in this solution, from a server that has never seen Azure to working detections in Microsoft Sentinel. The full write-up with background and screenshots-level portal steps is on the blog: [How to Ingest On-Prem Windows Server Logs into Microsoft Sentinel (Azure Arc + AMA): The Complete Guide](https://www.jameseduard.com/how-to-ingest-on-prem-windows-server-logs-into-microsoft-sentinel-azure-arc-ama/).

![Architecture](images/architecture.png)

## Contents

- [Step 0: Prerequisites](#step-0-prerequisites)
- [Step 1: Pre-flight check on the servers](#step-1-pre-flight-check-on-the-servers)
- [Step 2: Audit policy](#step-2-audit-policy)
- [Step 3: Onboard the servers to Azure Arc](#step-3-onboard-the-servers-to-azure-arc)
- [Step 4: Deploy the DCRs and the Azure Monitor Agent](#step-4-deploy-the-dcrs-and-the-azure-monitor-agent)
- [Step 5: Cover new servers with Azure Policy](#step-5-cover-new-servers-with-azure-policy)
- [Step 6: Deploy the Sentinel content](#step-6-deploy-the-sentinel-content)
- [Step 7: Validate](#step-7-validate)
- [Step 8: Enable and tune the rules](#step-8-enable-and-tune-the-rules)
- [Rollback](#rollback)

## Step 0: Prerequisites

| Requirement | Detail |
| --- | --- |
| Servers | Windows Server 2012 R2 to 2025, Desktop Experience or Server Core, local administrator access |
| Network | Outbound HTTPS (TCP 443) to the Azure Arc and Azure Monitor endpoints, direct, through a proxy, or through Arc Private Link |
| Azure | Subscription with `Microsoft.HybridCompute`, `Microsoft.GuestConfiguration`, `Microsoft.HybridConnectivity` and `Microsoft.AzureArcData` registered (the service principal script does it) |
| Roles | *Azure Connected Machine Onboarding* (onboarding identity), *Monitoring Contributor* and *Log Analytics Contributor* (DCRs, AMA), *Microsoft Sentinel Contributor* (content), *Resource Policy Contributor* (Step 5) |
| Workspace | Log Analytics workspace with Microsoft Sentinel enabled; note its resource ID |
| Tools | Azure CLI 2.50+ (`az login`), PowerShell 5.1+ on the servers |

Set these once in your shell; the commands below use them:

```bash
SUB=<subscription-id>
SENTINEL_RG=rg-sentinel
WS_NAME=law-sentinel
WS_ID=$(az monitor log-analytics workspace show -g $SENTINEL_RG -n $WS_NAME --query id -o tsv)
ARC_RG=rg-arc-servers
LOCATION=southeastasia        # same region as the workspace
az group create -n $ARC_RG -l $LOCATION
```

## Step 1: Pre-flight check on the servers

Copy `Arc/Invoke-ArcPreflight.ps1` to each server and run it as Administrator:

```powershell
.\Invoke-ArcPreflight.ps1 -Region southeastasia
# behind a proxy
.\Invoke-ArcPreflight.ps1 -Region southeastasia -Proxy http://proxy.contoso.local:8080
```

It checks the OS build, TLS 1.2, outbound HTTPS to every Arc and Azure Monitor endpoint, time skew, an existing Arc agent, the legacy MMA agent, and that the machine is not an Azure VM. Fix every **FAIL** before continuing.

## Step 2: Audit policy

AMA can only collect events Windows writes. Apply the settings in [`AuditPolicy/GPO-SETTINGS.md`](../AuditPolicy/GPO-SETTINGS.md) in a GPO linked to the server OUs, then on a sample server:

```powershell
gpupdate /force
.\AuditPolicy\Get-AuditPolicyStatus.ps1
```

Workgroup or lab servers: `.\AuditPolicy\Set-AuditPolicyBaseline.ps1` sets the same baseline locally (it only switches settings on, never off).

## Step 3: Onboard the servers to Azure Arc

### Option A: a few servers (portal script)

**Azure Arc > Machines > Add/Create > Add a machine > Add a single server > Generate script**, choose `$ARC_RG`, the region, Windows, and the connectivity method, then run the script elevated on the server.

### Option B: at scale (service principal)

1. Create an onboarding identity that can do nothing except register machines in `$ARC_RG`:

   ```bash
   ./Arc/New-ArcOnboardingServicePrincipal.sh $SUB $ARC_RG
   ```

2. Run `Arc/Install-ArcAgent.ps1` on each server (GPO startup script, SCCM, Intune, or remotely):

   ```powershell
   $secret = Read-Host -AsSecureString 'SP secret'
   .\Install-ArcAgent.ps1 -TenantId <tenant> -SubscriptionId <sub> -ResourceGroup rg-arc-servers `
       -Location southeastasia -ServicePrincipalId <appId> -ServicePrincipalSecret $secret `
       -Tags @{ Site = 'HK-DC1'; Environment = 'Production' }
   ```

   Remote loop:

   ```powershell
   $servers = Get-Content .\servers.txt
   Invoke-Command -ComputerName $servers -FilePath .\Install-ArcAgent.ps1 -ArgumentList `
       '<tenant>', '<sub>', 'rg-arc-servers', 'southeastasia', '<appId>', $secret
   ```

3. Rotate or delete the service principal secret after the onboarding wave.

### Verify

```powershell
azcmagent show     # Agent Status: Connected
azcmagent check    # every endpoint reachable
```

```bash
az connectedmachine list -g $ARC_RG --query "[].{name:name, status:status, os:osName}" -o table
```

## Step 4: Deploy the DCRs and the Azure Monitor Agent

One command deploys the Security DCR (and optionally the System/Application DCR), installs AMA on every Windows Arc machine in `$ARC_RG` and associates them:

```bash
./DCR/deploy-dcr.sh $SENTINEL_RG $WS_ID $ARC_RG --with-system-app
```

| Template | Stream | Table | Content |
| --- | --- | --- | --- |
| `DCR/dcr-windows-security-onprem.json` | `Microsoft-SecurityEvent` | `SecurityEvent` | XPath for 4624, 4625, 4648, 4672, 4688, 4697, 4698, 4719, 4720, 4722, 4724, 4725, 4726, 4738, 4728, 4732, 4756, 4740, 1102 |
| `DCR/dcr-windows-system-application.json` | `Microsoft-Event` | `Event` | System and Application, Critical/Error/Warning |
| `DCR/dcr-association-arc.json` | n/a | n/a | AMA extension + one association per DCR for one Arc machine |

Change the Event IDs with the `xPathQueries` parameter. Test every XPath on a server first:

```powershell
Get-WinEvent -LogName Security -FilterXPath "*[System[(EventID=4624 or EventID=4625)]]" -MaxEvents 5
```

Portal alternative: Sentinel **Content hub > Windows Security Events > Data connectors > Windows Security Events via AMA > Create data collection rule**, Resources = the Arc servers, Collect = Custom with the XPath list above.

## Step 5: Cover new servers with Azure Policy

So that every server onboarded later gets AMA and the DCR without another deployment:

```bash
DCR_ID=$(az monitor data-collection rule show -g $SENTINEL_RG -n dcr-win-security-onprem --query id -o tsv)
./Policy/assign-ama-dcr-policy.sh /subscriptions/$SUB/resourceGroups/$ARC_RG $LOCATION $DCR_ID
```

The script assigns the built-in *Configure Windows Arc-enabled machines to run Azure Monitor Agent* and *Configure Windows Machines to be associated with a Data Collection Rule* policies with managed identities, then starts remediation for existing machines.

## Step 6: Deploy the Sentinel content

```bash
az deployment group create -g $SENTINEL_RG \
  --template-file Package/mainTemplate.json \
  --parameters workspace=$WS_NAME enableRules=false
```

This deploys the `OnPremWindowsEvents` parser, the 12 analytic rules (disabled for tuning) and the 9 hunting queries. The parser can take 10 to 15 minutes to become available. Optional: create the `OnPremWindowsServers` watchlist from [`Watchlists/`](../Watchlists).

## Step 7: Validate

Run in **Sentinel > Logs**, in order. Each query proves one hop.

```kusto
// 1. Agent alive (Arc + AMA)
Heartbeat
| where ResourceProvider =~ "Microsoft.HybridCompute" or ComputerEnvironment == "Non-Azure"
| summarize LastHeartbeat = max(TimeGenerated) by Computer, Category, Version
```

```kusto
// 2. Security events arriving through the parser
OnPremWindowsEvents()
| where TimeGenerated > ago(1h)
| summarize Events = count() by Computer, EventType
```

```kusto
// 3. System / Application (if deployed)
Event
| where TimeGenerated > ago(1h)
| where _ResourceId has "microsoft.hybridcompute/machines"
| summarize Events = count() by Computer, EventLog, EventLevelName
```

Then run the hunting queries **Arc and AMA health by server**, **Data freshness per server and table** and **Expected Event IDs missing per server**.

Generate test events on a lab server:

```powershell
# 4625: failed logons
1..12 | ForEach-Object { net use \\localhost\IPC$ /user:NoSuchUser WrongPassword 2>$null }
# 4720, 4732, 4726: local account created, added to Administrators, deleted
net user ksl-test P@ssw0rd!2026x /add
net localgroup Administrators ksl-test /add
net localgroup Administrators ksl-test /delete
net user ksl-test /delete
```

Acceptance checklist:

- [ ] Every server shows **Connected** in Azure Arc
- [ ] AMA extension **Provisioning succeeded** on every server
- [ ] Security DCR associated with every server (DCR > Resources)
- [ ] `Heartbeat` from every server in the last 15 minutes
- [ ] `OnPremWindowsEvents()` returns 4624 and 4625 from every server
- [ ] **Expected Event IDs missing per server** is empty, or the gaps are understood
- [ ] Test events visible in Sentinel

## Step 8: Enable and tune the rules

Run each rule's query over 7 days in **Logs** before enabling it, adjust the `let` thresholds at the top, then enable it in **Analytics**. See [DETECTIONS.md](DETECTIONS.md) for the logic and tuning notes of every rule.

## Rollback

| Undo | Command |
| --- | --- |
| Stop collection from a server | `az monitor data-collection rule association delete --name dcra-dcr-win-security-onprem --resource <arc-machine-id>` |
| Remove AMA | `az connectedmachine extension delete -g $ARC_RG --machine-name <server> -n AzureMonitorWindowsAgent` |
| Disconnect from Arc | `azcmagent disconnect` on the server (add `--force-local-only` if the Azure resource is already gone) |
| Remove the policies | `az policy assignment delete -n ksl-ama-arc-windows --scope <scope>` and `-n ksl-dcra-arc-windows` |
| Remove content | Delete the rules in **Analytics** and the `OnPremWindowsEvents` function in **Logs > Functions** |
