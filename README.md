# ksl-microsoft-sentinel

Microsoft Sentinel content I build and use in real deployments: data connector setups, parsers, analytic rules, hunting queries and the infrastructure configs that sit between a log source and the workspace.

Each solution is self-contained and follows the folder layout of the official [Azure-Sentinel](https://github.com/Azure/Azure-Sentinel) repository, plus the deployment pieces that repository leaves out (forwarder configs, DCR templates, device-side scripts).

## Solutions

| Solution | Collection | Content | Guide |
| --- | --- | --- | --- |
| [VMware ESXi](Solutions/VMwareESXi) | Syslog via AMA | Parser, 15 analytic rules, 8 hunting queries, DCR templates, forwarder and ESXi scripts | [Deployment guide](Solutions/VMwareESXi/docs/DEPLOYMENT.md) |
| [Fortinet FortiGate](Solutions/FortinetFortiGate) | CEF via AMA | Parser, 11 analytic rules, 7 hunting queries, CEF DCR templates, forwarder with local archive, FortiGate CLI baseline | [Deployment guide](Solutions/FortinetFortiGate/docs/DEPLOYMENT.md) |
| [Windows Security Events](Solutions/WindowsSecurityEvents) | Windows Security Events via AMA (Azure Arc + XPath) | 3 analytic rules, 3 hunting queries, XPath DCR templates, AMA + DCR association template | [Deployment guide](Solutions/WindowsSecurityEvents/docs/DEPLOYMENT.md) |
| [Imperva Cloud WAF](Solutions/ImpervaCloudWAF) | CEF via AMA, Azure Blob CCF or push CCF (no AWS needed) | Parser over 4 ingestion paths, 12 analytic rules, 8 hunting queries, collector installer, CEF DCR, Blob CCF ARM template, push connector and Azure Function worker | [Deployment guide](Solutions/ImpervaCloudWAF/docs/DEPLOYMENT.md) |

## Layout of a solution

```
Solutions/<Name>/
├── README.md            overview and quick start
├── Data Connectors/     connector definition (instructions, sample queries, connectivity check)
├── Parsers/             KQL functions (YAML)
├── Analytic Rules/      scheduled rules (YAML, Azure-Sentinel format)
├── Hunting Queries/     hunting queries (YAML)
├── DCR/                 data collection rule ARM templates
├── Forwarder/           log forwarder or collector configuration
├── AzureBlob/, FunctionApp/  serverless collection (where a solution offers it)
├── Package/             ARM templates generated from the YAML, ready to deploy
├── Watchlists/          watchlist templates
└── docs/                deployment, detections, troubleshooting
```

## Deploying content

Every solution's `Package/mainTemplate.json` deploys its parser, rules and hunting queries in one step:

```bash
az deployment group create -g <sentinel-rg> \
  --template-file Solutions/<Name>/Package/mainTemplate.json \
  --parameters workspace=<workspace-name>
```

The YAML files are the source of truth. After editing them, rebuild the package:

```bash
pip install pyyaml
python3 tools/build_package.py Solutions/<Name>
```

## Disclaimer

Community content, provided as is. Test in a non-production workspace and validate detections against your own data before relying on them.

## Author

James Eduard, [jameseduard.com](https://www.jameseduard.com)
