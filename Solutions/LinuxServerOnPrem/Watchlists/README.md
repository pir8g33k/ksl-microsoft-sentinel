# OnPremLinuxServers watchlist

Optional. The inventory of on-premises Linux servers that should be reporting to Sentinel. The hunting query **Linux On-Prem - Servers in the inventory watchlist that never reported** compares it with `Heartbeat` and lists servers that were never onboarded, lost their agent or are offline.

## Create it

1. Replace the sample rows in `OnPremLinuxServers.csv` with your servers. Use the name exactly as it appears in `Heartbeat.Computer` (run `Heartbeat | where OSType == "Linux" | distinct Computer`; AMA on Linux usually reports the short hostname). Matching is case-insensitive.
2. In Microsoft Sentinel go to **Configuration > Watchlist > + New**.
3. Name and alias: **OnPremLinuxServers**. Upload the CSV. **SearchKey: HostName**.

`Site`, `Role`, `Criticality` and `Owner` are returned by the hunting query and are useful for enrichment in your own rules (for example raising severity for `Criticality == "High"`).

Export a starting list from an Ansible inventory:

```bash
ansible-inventory -i inventory.ini --list | python3 -c '
import json, sys
inv = json.load(sys.stdin)
print("HostName,Site,Role,Criticality,Owner")
for h in sorted(inv.get("_meta", {}).get("hostvars", {})):
    print(f"{h.split(\".\")[0]},,,Medium,")'
```
