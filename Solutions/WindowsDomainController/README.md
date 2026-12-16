# Active Directory Domain Controllers for Microsoft Sentinel (Azure Arc + AMA)

Detects attacks against **Active Directory** from on-premises **domain controllers** in Microsoft Sentinel: Kerberoasting, AS-REP roasting, DCSync, password spraying, and changes to AdminSDHolder, Group Policy, delegation and trusts. It adds what DCs need on top of the [On-Prem Windows Server](../WindowsServerOnPrem) foundation: the DC audit GPO, the AD SACLs that make DCSync and directory changes visible, a DC-only DCR that keeps Kerberos volume affordable, a parser for the Kerberos and directory fields, 10 analytic rules and 8 hunting queries.

Full walkthrough on the blog: [How to Monitor Active Directory Domain Controllers with Microsoft Sentinel (Azure Arc + AMA): The Complete Guide](https://www.jameseduard.com/how-to-monitor-active-directory-domain-controllers-with-microsoft-sentinel-azure-arc-ama/)

![Architecture](docs/images/architecture.png)

## Quick start

1. Onboard every DC with [WindowsServerOnPrem](../WindowsServerOnPrem) and tag its Arc resource `Role=DomainController`.
2. Create and link the audit GPO from [AuditPolicy/GPO-SETTINGS.md](AuditPolicy/GPO-SETTINGS.md).
3. Add the SACLs once per domain:

   ```powershell
   .\SACL\Get-DCAuditSacl.ps1 -ExportPath C:\Temp\sacl-backup.csv
   .\SACL\Set-DCAuditSacl.ps1 -IncludeUserComputerWrites
   ```

4. Deploy the DCR and content:

   ```bash
   ./DCR/deploy-dc-dcr.sh rg-sentinel <workspace-resource-id>
   ./Policy/assign-dc-dcr-policy.sh rg-arc-dc southeastasia <dcr-id>
   az deployment group create -g rg-sentinel --template-file Package/mainTemplate.json \
     --parameters workspace=<workspace-name> enableRules=false
   ```

5. Validate with [docs/DEPLOYMENT.md, Step 8](docs/DEPLOYMENT.md#step-8-validate), set the allow lists ([Step 9](docs/DEPLOYMENT.md#step-9-tune-and-enable-the-rules)) and enable the rules.

## Contents

| Folder | What is in it |
| --- | --- |
| [AuditPolicy](AuditPolicy) | `GPO-SETTINGS.md` (GPO walkthrough and every setting), `Set-DCAuditPolicy.ps1` (lab baseline by GUID), `Get-DCAuditStatus.ps1` (compliance and last event per ID) |
| [SACL](SACL) | `Set-DCAuditSacl.ps1` (DCSync, AdminSDHolder, Group Policy, optional user/computer writes; adds only missing entries), `Get-DCAuditSacl.ps1` (report, backup, broad-read warning) |
| [DCR](DCR) | `dcr-windows-dc-onprem.json` (Kerberos, NTLM and directory XPath with RC4 and failure filters, `Microsoft-SecurityEvent` stream), `deploy-dc-dcr.sh` (deploy and associate every DC by tag) |
| [Policy](Policy) | `assign-dc-dcr-policy.sh`: DCR association policy on the DC resource group for new DCs |
| [Data Connectors](Data%20Connectors) | Connector definition with steps, sample queries and connectivity check |
| [Parsers](Parsers) | `ADSecurityEvents`: Kerberos, NTLM and directory fields extracted from EventData, plus `EventType` |
| [Analytic Rules](Analytic%20Rules) | 10 rules: Kerberoasting, AS-REP roasting, DCSync, password spray, AdminSDHolder, Group Policy, delegation/SPN/UAC, trust and Kerberos policy, machine account creation, privileged group changes |
| [Hunting Queries](Hunting%20Queries) | 8 queries: event coverage, RC4 services, no-pre-auth accounts, Kerberos failure codes, NTLM failures, replication rights, directory change timeline, volume |
| [Package](Package) | ARM templates built from the YAML |
| [docs](docs) | [Deployment guide](docs/DEPLOYMENT.md), [detections and codes](docs/DETECTIONS.md), [troubleshooting](docs/TROUBLESHOOTING.md) |

## Event IDs collected by the DC DCR

| Event ID | Meaning | Filter |
| --- | --- | --- |
| 4768 | Kerberos TGT requested | Failures and pre-auth type 0 only |
| 4769 | Kerberos service ticket requested | RC4 (`0x17`) only |
| 4771 | Kerberos pre-authentication failed | All |
| 4776 | NTLM credential validation | Failures only |
| 4662 | Operation on a directory object | All (volume set by the SACL) |
| 5136 / 5137 / 5141 | Directory object modified / created / deleted | All |
| 4741 / 4742 / 4743 | Computer account created / changed / deleted | All |
| 4735 / 4737 | Security group changed | All |
| 4706 / 4713 / 4716 | Trust created, Kerberos policy changed, trust modified | All |

Logons, process creation, account and group membership changes, log clearing and audit policy changes come from the foundation DCR.

## Notes

- **SACLs are not optional.** Directory Service Access and Directory Service Changes log nothing useful without them.
- **Never audit read access** on the domain root or OUs: 4662 would become the largest table in the workspace.
- **Defender for Identity** uses the same audit settings and SACLs. If it is deployed, see [DETECTIONS.md](docs/DETECTIONS.md#with-defender-for-identity) for which rules overlap.
- Events must use the `Microsoft-SecurityEvent` stream; through a plain Windows Event Logs DCR they land in `Event`.

## Rebuild the package

```bash
pip install pyyaml
python3 tools/build_package.py Solutions/WindowsDomainController
```
