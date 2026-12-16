# Analytic Rules

Fifteen analytic rules that detect risky ESXi activity from the `ESXiEvents` parser. Each `.yaml` file is one rule. `Package/analyticRules.json` is generated from these files.

## Rules

| Rule | Detects |
|---|---|
| `ESXi-BruteForce` | Repeated failed logons from one source |
| `ESXi-SuccessAfterFailures` | A successful logon after a run of failures |
| `ESXi-RootLoginDirect` | Direct root logon |
| `ESXi-LocalAccountCreated` | A local account created on a host |
| `ESXi-RootPasswordChanged` | Root password change |
| `ESXi-SshEnabled` | SSH enabled on a host |
| `ESXi-ShellEnabled` | ESXi Shell enabled |
| `ESXi-LockdownDisabled` | Lockdown mode disabled |
| `ESXi-SecurityControlTampering` | Security settings changed from the shell |
| `ESXi-SuspiciousShellExecution` | Suspicious commands run in the shell |
| `ESXi-VmKillFromShell` | A VM killed from the shell |
| `ESXi-MassVmPowerOff` | Many VMs powered off in a short time |
| `ESXi-UnsignedVibOrAcceptanceLevel` | Unsigned VIB or lowered acceptance level |
| `ESXi-ExecInstalledOnlyDisabled` | `execInstalledOnly` turned off |
| `ESXi-HostStoppedLogging` | A host has stopped sending logs |

## Change a rule

1. Edit the YAML file. Keep `id`, `name` and the entity mappings unless you intend to change them.
2. Tune thresholds in the `query` (for example the failure count in `ESXi-BruteForce`) and check the results in **Logs** over at least 7 days first.
3. Rebuild the package: `python3 tools/build_package.py Solutions/VMwareESXi`
4. Redeploy `Package/analyticRules.json` or `Package/mainTemplate.json`.

## Tuning before enabling

Deploy with `enableRules=false`, run each query in **Logs**, and set thresholds to a level your estates' normal activity does not trigger. Enable rules one at a time.

## Note on `ESXi-HostStoppedLogging`

This rule depends on the host list in `ESXiHosts`. Add every host you expect to report, or the rule cannot tell a quiet host from a host that was never configured.
