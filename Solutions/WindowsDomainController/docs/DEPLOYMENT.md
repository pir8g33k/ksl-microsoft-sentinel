# Deployment guide: Active Directory domain controllers to Microsoft Sentinel (Azure Arc + AMA)

Everything in this solution, from a DC that is already sending basic logs to working Active Directory detections. The full write-up is on the blog: [How to Monitor Active Directory Domain Controllers with Microsoft Sentinel (Azure Arc + AMA): The Complete Guide](https://www.jameseduard.com/how-to-monitor-active-directory-domain-controllers-with-microsoft-sentinel-azure-arc-ama/).

![Architecture](images/architecture.png)

## Contents

- [Step 0: Prerequisites](#step-0-prerequisites)
- [Step 1: Foundation and tagging](#step-1-foundation-and-tagging)
- [Step 2: Audit GPO](#step-2-audit-gpo)
- [Step 3: SACLs](#step-3-sacls)
- [Step 4: Check every DC writes the events](#step-4-check-every-dc-writes-the-events)
- [Step 5: Deploy the DC DCR](#step-5-deploy-the-dc-dcr)
- [Step 6: Cover new DCs with Azure Policy](#step-6-cover-new-dcs-with-azure-policy)
- [Step 7: Deploy the Sentinel content](#step-7-deploy-the-sentinel-content)
- [Step 8: Validate](#step-8-validate)
- [Step 9: Tune and enable the rules](#step-9-tune-and-enable-the-rules)
- [Rollback](#rollback)

## Step 0: Prerequisites

| Requirement | Detail |
| --- | --- |
| Foundation | Every DC onboarded with [WindowsServerOnPrem](../../WindowsServerOnPrem): Azure Arc, AMA, foundation Security DCR, `Heartbeat` arriving |
| AD rights | Domain Admins, or delegated rights to create and link GPOs on the Domain Controllers OU and edit SACLs on the domain root, AdminSDHolder and `CN=Policies,CN=System` |
| Tools | RSAT (Group Policy Management, ActiveDirectory module) on a management server; Azure CLI 2.50+ |
| Azure roles | Monitoring Contributor (DCR), Resource Policy Contributor (Step 6), Microsoft Sentinel Contributor (content) |
| Change | Approved change for the GPO, the SACLs and the new DCR; plan the first rollout in a maintenance window |

```bash
SUB=<subscription-id>
SENTINEL_RG=rg-sentinel
WS_NAME=law-sentinel
WS_ID=$(az monitor log-analytics workspace show -g $SENTINEL_RG -n $WS_NAME --query id -o tsv)
DC_RG=rg-arc-dc          # resource group that holds the DC Arc resources
LOCATION=southeastasia
```

## Step 1: Foundation and tagging

Tag every DC's Arc resource so the DC DCR can find it:

```bash
for DC in DC01 DC02; do
  az connectedmachine update -g $DC_RG -n $DC --tags Role=DomainController
done
az resource list --resource-type Microsoft.HybridCompute/machines --tag Role=DomainController --query "[].name" -o tsv
```

New DCs: onboard them with the tag already set (`Install-ArcAgent.ps1 -ResourceGroup rg-arc-dc -Tags @{ Role = 'DomainController' }`).

## Step 2: Audit GPO

Follow [`AuditPolicy/GPO-SETTINGS.md`](../AuditPolicy/GPO-SETTINGS.md):

1. Create `SEC - Domain Controllers - Sentinel Auditing` in Group Policy Management.
2. Set the advanced audit subcategories (Kerberos, Credential Validation, Directory Service Access and Changes, Computer Account Management, Authentication Policy Change and the foundation ones).
3. Enable *Force audit policy subcategory settings*, set the Security log to 2-4 GB, enable command line in 4688.
4. Link it to the **Domain Controllers** OU with link order 1.
5. `gpupdate /force` on one DC and check `gpresult /h C:\Temp\gp.html`.

Lab DC without a GPO: `.\AuditPolicy\Set-DCAuditPolicy.ps1 -WhatIf`, then without `-WhatIf`.

## Step 3: SACLs

Once per domain, as a Domain Admin. Back up first:

```powershell
.\SACL\Get-DCAuditSacl.ps1 -ExportPath C:\Temp\sacl-backup.csv
.\SACL\Set-DCAuditSacl.ps1 -IncludeUserComputerWrites -WhatIf
.\SACL\Set-DCAuditSacl.ps1 -IncludeUserComputerWrites
.\SACL\Get-DCAuditSacl.ps1
```

| Entry | Object | Produces | Used by |
| --- | --- | --- | --- |
| Replication extended rights (3) | Domain root | 4662 | DCSync rule, replication hunting |
| Write property, DACL, owner | `CN=AdminSDHolder,CN=System` | 5136 | AdminSDHolder rule |
| Write property, DACL, create/delete child | `CN=Policies,CN=System` and below | 5136, 5137, 5141 | Group Policy rule |
| Write property on descendant user and computer objects (`-IncludeUserComputerWrites`) | Domain root | 5136 | Delegation, SPN or UAC rule |

SACLs replicate with AD, so one run covers every DC in the domain. Repeat for each domain in the forest.

## Step 4: Check every DC writes the events

```powershell
$dcs = (Get-ADDomainController -Filter *).HostName
Invoke-Command -ComputerName $dcs -FilePath .\AuditPolicy\Get-DCAuditStatus.ps1
```

Every subcategory must be **OK**. 4768, 4769, 4771 and 4776 should appear within minutes; 4662 within a few hours on a multi-DC domain.

## Step 5: Deploy the DC DCR

```bash
./DCR/deploy-dc-dcr.sh $SENTINEL_RG $WS_ID
```

The script deploys [`DCR/dcr-windows-dc-onprem.json`](../DCR/dcr-windows-dc-onprem.json) and associates it with every Arc machine tagged `Role=DomainController`. It warns about DCs without a healthy AMA extension.

| XPath | Keeps |
| --- | --- |
| 4769 with `TicketEncryptionType = 0x17` | RC4 service tickets only (Kerberoasting signal) |
| 4768 with `Status != 0x0` or `PreAuthType = 0` | TGT failures and AS-REP roastable requests |
| 4776 with `Status != 0x0` | NTLM validation failures |
| 4771, 4662, 5136, 5137, 5141, 4741-4743, 4735, 4737, 4706, 4713, 4716 | All |

Portal alternative: **Sentinel > Data connectors > Windows Security Events via AMA > Create data collection rule**, select only the DCs, **Custom**, paste the XPath list. Do **not** use Azure Monitor's *Windows Event Logs* data source: Security queries would land in `Event`.

## Step 6: Cover new DCs with Azure Policy

```bash
DCR_ID=$(az monitor data-collection rule show -g $SENTINEL_RG -n dcr-win-dc-onprem --query id -o tsv)
./Policy/assign-dc-dcr-policy.sh $DC_RG $LOCATION $DCR_ID
```

Also assign the foundation policies ([WindowsServerOnPrem/Policy](../../WindowsServerOnPrem/Policy)) at `$DC_RG` or the subscription, so a new DC gets AMA, the foundation DCR and the DC DCR.

## Step 7: Deploy the Sentinel content

```bash
az deployment group create -g $SENTINEL_RG \
  --template-file Package/mainTemplate.json \
  --parameters workspace=$WS_NAME enableRules=false
```

Deploys the `ADSecurityEvents` parser, 10 analytic rules (disabled) and 8 hunting queries. The parser takes 10-15 minutes to become available.

## Step 8: Validate

```kusto
// Every DC sends every DC event type
ADSecurityEvents
| where TimeGenerated > ago(24h)
| summarize Events = count() by Computer, EventID, EventType
| order by Computer asc, EventID asc
```

```kusto
// Fields are extracted
ADSecurityEvents
| where TimeGenerated > ago(1h)
| where EventType in ("KerberosServiceTicket", "KerberosPreAuthFailed", "DirectoryObjectOperation")
| project TimeGenerated, Computer, EventType, TargetUserName, KerberosService, TicketEncryptionType, ResultCode, ClientAddress, ReplicationProperties
| take 20
```

Run the hunting queries **Event coverage per domain controller**, **Replication rights used, by account** and **Ingestion volume by DC and Event ID**.

Test events in a lab:

```powershell
# 4771 (bad password, Kerberos)
1..5 | ForEach-Object { net use \\dc01\IPC$ /user:CONTOSO\ksl-test WrongPassword 2>$null }
# 4769 (service ticket)
klist get HOST/dc01.contoso.local
# 5136 (Group Policy change): edit any setting in a test GPO
# 4741 (computer account created by a user)
New-ADComputer -Name KSL-TEST-PC -SamAccountName KSL-TEST-PC$ ; Remove-ADComputer KSL-TEST-PC -Confirm:$false
```

Acceptance checklist:

- [ ] Audit GPO linked to the Domain Controllers OU, link order 1
- [ ] `Get-DCAuditStatus.ps1` OK on every DC
- [ ] `Get-DCAuditSacl.ps1` summary OK (optional entry as decided)
- [ ] Every DC tagged and associated with `dcr-win-dc-onprem`
- [ ] 4768/4769/4771/4776 from every DC, 4662 with replication GUIDs (multi-DC)
- [ ] A test GPO change produces 5136
- [ ] Volume reviewed and accepted

## Step 9: Tune and enable the rules

Before enabling, edit the `let` lists in three rules:

| Rule | Edit | Get the values from |
| --- | --- | --- |
| DCSync | `AllowedReplicators`: Entra Connect sync account prefix | Hunting: *Replication rights used, by account* |
| Computer account created by a non-admin user | `ComputerJoinAccounts`: join service accounts | Your provisioning process, or `Get-ADComputer -Properties mS-DS-CreatorSID` |
| Kerberoasting | `SpnThreshold` | Hunting: *Services still issued RC4 tickets* |

Run each rule's query over 7 days in Logs, then enable it in **Analytics**. See [DETECTIONS.md](DETECTIONS.md).

## Rollback

| Undo | How |
| --- | --- |
| Stop DC collection | `az monitor data-collection rule association delete --name dcra-dcr-win-dc-onprem --resource <arc-machine-id>` per DC, or delete the DCR |
| Audit GPO | Unlink `SEC - Domain Controllers - Sentinel Auditing` from the Domain Controllers OU |
| SACLs | Restore the SDDL from `sacl-backup.csv`, or remove the Everyone success entries in **AD Users and Computers > object > Security > Advanced > Auditing** |
| Policy | `az policy assignment delete -n ksl-dcra-dc --scope /subscriptions/$SUB/resourceGroups/$DC_RG` |
| Content | Delete the rules in **Analytics** and the `ADSecurityEvents` function |
