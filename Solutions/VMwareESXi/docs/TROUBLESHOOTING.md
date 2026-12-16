# Troubleshooting

Work through the pipeline one hop at a time: ESXi to the forwarder, the forwarder to AMA, AMA to the workspace, the workspace to the parser, and the parser to the rules.

| Symptom | Likely cause | Check or fix |
| --- | --- | --- |
| Nothing from ESXi reaches the forwarder | ESXi syslog firewall ruleset disabled | On the host: `esxcli network firewall ruleset list -r syslog`; enable it and run `esxcli network firewall refresh` |
| Nothing reaches the forwarder, ruleset enabled | Network firewall blocks 514, or wrong IP or protocol in logHost | `sudo tcpdump -i any port 514` on the forwarder; `esxcli system syslog config get` on the host |
| Packets arrive but rsyslog ignores them | Listener on UDP only while ESXi sends TCP, or the reverse | Run `sudo ss -tulnp` and look for 514 on both protocols; load both `imudp` and `imtcp` |
| rsyslog fails to start after install | Listener modules loaded twice (Microsoft installer and `05-esxi-listener.conf`) | Remove one of them; check with `sudo rsyslogd -N1` |
| Forwarder receives logs, `Syslog` table empty | DCR not associated, facility not selected, or AMA down | `systemctl status azuremonitoragent`; check the DCR's Resources and Collect settings; run the Heartbeat query in DEPLOYMENT.md |
| No traffic on port 28330 | AMA forwarding file missing from `/etc/rsyslog.d/` | Re-associate the DCR, then `sudo systemctl restart rsyslog` |
| On-prem forwarder missing from the DCR resource list | Azure Arc agent not installed | Onboard with Azure Arc, then redeploy `dcr-association.json` with `machineType=ArcServer` |
| `Syslog` has data, `ESXiEvents()` returns nothing | Host not detected as ESXi | Add the host to the ESXiHosts watchlist with the exact `Computer` value |
| `ESXiEvents` not found | Parser not deployed, or not yet available | Deploy `Package/parser.json`; wait 10 to 15 minutes |
| Most events show `EventType == "Other"` | Message wording differs on your build | Compare `RawMessage` with the patterns in the parser and extend the `case()` block |
| `VMwareESXi` returns nothing but `ESXiEvents()` does | Host only detectable through the watchlists or ManualHosts | Add it to the ESXiHosts watchlist |
| `ActorUsername` or `SrcIpAddr` empty on logins | Different login message format | Check `RawMessage` and add a pattern to the `_u1` to `_u4` or `SrcIpAddr` extracts |
| Duplicate events | Same facility in a Syslog DCR and a CEF DCR, or two DCRs on one forwarder | Give each DCR its own facilities |
| ESXi logs still appear in `/var/log/syslog` | `15-esxi-custom-partition.conf` not installed, or a file before it writes remote logs | `ls /etc/rsyslog.d/`; only AMA's file should sort before `15-` |
| Nothing written to `/data/syslog/exsivmware` | AppArmor (Ubuntu) or SELinux (RHEL) blocks rsyslog, or wrong owner | Ubuntu: `sudo dmesg \| grep -i apparmor`, check `/etc/apparmor.d/local/usr.sbin.rsyslogd`; RHEL: `ls -Zd /data/syslog`, `sudo ausearch -m avc -ts recent`; owner must be the rsyslog user (`syslog` on Ubuntu) |
| Files on `/data` but nothing in Sentinel | AMA's rsyslog file sorts after `15-esxi-custom-partition.conf`, so the `stop` runs first | Rename the ESXi file so it sorts after the AMA file, restart rsyslog, check port 28330 traffic |
| `/data` full | Retention too long for the disk, or cleanup job not running | `df -h /data`; check `/etc/cron.d/esxi-log-cleanup`; run `/opt/esxi-forwarder/cleanup-old-logs.sh 14` |
| Forwarder root disk full, AMA stopped | ESXi logs landing in `/var/log` | Install `15-esxi-custom-partition.conf` (or the drop-only alternative) |
| No events after an ESXi upgrade or rebuild | logHost reset or ruleset disabled | Run `ESXi/Get-EsxiSyslogStatus.ps1`; enforce with Host Profiles |
| *Host stopped sending logs* fires for hosts in maintenance | Expected | Suppress the rule for the maintenance window, or exclude decommissioned hosts in the query |
| Logon or audit events missing: every `EventType` is `Other` and a text search for logons returns nothing | ESXi is not writing or forwarding authentication messages | Run [ESXI-HOST-CHECKLIST.md](ESXI-HOST-CHECKLIST.md) on one host |

## Useful commands on the forwarder

```bash
sudo systemctl status azuremonitoragent rsyslog
sudo ss -tulnp | grep 514
sudo tcpdump -i any port 514 -A -c 20        # ESXi -> forwarder
sudo tcpdump -i any port 28330 -A -c 20      # rsyslog -> AMA handoff
logger -p local4.info -n 127.0.0.1 -P 514 --tcp "forwarder self-test"
sudo rsyslogd -N1                             # validate rsyslog config
ls /etc/rsyslog.d/                            # AMA file must sort before 15-esxi-custom-partition.conf
ls -R /data/syslog/exsivmware | head          # one folder per ESXi host
df -h /data /var
```

For deeper AMA issues, see Microsoft's [CEF and Syslog via AMA troubleshooting guide](https://learn.microsoft.com/en-us/azure/sentinel/cef-syslog-ama-troubleshooting).

## Testing a rule end to end

1. Pick a lab host and run the action the rule looks for: enable SSH, log in as root, fail a login 10 times, or run `vim-cmd vmsvc/getallvms` in the ESXi Shell.
2. Confirm the raw event: `Syslog | where Computer =~ "<host>" | where TimeGenerated > ago(15m)`.
3. Confirm the parsed event: `ESXiEvents() | where DvcHostname =~ "<host>" | where TimeGenerated > ago(15m)`.
4. Run the rule's query in **Logs** with the time range set to the last hour.
5. If step 2 works but step 3 does not classify the event, the message format differs: adjust the parser and redeploy with `tools/build_package.py`.
