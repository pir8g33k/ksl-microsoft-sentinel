# ESXi

PowerShell and shell scripts that configure syslog on the ESXi hosts. Each one sets `Syslog.global.logHost` and enables the outbound `syslog` firewall ruleset, or checks that the setting is in place.

| File | Use |
|---|---|
| `configure-esxi-syslog.sh` | Run on one host over SSH with the ESXi shell. Takes a log host in the form `tcp://<forwarder-ip>:514` |
| `Set-EsxiSyslog.ps1` | Runs from a PowerShell session with PowerCLI against vCenter. Supports `-WhatIf` and `-Cluster` |
| `Get-EsxiSyslogStatus.ps1` | Reports the current `logHost` and firewall state on each host, for checking and drift detection |

## Choose the method

- **One or two hosts, no PowerCLI:** use `configure-esxi-syslog.sh` or the Host Client. See `docs/DEPLOYMENT.md` Step 4.
- **Many hosts:** use `Set-EsxiSyslog.ps1` with `-WhatIf` first, then run it for real.
- **Checking:** `Get-EsxiSyslogStatus.ps1` shows which hosts drifted after an upgrade or rebuild.

## Examples

```bash
sh configure-esxi-syslog.sh tcp://<forwarder-ip>:514
```

```powershell
./Set-EsxiSyslog.ps1 -VCenter vcenter-01.example.com -LogHost "tcp://<forwarder-ip>:514" -WhatIf
./Set-EsxiSyslog.ps1 -VCenter vcenter-01.example.com -LogHost "tcp://<forwarder-ip>:514" -Cluster <cluster-name>
./Get-EsxiSyslogStatus.ps1 -VCenter vcenter-01.example.com -ExpectedLogHost "tcp://<forwarder-ip>:514"
```

Replace `<forwarder-ip>` with the collector IP. Use the same protocol the forwarder listens on.

## After an upgrade or rebuild

Host upgrades and rebuilds can reset the syslog setting. Run `Get-EsxiSyslogStatus.ps1`, and enforce the setting with Host Profiles if you use them.
