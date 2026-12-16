# FortiGateAdminSources watchlist

Optional. Lists the public IP addresses that are allowed to manage the FortiGates.

The rule **FortiGate - Administrator login from a public or unapproved source** alerts on any successful administrator login from a public IP. Sources in this watchlist are ignored, so add your office egress addresses, VPN concentrators or MSSP jump hosts here instead of editing the rule.

Private (RFC 1918) addresses are ignored by the rule already and do not need to be listed.

## Create it

1. Replace the sample rows in `FortiGateAdminSources.csv` with your addresses (documentation-range examples are included: 203.0.113.0/24 and 198.51.100.0/24).
2. In Microsoft Sentinel go to **Configuration > Watchlist > + New**.
3. Name and alias: **FortiGateAdminSources**. Upload the CSV. **SearchKey: SourceIp**.

The extra columns (Description, Owner) are for your own reference; the rule only reads the search key. If the watchlist does not exist, the rule still runs and treats every public source as unapproved.
