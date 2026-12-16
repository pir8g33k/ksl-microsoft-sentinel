# Deployment guide: Imperva Cloud WAF to Microsoft Sentinel

This guide deploys the content (parser, rules, hunting queries) and one ingestion path. Pick the path first ([README](../README.md#pick-an-ingestion-path)); Path B is the default. Plan for about an hour, plus a few days of real data to tune the rules.

![Architecture](images/architecture.png)

## Step 1: Prerequisites

| Item | Notes |
| --- | --- |
| Microsoft Sentinel workspace | Contributor (or Microsoft Sentinel Contributor + Log Analytics Contributor) on the workspace resource group |
| Imperva Cloud WAF | Account admin (or a user who can manage SIEM logs and API keys) |
| Azure CLI | 2.60 or later, for `az deployment group create` |
| Path B | Linux VM supported by the Azure Monitor Agent (Ubuntu 22.04/24.04, RHEL 8/9), outbound 443 to `logs1.incapsula.com` and Azure Monitor. On-premises VMs must be onboarded to Azure Arc |
| Path C | Owner (or Contributor + User Access Administrator) on the resource group; rights to create the service principal of Microsoft's collector app `4f05ce56-95b6-4612-9d98-a45c8cc33f9f` (Application Administrator, or tenant admin consent) |
| Path D | Application Developer or higher in Entra (the tenant must allow app secrets), Owner or User Access Administrator for the role assignment, Azure Functions Core Tools v4 |

Microsoft Sentinel is moving into the Microsoft Defender portal and, after 31 March 2027, is available only there. The steps use Azure portal names; in the Defender portal the same pages sit under **Microsoft Sentinel > Configuration**. Path D's connector must be deployed from the Azure portal while push connectors are in preview.

## Step 2: Deploy the content

```bash
az deployment group create -g <sentinel-rg> \
  --template-file Package/mainTemplate.json \
  --parameters workspace=<workspace-name> enableRules=false
```

This deploys the `ImpervaWAFEvents` parser, 12 analytic rules (disabled, so you can tune them first) and 8 hunting queries. The parser uses `union isfuzzy=true`, so it works before any Imperva table exists.

Optional: create the **ImpervaAdminSources** watchlist ([Watchlists/README.md](../Watchlists/README.md)).

## Step 3: Imperva settings shared by every path

Imperva console: **Account Management > SIEM Logs > Log Configuration > Add connection**.

| Setting | Path B | Path C | Path D |
| --- | --- | --- | --- |
| Delivery method | Imperva API | SFTP | Imperva API |
| Log type | Cloud WAF | Cloud WAF | Cloud WAF |
| Format | CEF | CEF | CEF |
| Compress logs | On or off | **Off** | On or off |
| Encryption | Off, or on with `--with-decryption` | **Off** | Off, or on with your private key |
| State | Enabled | Enabled | Enabled |

Then **SIEM Logs > Website Log Levels**: choose **Security logs** or **Access + Security logs** per site. Several rules need access logs ([DETECTIONS.md](DETECTIONS.md)).

Imperva keeps undelivered logs for 48 hours. Keep the rule *Imperva - Cloud WAF logs stopped arriving* enabled whatever the path.

## Path B: syslog / CEF via AMA (recommended)

Flow: Imperva log repository (HTTPS pull) > `incapsula-logs-downloader` on the collector > rsyslog on `127.0.0.1:514` (TCP, facility `daemon`) > Azure Monitor Agent > CEF DCR > `CommonSecurityLog`.

### Step B1: Imperva API connection

Create the connection with delivery method **Imperva API** and click **Generate API keys**. Copy the **API ID**, **API key** and **Log Server URL** (`https://logs1.incapsula.com/<accountId>_<configId>/`). These SIEM keys are separate from your general Imperva API keys.

### Step B2: Build the collector

Copy the `Forwarder` folder to the collector and run:

```bash
sudo ./install-imperva-collector.sh                    # unencrypted logs
sudo ./install-imperva-collector.sh --with-decryption  # Imperva log encryption on
```

The script installs rsyslog and Python, creates the `imperva` service account, installs `incapsula-logs-downloader` at a pinned commit in a virtual environment, writes `Settings.Config` and the env file, installs the rsyslog listener (unless one is loaded already) and the drop rule, and enables the `imperva-logs` service.

Fill in `/etc/imperva/logs-downloader.env` (API ID, key, Log Server URL) and start it:

```bash
sudo nano /etc/imperva/logs-downloader.env
sudo systemctl restart imperva-logs
journalctl -u imperva-logs -f
```

Leave `IMPERVA_ARCHIVE_DIR` commented out unless you want an archive: an empty value makes the downloader fail at startup. With encryption on, save your private key as `/etc/incapsula/logs/config/keys/<publicKeyId>/Private.key` (owner `imperva`, mode 0600).

### Files on the collector

| File | Created by | What it does |
| --- | --- | --- |
| `/opt/imperva/logs-downloader` | This solution | Imperva's downloader at a pinned commit, with its own venv |
| `/etc/imperva/logs-downloader.env` | This solution | API credentials and syslog target (root:imperva, 0640) |
| `/etc/incapsula/logs/config/Settings.Config` | This solution | Required by the downloader; the env file overrides it. Also holds the last processed file id |
| `/etc/systemd/system/imperva-logs.service` | This solution | Runs the downloader continuously, hardened |
| `/etc/rsyslog.d/05-imperva-listener.conf` | This solution, unless another listener exists | TCP 514 on 127.0.0.1, `maxMessageSize=64k` |
| `/etc/rsyslog.d/10-azuremonitoragent-omfwd.conf` | Azure Monitor Agent | Forwards every message to AMA on `127.0.0.1:28330`. Do not edit |
| `/etc/rsyslog.d/12-imperva-drop-local.conf` | This solution | Keeps Imperva events out of `/var/log/syslog`. Must sort after the AMA file |

The collector can be the same machine as the FortiGate or ESXi forwarder: the installer reuses an existing listener, and the Imperva DCR collects facility `daemon`, which those solutions do not use.

### Step B3: DCR and AMA

```bash
./DCR/deploy-dcr.sh <sentinel-rg> <workspace-resource-id> <AzureVM|ArcServer> <collector-name> [collector-rg] [--skip-agent]
```

The DCR collects facility `daemon` at `Info` and above into `CommonSecurityLog`. The downloader always sends `daemon.info` (PRI `<30>`).

Portal alternative: **Data connectors > Common Event Format (CEF) via AMA > Open connector page > + Create data collection rule**, select the collector, and if the wizard shows a **Collect** tab, set `LOG_DAEMON` to `LOG_INFO`.

Do not collect `daemon` in a Syslog via AMA DCR on the same machine, or every event is stored twice.

### Step B4: Check the file order

```bash
ls /etc/rsyslog.d/
```

`10-azuremonitoragent-omfwd.conf` must sort before `12-imperva-drop-local.conf`. If it does not, rename the Imperva file (for example to `13-imperva-drop-local.conf`) and restart rsyslog, otherwise events are dropped before AMA sees them.

### Step B5: Verify

On the collector:

```bash
journalctl -u imperva-logs --since "15 min ago"                    # index downloaded, files processed
sudo tcpdump -i lo -A -s0 port 514 | grep -m3 'CEF:0|Incapsula'      # downloader -> rsyslog
sudo tcpdump -i lo -A port 28330 -c 5                               # rsyslog -> AMA
grep -c Incapsula /var/log/syslog                                   # must not grow
```

In Sentinel, after 5 to 20 minutes:

```kusto
CommonSecurityLog
| where TimeGenerated > ago(1h)
| where DeviceVendor =~ "Incapsula"
| summarize Events = count(), LastSeen = max(TimeGenerated) by DeviceProduct, DeviceAction
```

## Path C: Azure Blob CCF (no VM)

Flow: Imperva > SFTP (22) > Azure Storage (hierarchical namespace, SFTP on) > Event Grid > storage queue (+ dead-letter queue) > CCF connector (Microsoft service principal) > DCE/DCR (parses CEF) > `ImpervaWAFAzure_CL`.

### Step C1: Deploy

```bash
./AzureBlob/deploy-blob-ccf.sh <sentinel-rg> <workspace-name> <new-storage-account> [imperva-cidr ...]
```

The script registers the resource providers, creates (or finds) the service principal of Microsoft's collector app, deploys [AzureBlob/azuredeploy.json](../AzureBlob/azuredeploy.json) and generates the SFTP password. The template creates:

| Resource | Notes |
| --- | --- |
| Storage account | StorageV2, hierarchical namespace, SFTP and local users on, TLS 1.2, LRS or ZRS (SFTP accounts cannot use GRS) |
| Container `imperva-logs` and local user `imperva` | Home directory = the container, permissions read/create/write/delete/list (Imperva's test connection deletes its test file) |
| Queues `imperva-blob-notification` and `imperva-blob-dlq` | Blob-created messages and failed messages |
| Event Grid system topic and subscription | `BlobCreated` under `/waf/`, files ending `.log`, completed writes only (`data.api` FlushWithClose, PutBlob, PutBlockList, CopyBlob), so the empty file an SFTP upload creates first is ignored |
| Role assignments | Storage Blob Data Contributor on the container and Storage Queue Data Contributor on the account, for the collector service principal (as in Microsoft's Blob CCF template) |
| Table `ImpervaWAFAzure_CL`, DCE, DCR | The DCR drops each file's header lines and parses CEF into typed columns ([transform.kql](../AzureBlob/transform.kql)) |
| Connector definition and data connector | Kind `StorageAccountBlobContainer`, CSV with no header and the record separator U+001E as delimiter (each line is one value), no escaping: the same settings as Microsoft's Imperva S3 connector |

Pass Imperva's published IP ranges as extra arguments to restrict the storage firewall. Read [TROUBLESHOOTING.md](TROUBLESHOOTING.md#path-c-storage-firewall) first: the Sentinel collector must still reach the account.

### Step C2: Imperva SFTP connection

Use the values the script prints:

| Field | Value |
| --- | --- |
| Delivery method | SFTP |
| Host | `<storage-account>.blob.core.windows.net` (port 22) |
| User | `<storage-account>.imperva` |
| Password | Generated in Step C1 (shown once) |
| Destination folder | `/waf` |

**Test connection** should report success. Then add log type **Cloud WAF**, format **CEF**, compression **off**, encryption **off**.

### Step C3: Verify

```kusto
ImpervaWAFAzure_CL
| where TimeGenerated > ago(1h)
| summarize Events = count(), Sites = dcount(SiteName), LastSeen = max(TimeGenerated) by Action
```

In the storage account, files should appear under `imperva-logs/waf/`, `imperva-blob-notification` should drain, and `imperva-blob-dlq` should stay empty.

## Path D: Azure push CCF + Function (no VM, no SFTP)

Flow: Imperva log repository (HTTPS pull) > Azure Function (timer, every 5 minutes) > Entra token (client credentials) > DCE > DCR > `ImpervaWAFPush_CL`.

### Step D1: Package and deploy the push connector

Push connectors deploy through Microsoft's packaging tool:

1. Fork and clone `Azure/Azure-Sentinel`. Copy `Data Connectors/ImpervaWAFPush_ccf` to `Solutions/ImpervaWAFPush/Data Connectors/ImpervaWAFPush_ccf`, and the files under its `packaging` folder to `Solutions/ImpervaWAFPush/` (`Data/Solution_ImpervaWAFPush.json`, `SolutionMetadata.json`). Set `BasePath` in the solution file.
2. Run `Tools/Create-Azure-Sentinel-Solution/V3/createSolutionV3.ps1`. An arm-ttk validation failure is expected for push connectors and can be ignored.
3. Azure portal > **Deploy a custom template** > upload `Package/mainTemplate.json` into the Sentinel resource group.
4. Microsoft Sentinel (Azure portal) > **Data connectors** > **Imperva Cloud WAF (Push)** > **Deploy**.
5. Copy the six values it shows: tenant ID, application ID, secret (shown once), DCE URI, DCR immutable ID, stream name `Custom-ImpervaWAFPush`.

### Step D2: Imperva API connection

As in Step B1. Compression can stay on. With encryption on, keep the private key (PEM) for Step D3.

### Step D3: Deploy the worker

```bash
export IMPERVA_LOG_SERVER_URL=https://logs1.incapsula.com/<accountId>_<configId>/
export IMPERVA_API_ID=<id> IMPERVA_API_KEY=<key>
export AZURE_TENANT_ID=<tenant> PUSH_APP_ID=<app id> PUSH_APP_SECRET=<secret>
export DCE_URI=<dce uri> DCR_IMMUTABLE_ID=<dcr-...>
export IMPERVA_PRIVATE_KEY_FILE=./Private.pem      # only with encryption on
./FunctionApp/deploy-function.sh <rg> <location> <function-app> <key-vault> <function-storage>
```

The script creates a Python 3.11 Function App on the Flex Consumption plan with a managed identity, a Key Vault (RBAC) holding the Imperva API key, the app secret and the optional private key, Key Vault references in the app settings, and publishes the code.

How the worker behaves:

- Every 5 minutes it reads `logs.index`, works out which files it has not sent (state in the `imperva-state` blob container) and processes them oldest first.
- Each file is downloaded with Basic auth, decrypted if needed (RSA PKCS#1 v1.5 key unwrap, AES-CBC), decompressed, checksum-checked, parsed and sent in batches under 1 MB, with retries on 429 and 5xx.
- State is saved after each file, so a crash re-sends at most one file. Timer runs do not overlap.
- The first run works through up to 48 hours of backlog, `MAX_RUN_SECONDS` (default 240) at a time.
- A file it cannot decrypt is logged and retried on the next run; the others continue.

Run the unit tests before changing the code: `cd FunctionApp && python3 -m unittest discover -s tests -v` (needs `requests` and `cryptography`).

### Step D4: Verify

```kusto
ImpervaWAFPush_CL
| where TimeGenerated > ago(1h)
| summarize Events = count(), Sites = dcount(SiteName), LastSeen = max(TimeGenerated) by Action
```

In Application Insights, each run logs a line starting `Imperva run:` with the files and events processed.

### Migrating from the deprecated Function connector

1. Deploy Path D (or B or C) next to the old Function App and let both run for a day.
2. Compare: `union ImpervaWAFCloud_CL, ImpervaWAFPush_CL | where TimeGenerated > ago(1d) | summarize count() by Type, bin(TimeGenerated, 1h)`.
3. Move rules to `ImpervaWAFEvents()`, stop and delete the old Function App, and remove the workspace key from its settings.
4. Generate a new SIEM API key in Imperva if the old one sat in plain app settings.

## Step 4: Verify the parser and test the rules

```kusto
// Rows per ingestion path, and classification
ImpervaWAFEvents()
| where TimeGenerated > ago(1h)
| summarize count() by SourceTable, EventResult, IsAttack

// Key fields are populated (each should be close to Total)
ImpervaWAFEvents()
| where TimeGenerated > ago(1h)
| summarize Total = count(), WithSrc = countif(isnotempty(SrcIpAddr)), WithSite = countif(isnotempty(SiteName)),
    WithAction = countif(isnotempty(DvcAction)), WithStatus = countif(isnotnull(HttpStatusCode))
    by SourceTable
```

Then generate harmless test traffic against a site you own (and are allowed to test), for example:

```bash
curl -A "sqlmap/1.7" "https://<your-site>/"                       # scanner user agent (blocked or challenged)
curl "https://<your-site>/?id=1%20union%20select%201,2"            # SQL injection, should be blocked
curl "https://<your-site>/does-not-exist-$RANDOM"                   # 404 (access logs)
```

Confirm each request appears in `ImpervaWAFEvents()` with the expected `EventName` and `EventResult`, then enable the rules (Analytics > select > Enable) one group at a time, starting with the low-noise ones: attack not blocked, injection reaching the origin, logs stopped.
