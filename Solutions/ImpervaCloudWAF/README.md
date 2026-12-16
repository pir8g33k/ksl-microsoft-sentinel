# Imperva Cloud WAF for Microsoft Sentinel

Gets Imperva Cloud WAF (Incapsula) SIEM logs into Microsoft Sentinel and turns them into detections, including for clients that run **only on Azure**. Microsoft's own Imperva connector needs an AWS S3 bucket, and its older Azure Functions connector is deprecated (it writes through the retired HTTP Data Collector API). This solution adds three Azure-only ingestion paths, a parser that normalizes all four, 12 analytic rules and 8 hunting queries.

![Architecture](docs/images/architecture.png)

## Pick an ingestion path

Imperva Cloud WAF cannot send syslog and has no Azure destination: it offers **pull** (Imperva API) and **push** to SFTP, Amazon S3 or Splunk HEC. Logs wait in Imperva's repository for up to 48 hours.

| Path | How logs move | AWS | VM | Table | Folder |
| --- | --- | --- | --- | --- | --- |
| A. Microsoft CCF | Imperva S3 push, SQS, Microsoft's CCF connector | Yes | No | `SentinelImpervaWAFCloudV2Logs` | Content hub (not in this repo) |
| **B. Syslog / CEF via AMA (recommended)** | Imperva API pull by `incapsula-logs-downloader`, rsyslog, AMA | No | Yes (Azure VM or Arc) | `CommonSecurityLog` | [Forwarder](Forwarder), [DCR](DCR) |
| C. Azure Blob CCF | Imperva SFTP push to Azure Blob, Event Grid, CCF `StorageAccountBlobContainer` | No | No | `ImpervaWAFAzure_CL` | [AzureBlob](AzureBlob) |
| D. Azure push CCF | Azure Function pulls from the Imperva API, CCF push connector | No | No | `ImpervaWAFPush_CL` | [FunctionApp](FunctionApp), [Data Connectors/ImpervaWAFPush_ccf](Data%20Connectors/ImpervaWAFPush_ccf) |

- **B** is the default: same AMA/CEF pipeline as the FortiGate and ESXi solutions, and it can share their collector.
- **C** is fully codeless; use it when no VM is wanted and inbound SFTP to a storage account is acceptable.
- **D** is serverless with a small amount of code; use it when SFTP is not allowed, when log encryption must stay on, or to replace the deprecated Function connector.

Whatever path you pick, the content reads from `ImpervaWAFEvents()`, so the rules work unchanged and you can run two paths side by side during a migration.

## Quick start

```bash
# 1. Content: parser + rules (disabled for tuning) + hunting queries
az deployment group create -g <sentinel-rg> --template-file Package/mainTemplate.json \
  --parameters workspace=<workspace-name> enableRules=false

# 2a. Path B: collector (Linux VM), then DCR + AMA
sudo ./Forwarder/install-imperva-collector.sh
./DCR/deploy-dcr.sh <sentinel-rg> <workspace-resource-id> <AzureVM|ArcServer> <collector-name>

# 2b. Path C: storage (SFTP) + Event Grid + Blob CCF connector, prints the Imperva SFTP settings
./AzureBlob/deploy-blob-ccf.sh <sentinel-rg> <workspace-name> <new-storage-account>

# 2c. Path D: push connector (Sentinel > Data connectors > Deploy), then the worker
./FunctionApp/deploy-function.sh <rg> <location> <function-app> <key-vault> <storage-account>
```

Then configure the Imperva SIEM log connection for your path (format **CEF**), verify with the queries in [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md) and enable the rules.

## Contents

| Folder | What is in it |
| --- | --- |
| [Parsers](Parsers) | `ImpervaWAFEvents`: one schema over all four tables (attack type, action and result, rule, source IP and geo, request, status, user agent, site) |
| [Analytic Rules](Analytic%20Rules) | 12 scheduled rules: blocked spike, attack not blocked, scanner user agent, SQL injection / command injection / JNDI reaching the origin, admin page from an unapproved source, login brute force, multi-site probing, 404 content discovery, 5xx spike, logs stopped |
| [Hunting Queries](Hunting%20Queries) | 8 queries: top blocked sources, attack types by site, most targeted URLs, rare user agents, new country per site, bot challenges, persistent attackers, log volume and cost |
| [Forwarder](Forwarder) | Path B collector: installer (pinned downloader, venv, service account), systemd unit, env file template, rsyslog listener and a rule that keeps Imperva events out of `/var/log` |
| [DCR](DCR) | Path B CEF DCR (facility `daemon`), AMA install plus association, deploy script |
| [AzureBlob](AzureBlob) | Path C ARM template (storage with SFTP, queues, Event Grid, roles, table, DCE, DCR with CEF parsing, connector definition and connector) and deploy script |
| [Data Connectors](Data%20Connectors) | Path B connector page; Path D push connector files (table, DCR, connector definition, data connector) and packaging metadata |
| [FunctionApp](FunctionApp) | Path D worker: Python Azure Function (decompression, decryption, CEF parsing, batching, state), unit tests, deploy script |
| [Watchlists](Watchlists) | Optional `ImpervaAdminSources` watchlist of approved management IPs |
| [Package](Package) | ARM templates built from the YAML: `mainTemplate.json`, or `parser.json`, `analyticRules.json`, `huntingQueries.json` separately |
| [docs](docs) | [Deployment guide](docs/DEPLOYMENT.md), [detections](docs/DETECTIONS.md), [troubleshooting](docs/TROUBLESHOOTING.md) |

## Access logs or security logs only

Security logs (attacks) are low volume. Access logs record every request and make up most of the cost, but several rules need them: admin page access, login brute force, multi-site probing, 404 discovery and the 5xx spike. Turn them on per site under **SIEM Logs > Website Log Levels**, and use the *Log volume and cost* hunting query to watch the bill.

## Relationship to the Microsoft solution

The [Azure-Sentinel ImpervaCloudWAF solution](https://github.com/Azure/Azure-Sentinel/tree/master/Solutions/ImpervaCloudWAF) ships the AWS S3 CCF connector (Path A), the deprecated Function connector, a parser, 10 analytic rules, 10 hunting queries and a workbook. Its content reads only its own tables. Install it from the Content hub for the workbook, or for Path A; this solution's parser includes Path A, so these rules work there too.

## Validation status

The parser, rules, collector and worker were written against Imperva's documented CEF output and the source of `incapsula-logs-downloader`, and the worker's decoding, decryption, parsing and batching are covered by unit tests (`FunctionApp/tests`). The ARM templates and the end-to-end paths have not been deployed against every tenant, and the CCF Blob and Push connector kinds are new (Push is in preview). Validate against your own data before relying on the detections (see [DEPLOYMENT.md](docs/DEPLOYMENT.md) and [TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md)). Pull requests with sample events are welcome.

## Related guide

Full write-up with background: [How to Ingest Imperva Cloud WAF Logs into Microsoft Sentinel without AWS: The Complete Guide](https://www.jameseduard.com/how-to-ingest-imperva-cloud-waf-logs-into-microsoft-sentinel-without-aws/)
