# Data Connectors

`Connector_VMwareESXi_SyslogAma.json` is the connector definition for the Microsoft Sentinel data connector page. It shows the connector's status and includes sample queries that use `ESXiEvents()`.

## What it does

- Registers the connector in **Microsoft Sentinel > Data connectors** as an ESXi source that collects through Syslog via AMA.
- Provides example KQL on the connector page: counts by host and process, logon events, and shell commands.

## Connect the forwarder

1. In Microsoft Sentinel, open **Data connectors** and select **Syslog via AMA**.
2. Open **Configuration** and check that the forwarder's DCR is listed (see `DCR/README.md`).
3. The connector status changes to **Connected** when data arrives. Allow 10 to 15 minutes after the first ESXi messages.

## Editing

The connector queries depend on `ESXiEvents`. If you rename or remove a column in the parser, update the sample queries in this file. Redeploy `Package/mainTemplate.json` after the change.
