# Troubleshooting

Work hop by hop, in pipeline order. A problem upstream makes everything downstream look broken. Imperva keeps undelivered logs for 48 hours: fix the pipeline within that window or the logs are gone.

## Every path: Imperva side

| Symptom | Cause and fix |
| --- | --- |
| No logs at all | The connection is not **Enabled**, no **Cloud WAF** log type was added, or every site's log level is **None** (SIEM Logs > Website Log Levels) |
| Only attacks, no normal traffic | Log level is security logs only. Several rules need access logs ([DETECTIONS.md](DETECTIONS.md)) |
| Rows in Sentinel but key fields empty | Format is not CEF (LEEF or W3C). Set CEF on the log type |

## Path B: syslog / CEF via AMA

| Hop | What can go wrong | Fastest check |
| --- | --- | --- |
| Downloader pulls from Imperva | Wrong API ID/key or URL (401/403), no outbound 443, proxy | `journalctl -u imperva-logs -n 50`; `curl -u <id>:<key> <log-server-url>logs.index` |
| Downloader decodes files | Encrypted files without a key, missing crypto libraries | Log says "No encryption keys directory": install with `--with-decryption` and add `keys/<id>/Private.key` |
| Downloader sends to rsyslog | Nothing listening on 127.0.0.1:514 TCP | `sudo ss -tlnp \| grep ':514 '` |
| rsyslog hands off to AMA | AMA file missing, or the drop rule sorts before it | `ls /etc/rsyslog.d/` (10-azuremonitoragent before 12-imperva) |
| AMA applies the DCR | DCR not associated, facility not `daemon` | DCR **Resources** tab; `sudo systemctl status azuremonitoragent` |
| AMA uploads | No outbound 443, Arc disconnected | `Heartbeat` table; `sudo azcmagent check --location <region>` |

| Symptom | Cause and fix |
| --- | --- |
| Service exits at start with `FileNotFoundError: ''` | `IMPERVA_ARCHIVE_DIR=` is set to an empty value. Comment the line out, or give it a path |
| Service exits with `NoSectionError` or `NoOptionError` | `Settings.Config` is missing or incomplete. Re-run the installer (it copies the template) |
| Service restarts every 30 seconds | Read `journalctl -u imperva-logs`. Usually credentials or the URL (it must end with `/`) |
| `Index file does not yet exist` | New connection: Imperva has not written a file yet. Wait 10 to 15 minutes |
| Events reach tcpdump on 514 but not Sentinel | DCR facility is not `daemon`, or the drop rule sorts before the AMA file |
| Events in `Syslog`, not `CommonSecurityLog` | A Syslog via AMA DCR collects `daemon` and no CEF DCR does. Use the CEF DCR |
| Duplicate events | `daemon` collected by both a Syslog and a CEF DCR. Remove it from the Syslog DCR |
| Truncated events, broken JSON in request headers | `maxMessageSize` not set before the input modules, or `IMPERVA_SYSLOG_PROTO=UDP` |
| `/var/log/syslog` grows with Imperva events | `12-imperva-drop-local.conf` missing |
| `SrcPortNumber` empty, `SourcePort` shows 443 | Expected: Imperva's `spt` is the server port; the client port is `cpt` |
| Fields renamed (`requestContext`, `flexNumber1`) | `IMPERVA_SYSLOG_CUSTOM=YES`. Set it to `NO`: the parser expects Imperva's original keys |

## Path C: Azure Blob CCF

| Hop | What can go wrong | Fastest check |
| --- | --- | --- |
| Imperva writes over SFTP | Wrong user format, password, folder, or firewall | Imperva **Test connection**; user must be `<account>.<localuser>` |
| Event Grid queues the file | Subject or `.log` filter mismatch | Storage account > Queues > `imperva-blob-notification` has messages |
| Connector reads the queue | Missing consent or roles for app `4f05ce56-...`, network rule | Queue never drains; messages land in `imperva-blob-dlq` |
| DCR ingests | Transform rejected, stream mismatch | Data connector health; `ImpervaWAFAzure_CL` empty while the queue drains |

