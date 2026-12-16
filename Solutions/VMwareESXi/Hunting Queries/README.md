# Hunting Queries

Eight saved hunting queries over the `ESXiEvents` parser. Use them to look at activity without creating incidents. Each `.yaml` file is one query, and `Package/huntingQueries.json` is generated from these files.

| Query | Shows |
|---|---|
| `ESXi-FailedLoginSummary` | Failed logons grouped by host, account and source |
| `ESXi-RootLoginsBySource` | Root logons grouped by source IP |
| `ESXi-NewLoginSource` | Source IPs seen logging on for the first time |
| `ESXi-RemoteAccessTimeline` | SSH and shell access over time |
| `ESXi-ShellCommandHistory` | Commands run in the ESXi Shell |
| `ESXi-VmPowerActivity` | VM power on and off events per hour |
| `ESXi-DatastoreFileTransfers` | File copies on datastores |
| `ESXi-LogVolumeByProcess` | Message volume per process, to spot noisy hosts |

## Run one

Open **Microsoft Sentinel > Hunting**, search for the query name, and run it over the time range you need. The results are for investigation, not alerts.

## Change one

1. Edit the YAML file.
2. Rebuild the package: `python3 tools/build_package.py Solutions/VMwareESXi`
3. Redeploy `Package/huntingQueries.json` or `Package/mainTemplate.json`.
