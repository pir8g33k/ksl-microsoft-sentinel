# rsyslog on the forwarder: full setup

This guide explains how the rsyslog files in this folder fit together, how to install them on the Linux forwarder, and how to keep the local copies cleaned up on a schedule.

The forwarder receives syslog from the ESXi hosts and vCenter on TCP and UDP 514. It hands every message to the Azure Monitor Agent (AMA), which sends it to the `Syslog` table in Sentinel. It also keeps a local copy of the ESXi and vCenter logs on a dedicated partition.

## Files

| File | Purpose | Install? |
|---|---|---|
| `05-esxi-listener.conf` | Opens UDP and TCP 514 listeners with a larger queue | Yes, unless Microsoft's installer already loaded the listeners |
| `15-esxi-custom-partition.conf` | Writes all network syslog to `/data/syslog/exsivmware/<host>/<date>.log` | Yes, for a single folder for all ESXi traffic |
| `../rsyslog-per-host/15-esxi-per-host.conf` | Per-host folders, limited to ESXi and vCenter IPs | Instead of `15-esxi-custom-partition.conf`, not with it |
| `20-drop-remote-local.conf.alternative` | Drops network messages after AMA, no local copy | Only if you do not want local copies. Not with `15-` |

Install either the custom partition file or the per-host file, never both.

## Before you start

- A dedicated partition mounted on `/data`. The installer stops if `/data` is not a mount point.
- The ESXi and vCenter management IPs. You need these for the per-host file.
- The forwarder's own IP, so its own messages stay out of the ESXi tree.
- The forwarder is onboarded to Azure Arc and associated with the DCR (see `../DCR/README.md`). AMA installs on association.
- Outbound TCP 443 to Azure.

## Step 1: Run the installer

From this folder:

```bash
sudo ./install-forwarder.sh
```

The installer:

1. installs rsyslog and enables it
2. creates `/data/syslog/exsivmware` with the right owner (`syslog:adm` on Ubuntu/Debian, `root` on RHEL) and the AppArmor or SELinux setting
3. installs `05-esxi-listener.conf` and `15-esxi-custom-partition.conf`
4. adds the daily cleanup job to cron (see Step 6)
5. opens 514 in ufw or firewalld, if either is active

If you want the per-host layout, the next step replaces the `15-` file.

## Step 2: Switch to per-host folders (optional)

Skip this step if one folder for all ESXi logs is enough.

Run these from the `Forwarder` folder:

```bash
sudo rm /etc/rsyslog.d/15-esxi-custom-partition.conf
sudo install -m 0644 rsyslog-per-host/15-esxi-per-host.conf /etc/rsyslog.d/15-esxi-per-host.conf
sudo nano /etc/rsyslog.d/15-esxi-per-host.conf   # replace the placeholder IPs
```

Fill in the IP list in the file:

- every ESXi host management IP
- the vCenter IP
- the forwarder's own IP, so its messages are excluded

Keep the `if` condition intact: the `or` group, the closing `)`, and the `and` with the collector exclusion.

Do not leave the old file in place. It matches every network source and would catch FortiGate and other devices.

## Step 3: Check file order

rsyslog reads `/etc/rsyslog.d/` in filename order. AMA's file must sort before the ESXi file:

```bash
ls /etc/rsyslog.d/
```

Expected order:

```
10-azuremonitoragent-omfwd.conf   <- AMA: hands every message to AMA
05-esxi-listener.conf              (listeners; no order dependency with 10-)
15-esxi-per-host.conf              <- or 15-esxi-custom-partition.conf
50-default.conf                    <- distro default, /var/log/syslog
```

If AMA's file sorts after `15-`, rename the ESXi file so it sorts after AMA's file, for example `20-esxi-per-host.conf`. Otherwise the `stop` runs first and ESXi logs never reach Sentinel.

## Step 4: Validate and restart

```bash
sudo rsyslogd -N1                 # syntax check
sudo systemctl restart rsyslog
sudo systemctl status rsyslog --no-pager
ss -tulnp | grep ':514 '          # TCP and UDP 514 should both be listed
```

