# OnPremWindowsServers watchlist

Optional. The inventory of on-premises Windows Servers that should be reporting to Sentinel. The hunting query **Windows On-Prem - Servers in the inventory watchlist that never reported** compares it with `Heartbeat` and lists servers that were never onboarded, lost their agent or are offline.

## Create it

1. Replace the sample rows in `OnPremWindowsServers.csv` with your servers. Use the name exactly as it appears in `Heartbeat.Computer` (run `Heartbeat | distinct Computer` to see whether that is the short name or the FQDN). Matching is case-insensitive.
2. In Microsoft Sentinel go to **Configuration > Watchlist > + New**.
3. Name and alias: **OnPremWindowsServers**. Upload the CSV. **SearchKey: HostName**.

`Site`, `Role`, `Criticality` and `Owner` are returned by the hunting query and are useful for enrichment in your own rules (for example raising severity for `Criticality == "High"`).

Export a starting list from Active Directory:

```powershell
Get-ADComputer -Filter 'OperatingSystem -like "*Server*" -and Enabled -eq $true' -Properties OperatingSystem, DNSHostName |
  Select-Object @{n='HostName';e={$_.DNSHostName}}, @{n='Site';e={''}}, @{n='Role';e={$_.OperatingSystem}}, @{n='Criticality';e={'Medium'}}, @{n='Owner';e={''}} |
  Export-Csv OnPremWindowsServers.csv -NoTypeInformation
```