| Symptom | Cause and fix |
| --- | --- |
| Test connection fails | User is not `<storage-account>.imperva`, password regenerated since, SFTP disabled, or the storage firewall blocks Imperva's IPs on port 22 |
| Files in `imperva-logs/waf/`, queue empty | Files land in another folder (destination must be `/waf`), or end in something other than `.log`. Check the Event Grid subscription filters and its delivery metrics |
| Queue fills and never drains | Run `az ad sp show --id 4f05ce56-95b6-4612-9d98-a45c8cc33f9f`; re-run `deploy-blob-ccf.sh` to restore the service principal and roles |
| Messages in the dead-letter queue | Files compressed or encrypted (turn both off in Imperva), or not parseable as configured. Download one file and look at it |
| Rows arrive with empty fields | A key moved or changed name: read the `Extension` column of a row and adjust that `extract()` in the DCR |
| Connector rejects `csvEscapeMode` | Use the documented `CsvEscape` key instead, or remove it (lines with embedded JSON may then be dropped) |

### Path C: storage firewall

With `allowedSourceIpRanges` set, the storage account denies every other network, including, possibly, the Sentinel collector that reads the blobs and the queue. Microsoft documents the settings in [Enable network security on connector integrated storage resources](https://learn.microsoft.com/en-us/azure/sentinel/enable-storage-network-security). Network Security Perimeter in enforced mode has blocked this connector before; test with the firewall open, then restrict it and watch the queue.

## Path D: push connector + Function

| Symptom | Cause and fix |
| --- | --- |
| Deploy button fails | Deploy from the Azure portal (not the Defender portal) during preview; check you can create app registrations and the tenant allows secrets |
| Function runs, `401` from Imperva | SIEM API ID/key wrong, or the Key Vault reference did not resolve (app settings show a red status). Check the identity's Key Vault Secrets User role |
| `403` from the Logs Ingestion API | The app registration lacks Monitoring Metrics Publisher on the DCR, or the role is still propagating (wait 30 minutes) |
| `404` from the Logs Ingestion API | Wrong DCE URI, DCR immutable ID or stream name (`Custom-ImpervaWAFPush`) |
| `encrypted with public key 'n' and no private key is configured` | Imperva encryption is on: set `IMPERVA_PRIVATE_KEY` (or `IMPERVA_PRIVATE_KEY_<n>`) as a Key Vault reference, or turn encryption off |
| `checksum mismatch` warnings | The file changed in transit or the decryption key is wrong. Rows are still sent; check the key |
| Backlog never catches up | Raise `MAX_RUN_SECONDS` (Flex Consumption allows longer runs; set `functionTimeout` in host.json to match) or run every minute (`SCHEDULE`) |
| Same events twice after a crash | Expected for at most one file: state is saved after each file |

## Commands

Imperva repository (from the collector or your machine):

```bash
curl -s -u '<api-id>:<api-key>' https://logs1.incapsula.com/<accountId>_<configId>/logs.index | tail
```

Collector:

```bash
journalctl -u imperva-logs -f
sudo tcpdump -i lo -A -s0 port 514 | grep -m3 'CEF:0|Incapsula'
sudo tcpdump -i lo -A port 28330 -c 5
sudo rsyslogd -N1
ls /etc/rsyslog.d/
```

Microsoft's AMA troubleshooter for CEF:

```bash
sudo wget -O Sentinel_AMA_troubleshoot.py https://raw.githubusercontent.com/Azure/Azure-Sentinel/master/DataConnectors/Syslog/Sentinel_AMA_troubleshoot.py
sudo python3 Sentinel_AMA_troubleshoot.py --cef
```

Path C storage:

```bash
az storage message peek --account-name <sa> -q imperva-blob-notification --num-messages 5 --auth-mode login
az storage message peek --account-name <sa> -q imperva-blob-dlq --num-messages 5 --auth-mode login
```

Sentinel:

```kusto
// Which ingestion paths deliver, and how fresh
ImpervaWAFEvents()
| where TimeGenerated > ago(1d)
| summarize Events = count(), LastEvent = max(TimeGenerated) by SourceTable

// Connector health (enable Sentinel health monitoring first)
SentinelHealth
| where TimeGenerated > ago(1d)
| where SentinelResourceName has "Imperva"
| project TimeGenerated, SentinelResourceName, Status, Description
```
