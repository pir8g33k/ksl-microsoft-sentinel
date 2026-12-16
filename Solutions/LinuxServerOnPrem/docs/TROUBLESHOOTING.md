# Troubleshooting

Work hop by hop, in pipeline order. A problem upstream makes everything downstream look broken. On the server, `Server/Test-AmaCollection.sh` checks hops 1 to 5 in one run.

| Hop | What can go wrong | Fastest check |
| --- | --- | --- |
| 1. The program logs to syslog | sshd `SyslogFacility`/`LogLevel` changed, journald not forwarding to rsyslog | `grep -Ei 'SyslogFacility|LogLevel' /etc/ssh/sshd_config`; `grep -i ForwardToSyslog /etc/systemd/journald.conf` |
| 2. Arc agent connected | Outbound 443 blocked, proxy not set, clock skew, expired after 45 days offline | `azcmagent show`, `azcmagent check --location <region>` |
| 3. AMA installed and running | Extension failed, unsupported distribution version, blocked by EDR or SELinux | Arc machine > Extensions; `systemctl status azuremonitoragent` |
| 4. AMA has the DCR | DCR not associated, association to the wrong DCR | `ls /etc/opt/microsoft/azuremonitoragent/config-cache/configchunks/` not empty |
| 5. rsyslog forwards to AMA | AMA forwarding file missing in `/etc/rsyslog.d`, rsyslog config error, port 28330 not listening | `ls /etc/rsyslog.d/ \| grep -i azuremonitor`; `rsyslogd -N1`; `ss -lnt \| grep 28330` |
| 6. Facility and level collected | Facility missing from the DCR or level too high | DCR > Data sources > Linux syslog |
| 7. Parser returns the rows | `_ResourceId` not an Arc machine (Azure VM), parser not deployed yet | `Syslog \| take 5 \| project Computer, _ResourceId` |

## Common problems

| Symptom | Cause and fix |
| --- | --- |
| Arc **Connected**, nothing in Sentinel | No AMA or no DCR association. Run `DCR/deploy-dcr.sh` or check Policy > Remediation |
| `Heartbeat` works, `Syslog` empty | rsyslog not forwarding to AMA. `sudo systemctl restart azuremonitoragent rsyslog`, then run `Server/Test-AmaCollection.sh` |
| No `auth`/`authpriv` events | Facility missing from the DCR, or the distribution writes auth logs only to journald. Set `ForwardToSyslog=yes` in `/etc/systemd/journald.conf` and restart `systemd-journald` |
| `SshLogonSuccess` missing but failures arrive | DCR level for `authpriv` above Info. Accepted logons are Info |
| `OnPremLinuxSyslog()` empty but `Syslog` has rows | Rows come from Azure VMs or a log forwarder. Use `OnPremLinuxSyslog(true)` for Azure VMs |
| Firewall or ESXi logs show up as this server's Syslog | The server is a log forwarder. Move it to another resource group or `--exclude` it in `deploy-dcr.sh`, and use the CEF/Syslog forwarder solutions instead |
| Duplicate events | Two DCRs with overlapping facilities on one server, or the retired OMS agent still installed. `az monitor data-collection rule association list --resource <arc-id>`; remove `/opt/microsoft/omsagent` |
| Logging-stopped rule never fires | `daemon`/`syslog` collected at Warning. systemd logs service stops at Info |
| Disk full, AMA stopped | rsyslog writing everything locally, or AMA's offline cache. Tune logrotate, keep `/var` under 90%, then `systemctl restart azuremonitoragent` |
| Arc **Disconnected** | Server offline or endpoints blocked. `azcmagent check --location <region>`; fix the firewall or proxy |
| Arc **Expired** | Offline for 45+ days. `azcmagent disconnect --force-local-only`, delete the Azure resource, onboard again |
| `azcmagent connect` fails with AuthorizationFailed | Service principal lacks *Azure Connected Machine Onboarding* on the resource group, or the secret expired |
| AMA extension fails on install | Distribution version not supported by AMA, or no access to `packages.microsoft.com`. Check `/var/log/azure/Microsoft.Azure.Monitor.AzureMonitorLinuxAgent/extension.log` |
| Policy compliant but no AMA | Remediation task not run for existing machines. **Policy > Remediation > Create remediation task** |

## Useful files on the server

| Path | What |
| --- | --- |
| `/var/opt/azcmagent/log/azcmagent.log`, `himds.log` | Arc agent |
| `/var/log/azure/Microsoft.Azure.Monitor.AzureMonitorLinuxAgent/` | AMA extension install and enable |
| `/var/opt/microsoft/azuremonitoragent/log/mdsd.err`, `mdsd.info` | AMA runtime |
| `/etc/opt/microsoft/azuremonitoragent/config-cache/configchunks/` | DCR configuration AMA downloaded |
| `/etc/rsyslog.d/10-azuremonitoragent-omfwd.conf` | rsyslog forwarding to AMA (name varies by AMA version) |
