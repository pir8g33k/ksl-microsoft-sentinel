# ESXi authentication and audit logs: validation checklist

Use this checklist with the infrastructure team to confirm that ESXi hosts write logon and audit events and send them to the forwarder. Run it on one host first, then repeat it on the others.

## Before you start

- SSH access to one ESXi host, and access to vCenter.
- A test account on the host. Do not use a real administrator account.
- A change window if SSH or the ESXi Shell has to be enabled. Turn both off again at the end.

## Checks

### 1. Syslog target

On the host:

```
esxcli system syslog config get
```

Expected: `Remote Host` is `tcp://<forwarder-ip>:514`. If it isn't, follow Step 4 of `DEPLOYMENT.md`.

### 2. Syslog firewall ruleset

```
esxcli network firewall ruleset list -r syslog
```

Expected: `Enabled` is `true`.

### 3. Logger levels

```
esxcli system syslog config logger list
```

Expected: `hostd`, `vmauthd` and `shell` are present at `info` or lower. A level of `warning` or `error` drops logon events. Change a level only after the infrastructure team approves it.

### 4. Generate a failed login and check the host's own logs

In the Host Client, try to log in with the test account and a wrong password. Then on the host, search both logs:

```
grep -i -E "password|login|authentic|fail" /var/log/vmauthd.log | tail -n 20
grep -i -E "password|login|authentic|fail" /var/log/hostd.log | tail -n 20
```

Expected: at least one line for the failed attempt. Record the exact wording. If the file names are different on this build, run `ls /var/log/` and search the files that match.

If the attempt is missing from both logs, the host isn't writing authentication events. Stop here and raise it with the VMware team.

### 5. Confirm the forwarder receives it

On the forwarder:

```
sudo tcpdump -i any port 514 -A -c 100 | grep -i -E "password|login|authentic|fail"
```

Expected: the same wording as step 4. Repeat the failed login if nothing appears.

### 6. Confirm Sentinel receives it

In **Logs**:

```kql
Syslog
| where TimeGenerated > ago(30m)
| where SyslogMessage has_any ("password", "login", "authentic")
| project TimeGenerated, Computer, Facility, ProcessName, SyslogMessage
```

Expected: the event appears within a few minutes.

### 7. Clean up

Disable SSH and the ESXi Shell if you enabled them. Remove or lock the test account.

## Results

| Check | Expected | Result | Notes |
| --- | --- | --- | --- |
| 1. Syslog target | `tcp://<forwarder-ip>:514` | | |
| 2. Firewall ruleset | `Enabled` is `true` | | |
| 3. Logger levels | `hostd`, `vmauthd`, `shell` at `info` or lower | | |
| 4. Host logs | Failed-login line in `vmauthd.log` or `hostd.log` | | |
| 5. Forwarder | Same line in tcpdump | | |
| 6. Sentinel | Event in the `Syslog` query | | |

## What to send back

Send the results table, the exact text of the failed-login lines from step 4, and the output of the Sentinel query from step 6.
