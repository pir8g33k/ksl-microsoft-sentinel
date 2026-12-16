# ESXi authentication and audit logs: validation checklist

Use this checklist to confirm that an ESXi host writes logon and audit events and that they reach Microsoft Sentinel. Every step below uses the Host Client, vSphere Client or the Azure portal. No SSH, ESXi Shell or command line is needed.

## What you need

- Access to the Host Client (`https://<host-name>/ui`) or vSphere Client for the test host.
- Read access to the Log Analytics workspace `<workspace-name>` in the Azure portal.
- A test account on the host with no administrator rights, and its password.

## Hosts in scope

Add one row per host you want to check.

## How the check works

One failed login has to pass through three places. The checklist tests each one in order:

1. **The ESXi host** writes the event to its own log. Steps 1 to 4 check this.
2. **The forwarder** receives the event from the host and writes it to disk. Step 5 checks this.
3. **Microsoft Sentinel** receives the event in the `Syslog` table and the `ESXiEvents` parser recognises it. Step 6 checks this.

If all six steps pass, the host generates the log, the forwarder receives it, and Sentinel stores and parses it. The detection rules can only fire on events that get through all three.

## Checks

### 1. Syslog target

**Why:** confirms the host sends its logs to the forwarder. If this is wrong, nothing reaches the forwarder, so the later steps can't pass.

In the Host Client, go to **Host > Manage > System > Advanced settings** and find `Syslog.global.logHost`.

Pass: the value is `tcp://<forwarder-ip>:514`.

If it isn't, set it to `tcp://<forwarder-ip>:514` in the same place, enable the **syslog** firewall rule in step 2, and tell the forwarder owner before retrying.

### 2. Firewall rule

**Why:** confirms the host is allowed to send syslog traffic out. A disabled rule blocks the traffic even when the target is correct.

In the Host Client, go to **Networking > Firewall rules**.

Pass: the **syslog** rule is enabled.

### 3. Create one failed login

**Why:** creates one known event to test with. The later steps search for it, so the time and account are recorded.

Sign out of the Host Client. Try to sign in with the test account and a wrong password, once. Repeated failures can lock the account, so keep it to one attempt.

Note the time you made the attempt.

### 4. Check the host's own logs

**Why:** confirms the host writes authentication events locally. If this fails, the problem is on the ESXi host, and nothing downstream can work.

Sign in to the Host Client as an administrator. Go to **Monitor > Logs** (in vSphere Client, use the host's **Monitor** tab and the system logs view). Search for `password`, `login`, `authentic` or `fail`, and look at entries from the time of the attempt.

Pass: at least one entry for the failed attempt. Record its exact wording.

Fail: no entry at that time. The host isn't writing authentication events. Raise it with the VMware team, and attach the Host Client screenshot.

### 5. Check the forwarder

**Why:** confirms the host's messages reach the forwarder and are written to disk. If the host has the event but the forwarder doesn't, the problem is on the network or the forwarder.

Ask the forwarder owner to open the folder for this host on the forwarder, `/data/syslog/esxi/<host>/`, and look for the same wording in today's file named `<YYYY-MM-DD>.log`. If the forwarder still uses the older folder name, it is `/data/syslog/exsivmware/<host>/`. Confirm the path with the forwarder owner first.

Pass: the entry is there. If it is missing from the forwarder but present on the host, the problem is between the host and the forwarder.

### 6. Check Sentinel in the Azure portal

**Why:** confirms the event reaches the workspace. The `Syslog` query checks ingestion. The `ESXiEvents` query checks that the parser recognises it as a logon failure, which the detection rules depend on.

Open the workspace, go to **Logs**, and run:

```kql
Syslog
| where TimeGenerated > ago(30m)
| where SyslogMessage has_any ("password", "login", "authentic")
| project TimeGenerated, Computer, Facility, ProcessName, SyslogMessage
```

Pass: the entry appears within a few minutes of the attempt.

Once `ESXiEvents` is deployed, also run:

```kql
ESXiEvents(1h)
| where DvcHostname == "<host-name>"
| summarize Events = count() by EventType
```

Pass: the failed login is classed as `LogonFailure`, not `Other`.

## Results

| Check | Expected | Result | Notes |
| --- | --- | --- | --- |
| 1. Syslog target | `tcp://<forwarder-ip>:514` | | |
| 2. Firewall rule | syslog enabled | | |
| 3. Failed login made | One attempt at a known time | | |
| 4. Host logs | Entry for the attempt, with its wording | | |
| 5. Forwarder | Same wording in the host's folder | | |
| 6. Sentinel | Entry in the Syslog query, and `LogonFailure` in ESXiEvents | | |

## What to send back

Send the results table, the exact wording from step 4, and the Sentinel query results from step 6. If step 4 fails, attach the screenshot.

## Optional: command-line checks

Use these only if a step above fails and the VMware team asks for more detail. They need SSH or the ESXi Shell, so they are not part of the standard check.

- `esxcli system syslog config get` shows the log target.
- `esxcli system syslog config logger list` shows the logger levels for `hostd`, `vmauthd` and `shell`. A level of `warning` or `error` drops logon events. Change a level only with the infrastructure team's approval.

### SSH and the ESXi Shell

Keep SSH and the ESXi Shell disabled by default. The steps above don't need them. If the VMware team enables either one for the optional checks, disable it again afterwards and record the change in the results table.
