# DCR

The data collection rule (DCR) tells Azure Monitor Agent which Syslog facilities and severities to send to the `Syslog` table. The rules in this solution read `Syslog`, so a missing facility means missing detections.

| File | Purpose |
|---|---|
| `dcr-syslog-esxi.json` | The DCR definition: the Syslog facilities and severities to collect |
| `dcr-association.json` | Associates the DCR with the forwarder VM |
| `deploy-dcr.sh` | Creates the DCR and the association with the Azure CLI |

## Deploy

1. Make sure the forwarder is onboarded to Azure Arc (see `Forwarder/rsyslog/README.md`, Before you start).
2. Edit the workspace and resource group values in `deploy-dcr.sh` if your script expects them as variables.
3. Run the script, or deploy the two JSON files with `az deployment group create`.
4. Check that AMA appears on the forwarder: `sudo systemctl status azuremonitoragent`.

## Check the facilities

ESXi sends the `auth`, `daemon` and `local` facilities. Confirm what arrives:

```kql
Syslog
| where TimeGenerated > ago(1h)
| summarize Messages = count() by Facility, SeverityLevel
| order by Messages desc
```

If a facility from the forwarder is missing, add it to `dcr-syslog-esxi.json`, then redeploy the DCR.

## Changing the DCR

Changing the facility list affects what the rules can see. Record the change in `ReleaseNotes.md` and check the Analytics rules after the change.
