# Troubleshooting

Work hop by hop, in pipeline order. A problem upstream makes everything downstream look broken.

| Hop | What can go wrong | Fastest check |
| --- | --- | --- |
| FortiGate generates the event | Category disabled, policy `logtraffic disable`, syslog filter severity too high | **Log & Report** on the FortiGate shows the event locally |
| FortiGate sends to the forwarder | Wrong server, port or source interface, `format` not `cef`, UDP drops | `show log syslogd setting`; `diagnose sniffer packet any 'port 514' 4 10` |
| Network path | Firewall policy, NSG, host firewall, routing or VPN | `execute ping <forwarder-ip>` from the FortiGate; `tcpdump` on the forwarder shows nothing |
| rsyslog receives and hands off | Not listening on 514, protocol mismatch, AMA file missing | `sudo ss -tulnp \| grep 514`; `ls /etc/rsyslog.d/` |
| AMA applies the DCR | DCR not associated, wrong facility, CEF vs Syslog DCR mix-up | DCR **Resources** tab; `sudo systemctl status azuremonitoragent` |
| AMA uploads to Azure | No outbound 443, proxy or Private Link issue, Arc disconnected | `Heartbeat` table; `sudo azcmagent check --location <region>` |
| Data lands in the table | Events in `Syslog`, duplicates, empty parser fields | Queries in [DEPLOYMENT.md, Step 7](DEPLOYMENT.md#step-7-verify-ingestion) |

## Common problems

| Symptom | Cause and fix |
| --- | --- |
| No packets on 514 | Check NSG and host firewall (only firewall source IPs), routing, and FortiGate `source-ip` / `interface-select-method` when logs leave through a tunnel |
| Packets arrive, nothing in Sentinel | `sudo systemctl status azuremonitoragent`; confirm the DCR is associated; run Microsoft's troubleshooter (below) |
| Logs in `/data/syslog/fortigate` but not in Sentinel | `12-fortigate-custom-partition.conf` sorts before the AMA file, so `stop` runs first. Rename it so it sorts after `10-azuremonitoragent-omfwd.conf` and restart rsyslog |
| FortiGate logs in the ESXi folder | The FortiGate rule sorts after `15-esxi-custom-partition.conf`. Keep it at `12-` (or any name between the AMA file and `15-`) |
| `/data/syslog/fortigate` stays empty, Sentinel works | Permissions: AppArmor (`sudo dmesg \| grep -i apparmor`), SELinux (`sudo ausearch -m avc -ts recent`), or ownership (`syslog:adm` on Ubuntu). Re-run `install-forwarder.sh` |
| rsyslog fails to start | Listener modules loaded twice (Microsoft installer plus `05-fortigate-listener.conf`, or plus `05-esxi-listener.conf`). Keep one. Check with `sudo rsyslogd -N1` |
| Events in `Syslog`, not `CommonSecurityLog` | FortiGate not sending CEF (`set format cef`), or a Syslog via AMA DCR collects `local7` |
| Duplicate events | `local7` collected by both a Syslog and a CEF DCR. Remove it from the Syslog DCR |
| Truncated events | Message longer than rsyslog's default 8 KB. Set `global(maxMessageSize="64k")` before the input modules |
| Several logs merged into one (TCP) | The receiver did not split RFC 6587 frames. rsyslog's `imtcp` handles them; if another receiver is in the path, switch the FortiGate to `set mode udp` |
| Gaps under load | UDP drops. Switch to `set mode reliable` (TCP), scale the VM or add a second forwarder (`syslogd2`) |
| `FortiGateEvents()` returns rows but `ActorUsername` or `CfgPath` is empty | Field placement differs on your FortiOS version. Inspect `AdditionalExtensions` on a raw row and adjust the parser's `extract()` patterns |
| SSL VPN rules never fire | FortiOS 7.6.3 and later removes SSL VPN tunnel mode. Expected if you moved to IPsec or ZTNA |
| Arc machine or AMA cannot be changed or removed | The subscription is disabled (for example after a billing problem). Reactivate it first |
| Collector disk filling | FortiGate logs still reaching `/var/log` (rule missing or misordered), or no cleanup job. Check `/etc/cron.d/fortigate-log-cleanup` |

## Commands

FortiGate:

```
show log syslogd setting
show log syslogd filter
diagnose log test
diagnose sniffer packet any 'port 514' 4 10
execute ping <forwarder-ip>
get router info routing-table all
```

Forwarder:

```bash
sudo rsyslogd -N1
sudo systemctl status rsyslog azuremonitoragent --no-pager
sudo ss -tulnp | grep -E ':514 |:28330 '
sudo tcpdump -i any port 514 -A -c 20
sudo tcpdump -i lo port 28330 -A -c 20
ls /etc/rsyslog.d/
sudo azcmagent show
sudo azcmagent check --location <region>
logger --server <forwarder-ip> --port 514 "syslog test"   # from another host

# Microsoft's AMA troubleshooter (CEF)
sudo wget -O Sentinel_AMA_troubleshoot.py https://raw.githubusercontent.com/Azure/Azure-Sentinel/master/DataConnectors/Syslog/Sentinel_AMA_troubleshoot.py && sudo python3 Sentinel_AMA_troubleshoot.py --cef
```

Sentinel:

```kusto
// Firewalls that went quiet
CommonSecurityLog
| where TimeGenerated > ago(1d)
| where DeviceVendor == "Fortinet"
| summarize LastSeen = max(TimeGenerated) by DeviceName
| where LastSeen < ago(30m)

// Ingestion volume by category (cost)
CommonSecurityLog
| where TimeGenerated > ago(7d)
| where DeviceVendor == "Fortinet"
| summarize GB = round(sum(_BilledSize) / 1e9, 2) by DeviceEventCategory
| order by GB desc
```
