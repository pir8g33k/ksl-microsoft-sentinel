# Detections

All rules and hunting queries read from the `ImpervaWAFEvents()` parser, not from a table directly (except the log volume query, which needs `_BilledSize`), so they work on every ingestion path. Rules are deployed **disabled** by `Package/mainTemplate.json` when you pass `enableRules=false`: tune them first. Incidents group alerts by source IP (`build.yaml`).

**Needs access logs** means the site's log level must include access logs, not only security logs.

## Analytic rules

| Rule | Severity | Frequency / period | Logic | Needs access logs | Tuning |
| --- | --- | --- | --- | --- | --- |
| Imperva - Attack detected but not blocked | High | 15m / 15m | `IsAttack` and `EventResult == "Allowed"` | No | Sites in monitoring mode alert constantly: fix the policy or exclude the site |
| Imperva - SQL injection pattern reached the origin | High | 15m / 15m | SQL injection regex on the decoded URL and query, request not blocked | No | Add exclusions for apps that pass SQL in parameters (reporting tools) |
| Imperva - Command injection or path traversal pattern reached the origin | High | 15m / 15m | OS command / traversal regex (double URL-decoded), request not blocked | No | Same as above |
| Imperva - JNDI lookup string (Log4Shell) reached the origin | High | 15m / 15m | `jndi:` or obfuscated `${...j...n...d...i...:` in URL, query, user agent or referrer, not blocked | No | None usually needed |
| Imperva - Blocked request spike from a single source | Medium | 1h / 1h | 200+ blocked requests from one IP | No | `Threshold` |
| Imperva - Known attack tool or scanner user agent | Medium | 1h / 1h | User agent names sqlmap, Nikto, Nmap, Nuclei, WPScan, Acunetix and others | No (better with) | Exclude your own vulnerability scanners by IP |
| Imperva - Admin or management page reached from an unapproved source | Medium | 1h / 1h | 2xx/3xx to wp-admin, administrator, phpMyAdmin, Tomcat manager, OWA/ECP, cPanel, Webmin from a public IP not in `ImpervaAdminSources` | Yes | Add approved IPs to the watchlist |
| Imperva - Brute force or credential stuffing against a login page | Medium | 15m / 15m | 30+ POSTs to login/sign-in/token paths from one IP to one site | Yes | `Threshold`; add your own login paths to the regex |
| Imperva - Single source probing many protected sites | Medium | 1h / 1h | One IP on 5+ sites, more than half the requests failed or blocked | Yes | `SiteThreshold` |
| Imperva - Spike in server errors (5xx) for a protected site | Medium | 15m / 1d | 50+ 5xx in 15 minutes and 5 times the site's average for the previous day | Yes | `MinErrors`, `Ratio` |
| Imperva - Cloud WAF logs stopped arriving | Medium | 1h / 1d | A table that had data in the last day, silent for 1 hour | No | `SilenceThreshold`. Imperva keeps undelivered logs for 48 hours only |
| Imperva - Content discovery (high rate of 404 responses from one source) | Low | 1h / 1h | 300+ 404s on 100+ distinct URLs from one IP to one site | Yes | `NotFoundThreshold`, `DistinctUrlThreshold` |

MITRE ATT&CK techniques: T1190, T1595 (.002, .003), T1059, T1203, T1078, T1110 (.001, .004), T1083, T1499, T1498, T1562.008.

## Hunting queries

| Query | Use it to |
| --- | --- |
| Imperva - Top blocked sources | Build an upstream block list |
| Imperva - Attack types by site | Find attack types a site lets through (policy gaps) |
| Imperva - Most targeted URLs | See which endpoints attackers focus on |
| Imperva - Rare user agents | Spot custom scripts and tools before they match a signature |
| Imperva - New source country for a site | Allowed traffic from a country a site never saw in 14 days |
| Imperva - Bot challenge activity | Sources failing CAPTCHA and JavaScript challenges |
| Imperva - Persistent attackers (low and slow) | Attackers active on 3+ days who stay under spike thresholds |
| Imperva - Log volume and cost by ingestion path | Decide whether access logs belong on a cheaper table plan |

## Parser fields used by the rules

| Field | Imperva CEF key | Notes |
| --- | --- | --- |
| `EventName` | CEF Name | `Normal` for clean requests, otherwise the attack type |
| `IsAttack` | Derived | `EventName` set and not `Normal` |
| `DvcAction` | `act` | REQ_PASSED, REQ_CACHED_*, REQ_BLOCKED_*, REQ_CHALLENGE_*, REQ_BAD_* |
| `EventResult` | Derived from `act` | Blocked, Challenged, Allowed, Unknown |
| `RuleName` | `cs9` | Security events only |
| `SrcIpAddr`, `SrcPortNumber` | `src`, `cpt` | Imperva's `spt` is the server port |
| `SrcGeoCountry`, `SrcGeoCity` | `ccode`, `cicode` | |
| `Url`, `UrlQuery`, `HttpRequestMethod` | `request`, `qstr`, `requestMethod` | `request` includes the host name |
| `HttpStatusCode` | `cn1` | Access logs |
| `HttpUserAgent`, `ClientType`, `ClientApp` | `requestClientApplication`, `dproc`, `cs6` | |
| `SiteName`, `SiteId`, `PoP` | `sourceServiceName`, `siteid`, `deviceFacility` | |
| `SourceTable` | | Which ingestion path the row came from |
