# Package

These files are the Azure Resource Manager (ARM) templates that deploy the solution into a Microsoft Sentinel workspace. They are generated from the YAML and JSON sources in the other folders. Edit the sources, then rebuild. Do not hand-edit these files.

| File | Deploys |
|---|---|
| `parser.json` | The `ESXiEvents` function (from `Parsers/ESXiEvents.yaml`) |
| `parser-VMwareESXi.json` | The optional `VMwareESXi` function (from `Parsers/VMwareESXi.yaml`) |
| `analyticRules.json` | The analytic rules in `Analytic Rules/` |
| `huntingQueries.json` | The hunting queries in `Hunting Queries/` |
| `mainTemplate.json` | Everything above in one template: parser, rules and hunting queries |

## Rebuild after any change

Run this from the repo root after editing anything under `Parsers/`, `Analytic Rules/` or `Hunting Queries/`:

```bash
python3 tools/build_package.py Solutions/VMwareESXi
```

The script reads `build.yaml` in the solution folder for settings such as the main parser name.

## Deploy

Deploy with the Azure CLI. The `workspace` parameter is the Log Analytics workspace name:

```bash
# parser only
az deployment group create -g <sentinel-resource-group> --template-file Package/parser.json --parameters workspace=<workspace-name>

# everything (rules are created enabled unless you pass enableRules=false)
az deployment group create -g <sentinel-resource-group> --template-file Package/mainTemplate.json --parameters workspace=<workspace-name> enableRules=false
```

Use `enableRules=false` the first time so you can tune rule thresholds before they generate incidents. See `docs/DEPLOYMENT.md` Step 7.

## Check the deployment

- In the Azure portal, open the resource group and check **Deployments** for failures.
- In Microsoft Sentinel, check **Analytics** for the rule count and **Logs** for `ESXiEvents()`.
