# Parsers

This folder holds the KQL functions the rules, hunting queries and workbook depend on. Each `.yaml` file is the source of one saved function in the Log Analytics workspace.

| File | Function | Used by | Deployed by |
|---|---|---|---|
| `ESXiEvents.yaml` | `ESXiEvents` | All analytic rules and hunting queries in this solution | `Package/parser.json` (also included in `Package/mainTemplate.json`) |
| `VMwareESXi.yaml` | `VMwareESXi` (optional) | Microsoft's VMware ESXi solution, if you use it | `Package/parser-VMwareESXi.json` |

Do not install both functions as the same name from different sources. If the Microsoft VMware ESXi solution is installed after this one, its `VMwareESXi` function replaces ours.

## What the parsers read

Both functions read the `Syslog` table. A host counts as ESXi when it is:

1. listed in the `ESXiHosts` watchlist (`SearchKey` = host name), or
2. (`VMwareESXi` only) listed in the `ASimSourceType` watchlist with `SearchKey` = `VMwareESXi`, or
3. (`VMwareESXi` only) listed in `ManualHosts` inside the query, or
4. seen sending an ESXi-only process such as `hostd`, `vpxa`, `vmkernel`, `vobd`, `fdm` in the lookback period.

## Fetch the real host names first

Before you change a host list, find the names the workspace actually receives. Run this in Microsoft Sentinel, **Logs**:

```kql
Syslog
| where TimeGenerated > ago(7d)
| where ProcessName in~ ("hostd", "vpxa", "vmkernel", "vobd", "fdm")
| summarize Messages = count(), LastSeen = max(TimeGenerated) by Computer
| order by Computer asc
```

Use the names in `Computer` exactly as they appear. If one host shows up twice (short name and FQDN), pick one form and use it in the watchlist and in `ManualHosts`.

The `ESXiHosts.csv` and `ManualHosts` examples use placeholder names such as `esxi-01.example.com`. Replace them with the names from this query.

## Recommended: manage hosts in the watchlist

Use the **ESXiHosts** watchlist to list ESXi hosts. You don't need to edit the parser to add or remove a host. Both parsers read this watchlist on every run.

- **Add a host:** add a row to `Watchlists/ESXiHosts.csv`, then upload the CSV to the `ESXiHosts` watchlist in Microsoft Sentinel (Configuration > Watchlist). No redeploy is needed.
- **Remove a host:** delete its row and upload again.
- **Check it:** run `_GetWatchlist('ESXiHosts') | project SearchKey` in Logs to see what the parser sees.

Set `SearchKey` to the host name exactly as it appears in the `Computer` column (see the query above). Keep the watchlist as the single list of ESXi hosts. The `ManualHosts` option in `VMwareESXi.yaml` is a fallback for an environment where a watchlist can't be used. Hosts in `ManualHosts` need a parser edit and redeploy, so use it only when needed.

## Update the parser

1. **Edit the source.** Change the `FunctionQuery` block in the YAML file. Keep the function name, alias and parameters unchanged.
2. **Keep the output columns.** The analytic rules read columns such as `DvcHostname`, `EventType`, `ActorUsername`, `SrcIpAddr` and `Message`. Renaming or removing a column breaks the rules. Adding a column is safe.
3. **Bump the version.** Set `Version` and `LastUpdated` at the top of the YAML so the change is traceable.
4. **Rebuild the package.** The `Package/*.json` files are generated from the YAML. From the repo root:

   ```bash
   python3 tools/build_package.py Solutions/VMwareESXi
   ```

   Install PyYAML first if the script reports it missing. Check the diff: the only changes in `Package/` should match your YAML edit.
5. **Test in Logs.** Paste the function body into **Logs** with a time filter and check the output:

   ```kql
   ESXiEvents(7d)
   | summarize Events = count() by EventType
   | order by Events desc
   ```

   Many `Other` results mean ESXi message wording differs from the patterns in the query. Compare `RawMessage` values before you deploy.
6. **Deploy.** Redeploying the package overwrites the saved function in the workspace:

   ```bash
   az deployment group create -g <sentinel-resource-group> \
     --template-file Solutions/VMwareESXi/Package/parser.json \
     --parameters workspace=<workspace-name>
   ```

   Use `parser-VMwareESXi.json` instead if you changed `VMwareESXi.yaml`. Allow 10 to 15 minutes before the function is callable everywhere.
7. **Verify.** Run `ESXiEvents() | take 10` in Logs, then check that the rules still return results. Watch **Analytics** for rule errors after the change.

## Roll back

Revert the YAML and the matching `Package/` changes with git, rebuild, and redeploy the previous package:

```bash
git revert <commit>
python3 tools/build_package.py Solutions/VMwareESXi
az deployment group create -g <sentinel-resource-group> --template-file Solutions/VMwareESXi/Package/parser.json --parameters workspace=<workspace-name>
```

## Notes

- Do not edit the function in the Logs blade and leave the repo unchanged. The next deployment overwrites it. If you do change it in the portal, copy the final query back into the YAML and rebuild.
- `ESXiEvents` is written for ESXi 7.0 and 8.0 message formats. Check it against new ESXi releases before relying on the detections.
