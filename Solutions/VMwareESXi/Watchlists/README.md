# ESXiHosts watchlist

Optional. Lists ESXi hosts explicitly for the `ESXiEvents` parser.

The parser already detects any host that sends an ESXi-only process (`hostd`, `vpxa`, `vmkernel`, `vobd`, `vmkwarning`, `hostd-probe`, `fdm`, `vmauthd`). Use the watchlist when:

- a host is quiet and may not send those processes every day, or
- the DCR only collects auth facilities, so the auto-detection never sees `hostd`.

## Create it

1. Replace the sample rows in `ESXiHosts.csv` with your hosts. Use the name exactly as it appears in `Syslog.Computer`. Run `Syslog | distinct Computer` to check whether that is the short name or the FQDN.
2. In Microsoft Sentinel go to **Configuration > Watchlist > + New**.
3. Name and alias: **ESXiHosts**. Upload the CSV. **SearchKey: HostName**.

The extra columns (Cluster, Environment, Owner) are for enrichment in your own queries; the parser only reads the search key.
