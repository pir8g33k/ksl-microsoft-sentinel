# Deployment guide: on-prem Linux server to Microsoft Sentinel (Azure Arc + AMA)

Step-by-step deployment of everything in this solution, from a Linux server that has never seen Azure to working detections in Microsoft Sentinel. The full write-up with background and portal steps is on the blog: [How to Ingest On-Prem Linux Server Logs into Microsoft Sentinel using Azure Arc and AMA: The Complete Guide](https://www.jameseduard.com/how-to-ingest-on-prem-linux-server-logs-into-microsoft-sentinel-azure-arc-ama/).

![Architecture](images/architecture.png)

## Contents

- [Step 0: Prerequisites](#step-0-prerequisites)
- [Step 1: Pre-flight check on the servers](#step-1-pre-flight-check-on-the-servers)
- [Step 2: Onboard the servers to Azure Arc](#step-2-onboard-the-servers-to-azure-arc)
- [Step 3: Deploy the DCR and the Azure Monitor Agent](#step-3-deploy-the-dcr-and-the-azure-monitor-agent)
- [Step 4: Cover new servers with Azure Policy](#step-4-cover-new-servers-with-azure-policy)
- [Step 5: Deploy the Sentinel content](#step-5-deploy-the-sentinel-content)
- [Step 6: Validate](#step-6-validate)
- [Step 7: Enable and tune the rules](#step-7-enable-and-tune-the-rules)
- [Rollback](#rollback)

## Step 0: Prerequisites

| Requirement | Detail |
| --- | --- |
| Servers | A distribution and version on the [Azure Arc](https://learn.microsoft.com/azure/azure-arc/servers/prerequisites) and AMA supported lists (Ubuntu, RHEL, Rocky, AlmaLinux, Oracle Linux, Debian, SLES), x86_64 or arm64, systemd, root access |
| Syslog daemon | `rsyslog` (preferred) or `syslog-ng` running. AMA collects Syslog through it |
| Network | Outbound HTTPS (TCP 443) to the Azure Arc and Azure Monitor endpoints, direct, through a proxy, or through Arc Private Link |
| Azure | Subscription with `Microsoft.HybridCompute`, `Microsoft.GuestConfiguration`, `Microsoft.HybridConnectivity` and `Microsoft.AzureArcData` registered (the service principal script does it) |
| Roles | *Azure Connected Machine Onboarding* (onboarding identity), *Azure Connected Machine Resource Administrator* (AMA extension), *Monitoring Contributor* and *Log Analytics Contributor* (DCR), *Microsoft Sentinel Contributor* (content), *Resource Policy Contributor* (Step 4) |
| Workspace | Log Analytics workspace with Microsoft Sentinel enabled; note its resource ID |
| Tools | Azure CLI 2.50+ (`az login`) on a workstation; `wget`, `openssl`, `gnupg` and `curl` on the servers |

Set these once in your shell; the commands below use them:

```bash
SUB=<subscription-id>
SENTINEL_RG=rg-sentinel
WS_NAME=law-sentinel
WS_ID=$(az monitor log-analytics workspace show -g $SENTINEL_RG -n $WS_NAME --query id -o tsv)
ARC_RG=rg-arc-linux
LOCATION=southeastasia        # same region as the workspace
az group create -n $ARC_RG -l $LOCATION
```

Keep log forwarders (the CEF or Syslog collectors from the [FortiGate](../../FortinetFortiGate) and [VMware ESXi](../../VMwareESXi) solutions) in a different resource group, or exclude them in Step 3. They receive other devices' logs and need their own DCRs.

## Step 1: Pre-flight check on the servers

Copy `Arc/Invoke-ArcPreflight.sh` to each server and run it as root:

```bash
sudo ./Invoke-ArcPreflight.sh southeastasia
# behind a proxy
sudo ./Invoke-ArcPreflight.sh southeastasia http://proxy.contoso.local:8080
```

It checks the OS and architecture, systemd and the required tools, that rsyslog or syslog-ng is running, free space on `/var`, NTP sync, an existing Arc agent, the retired OMS agent, that the machine is not an Azure VM, and outbound HTTPS to every Arc and Azure Monitor endpoint. Fix every **FAIL** before continuing.

## Step 2: Onboard the servers to Azure Arc

### Option A: a few servers (portal script)

**Azure Arc > Machines > Add/Create > Add a machine > Add a single server > Generate script**, choose `$ARC_RG`, the region, Linux, and the connectivity method, then run the script as root on the server (`sudo bash ./OnboardingScript.sh`) and complete the device login.

### Option B: at scale (service principal)

1. Create an onboarding identity that can do nothing except register machines in `$ARC_RG`:

   ```bash
   ./Arc/New-ArcOnboardingServicePrincipal.sh $SUB $ARC_RG
   ```

2. Run `Arc/Install-ArcAgent.sh` on each server. Pass the secret through the environment, never as an argument:

   ```bash
   export ARC_SP_SECRET='<secret>'
   sudo -E ./Install-ArcAgent.sh --tenant <tenant> --subscription $SUB --resource-group $ARC_RG \
       --location $LOCATION --sp-id <appId> --tags "Site=HK-DC1,Environment=Production"
   ```

   SSH loop:

   ```bash
   read -rsp 'SP secret: ' ARC_SP_SECRET; echo
   for h in $(cat servers.txt); do
     scp Arc/Install-ArcAgent.sh "$h":/tmp/
     ssh -t "$h" "sudo ARC_SP_SECRET='$ARC_SP_SECRET' bash /tmp/Install-ArcAgent.sh --tenant <tenant> \
       --subscription $SUB --resource-group $ARC_RG --location $LOCATION --sp-id <appId>; rm -f /tmp/Install-ArcAgent.sh"
   done
   ```

   With Ansible, copy the script with the `copy` module and run it with `shell`, passing `ARC_SP_SECRET` from Ansible Vault through `environment:`.

3. Rotate or delete the service principal secret after the onboarding wave.

### Verify

```bash
sudo azcmagent show     # Agent Status: Connected
sudo azcmagent check --location $LOCATION
az connectedmachine list -g $ARC_RG --query "[].{name:name, status:status, os:osName}" -o table
```

## Step 3: Deploy the DCR and the Azure Monitor Agent

One command deploys the Syslog DCR, installs AMA on every Linux Arc machine in `$ARC_RG` and associates them:

```bash
./DCR/deploy-dcr.sh $SENTINEL_RG $WS_ID $ARC_RG
# skip a log forwarder that lives in the same resource group
./DCR/deploy-dcr.sh $SENTINEL_RG $WS_ID $ARC_RG --exclude lnx-fwd01
```

`DCR/dcr-syslog-linux-onprem.json` collects three facility groups to the `Syslog` table:

| Group | Facilities | Default minimum level | Needed by |
| --- | --- | --- | --- |
| Security | `auth`, `authpriv` | Info | Every SSH, sudo, su, account and group rule |
| Activity | `cron`, `user` | Info | Crontab rule, `logger` test events |
| System | `daemon`, `kern`, `syslog` | Info | Logging service stopped rule (systemd logs service stops at Info) |

Raise `systemMinimumLevel` to `Warning` to save cost if you do not deploy the logging-stopped rule, and `activityMinimumLevel` to `Notice` if you do not need the crontab rule. Never raise the security group above Info: successful SSH logons and sudo commands are Info.

`DCR/dcr-association-arc.json` installs the `AzureMonitorLinuxAgent` extension and creates the association for one machine; `deploy-dcr.sh` runs it for every Linux machine in the resource group.

Portal alternative: Sentinel **Content hub > Syslog > Data connectors > Syslog via AMA > Create data collection rule**, Resources = the Arc servers, Collect = the levels above.

## Step 4: Cover new servers with Azure Policy

So that every server onboarded later gets AMA and the DCR without another deployment:

```bash
DCR_ID=$(az monitor data-collection rule show -g $SENTINEL_RG -n dcr-syslog-linux-onprem --query id -o tsv)
./Policy/assign-ama-dcr-policy.sh /subscriptions/$SUB/resourceGroups/$ARC_RG $LOCATION $DCR_ID
```

The script assigns the built-in *Configure Linux Arc-enabled machines to run Azure Monitor Agent* and *Configure Linux Machines to be associated with a Data Collection Rule* policies with managed identities, then starts remediation for existing machines. Scope it to the resource group of the servers, not the subscription, so log forwarders do not receive this DCR.

## Step 5: Deploy the Sentinel content

```bash
az deployment group create -g $SENTINEL_RG \
  --template-file Package/mainTemplate.json \
  --parameters workspace=$WS_NAME enableRules=false
```

This deploys the `OnPremLinuxSyslog` parser, the 13 analytic rules (disabled for tuning) and the 9 hunting queries. The parser can take 10 to 15 minutes to become available. Optional: create the `OnPremLinuxServers` watchlist from [`Watchlists/`](../Watchlists).

## Step 6: Validate

On a server, as root:

```bash
sudo ./Server/Test-AmaCollection.sh
```

It checks the Arc agent, AMA, the downloaded DCR, rsyslog's forwarding config, the AMA listener (TCP 28330) and disk space, then sends a tagged test event and prints the query to find it.

Then in **Sentinel > Logs**, in order. Each query proves one hop.

```kusto
// 1. Agent alive (Arc + AMA)
Heartbeat
| where ResourceProvider =~ "Microsoft.HybridCompute" or ComputerEnvironment == "Non-Azure"
| where OSType == "Linux"
| summarize LastHeartbeat = max(TimeGenerated) by Computer, Category, Version
```

```kusto
// 2. Syslog arriving from Arc machines
Syslog
| where TimeGenerated > ago(1h)
| where _ResourceId has "microsoft.hybridcompute/machines"
| summarize Events = count() by Computer, Facility, SeverityLevel
```

```kusto
// 3. Parser classifies the events
OnPremLinuxSyslog()
| where TimeGenerated > ago(1h)
| summarize Events = count() by Computer, EventType
```

Generate security events on a lab server:

```bash
# SshLogonFailure / SshInvalidUser: from another machine, fail a few logons
for i in $(seq 1 12); do ssh -o PreferredAuthentications=password -o NumberOfPasswordPrompts=1 nosuchuser@lnx-lab01 true; done
# SudoCommand
sudo id
# UserCreated, GroupMemberAdded, UserDeleted
sudo useradd -m -s /bin/bash ksl-test
sudo usermod -aG sudo ksl-test      # wheel on RHEL family
sudo userdel -r ksl-test
# CrontabChanged
(crontab -l 2>/dev/null; echo "# ksl test") | crontab -
```

Then run the hunting queries **Arc and AMA health by server** and **Syslog freshness and facility coverage per server**.

Acceptance checklist:

- [ ] Every server shows **Connected** in Azure Arc
- [ ] `AzureMonitorLinuxAgent` extension **Succeeded** on every server
- [ ] Syslog DCR associated with every server (DCR > Resources)
- [ ] `Server/Test-AmaCollection.sh` passes on a sample server
- [ ] `Heartbeat` from every server in the last 15 minutes
- [ ] `auth` or `authpriv` events from every server (facility coverage query shows `MissingAuth == false`)
- [ ] `OnPremLinuxSyslog()` returns `SshLogonSuccess` and `SudoCommand` events
- [ ] Test events visible in Sentinel

## Step 7: Enable and tune the rules

Run each rule's query over 7 days in **Logs** before enabling it, adjust the `let` values at the top (thresholds, allow lists), then enable it in **Analytics**. See [DETECTIONS.md](DETECTIONS.md) for the logic and tuning notes of every rule.

## Rollback

| Undo | Command |
| --- | --- |
| Stop collection from a server | `az monitor data-collection rule association delete --name dcra-dcr-syslog-linux-onprem --resource <arc-machine-id>` |
| Remove AMA | `az connectedmachine extension delete -g $ARC_RG --machine-name <server> -n AzureMonitorLinuxAgent` |
| Disconnect from Arc | `sudo azcmagent disconnect` on the server (add `--force-local-only` if the Azure resource is already gone) |
| Remove the policies | `az policy assignment delete -n ksl-ama-arc-linux --scope <scope>` and `-n ksl-dcra-arc-linux` |
| Remove content | Delete the rules in **Analytics** and the `OnPremLinuxSyslog` function in **Logs > Functions** |