If `rsyslogd -N1` reports an error, fix it before restarting. A common cause is the listener modules loaded twice, once by Microsoft's installer and once by `05-esxi-listener.conf`. Remove one.

## Step 5: Configure the hosts

Each ESXi host and the vCenter appliance must point to the forwarder. On each ESXi host, set `Syslog.global.logHost` to `tcp://<forwarder-ip>:514` and enable the outbound `syslog` firewall ruleset.

From the ESXi shell or SSH:

```bash
esxcli system syslog config set --loghost='tcp://<forwarder-ip>:514'
esxcli system syslog reload
esxcli network firewall ruleset set --ruleset-id=syslog --enabled=true
esxcli network firewall refresh
```

For vCenter, use the VAMI (port 5480), **Syslog > Forwarding configuration**, then Send Test Message.

Wait a few minutes after the change before you check Sentinel.

## Step 6: Automate cleanup

The installer adds a daily job in cron. It runs at 02:15 and does two things:

- gzips files for days that are finished (any `.log` older than 60 minutes and not today's file)
- deletes compressed files older than the retention period (30 days by default)

It is set up in `/etc/cron.d/esxi-log-cleanup`:

```
15 2 * * * root /opt/esxi-forwarder/cleanup-old-logs.sh 30
```

To change retention, edit the number, or install with a different value:

```bash
sudo ./install-forwarder.sh --retention 60
```

To check it works:

```bash
cat /etc/cron.d/esxi-log-cleanup
sudo /opt/esxi-forwarder/cleanup-old-logs.sh 30    # run now
ls -R /data/syslog/exsivmware | head
```

Logrotate is not needed. rsyslog already writes one file per host per day, and the date is in the filename, so cron handles the rotation and expiry.

Keep this job pointing at `/data/syslog/exsivmware`. It works on that path only, so it does not touch the FortiGate or other folders in `/data/syslog/`.

## Step 7: Verify

On the forwarder:

```bash
sudo tcpdump -i any port 514 -A -c 20          # messages arriving from ESXi and vCenter
sudo tcpdump -i any port 28330 -A -c 20        # rsyslog handing messages to AMA
ls -R /data/syslog/exsivmware | head           # one folder per device
tail -n 5 /data/syslog/exsivmware/*/$(date +%F).log
```

In Sentinel, run:

```kql
Syslog
| where TimeGenerated > ago(1h)
| summarize Count = count() by Computer
| order by Count desc
```

Every ESXi host and the vCenter should appear. A device name that appears twice (short name and FQDN) means the folder layout splits that host. See the naming note below.

## Naming note

The folder name comes from the device's hostname. If one host sends `VMBPESXI01` and another path sends `VMBPESXI01.vitasoy.com`, you get two folders for one host. Pick one of these:

- Keep `%HOSTNAME%` and make sure every host sends the same form.
- Switch the folder key to the sender IP. In `15-esxi-per-host.conf`, change `dynaFile="EsxiPerHost"` to `dynaFile="EsxiPerIp"`. The IP does not change when a hostname does.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| rsyslog fails to start | Listener modules loaded twice, or a syntax error | `sudo rsyslogd -N1`; remove the duplicate listener |
| Files on `/data` but nothing in Sentinel | AMA's file sorts after the ESXi file, so `stop` runs first | Rename the ESXi file to sort after AMA's, restart rsyslog |
| No folder for a host | IP not in the list, or host not sending | Add the IP to the condition; check with tcpdump |
| FortiGate logs in the ESXi folder | Old `15-esxi-custom-partition.conf` still installed | Remove it; keep only one ESXi file |
| Forwarder's own messages in the ESXi folder | Collector IP not excluded | Add it to the `!=` check |
| Folder not created, permission error | AppArmor (Ubuntu) or SELinux (RHEL) blocks writes | Ubuntu: `sudo dmesg \| grep -i apparmor`; RHEL: `ls -Zd /data/syslog`, `sudo ausearch -m avc -ts recent` |
| Disk filling | Retention too long or no cleanup | Check `/etc/cron.d/esxi-log-cleanup`; run the cleanup script by hand |
| Root disk full, AMA stopped | ESXi logs going to `/var/log` | Install one of the ESXi files, or the drop-only alternative |
