"""Builds the ARM deployment package (Package/*.json) from the solution's YAML content.

Usage:  python3 tools/build_package.py Solutions/VMwareESXi
Run it after editing any file under Parsers/, Analytic Rules/ or Hunting Queries/.
"""
import json
import sys
from pathlib import Path

import yaml

SOL = Path(sys.argv[1])
# Optional per-solution settings in <solution>/build.yaml; defaults keep the ESXi build unchanged.
CFG = {"mainParser": "ESXiEvents", "title": "VMware ESXi for Microsoft Sentinel", "shortName": "ESXi",
       "groupByEntities": ["Host"]}
if (SOL / "build.yaml").exists():
    CFG.update(yaml.safe_load((SOL / "build.yaml").read_text(encoding="utf-8")) or {})

def iso(d):
    n, u = int(d[:-1]), d[-1]
    return {"m": f"PT{n}M", "h": f"PT{n}H", "d": f"P{n}D"}[u]


def check_parens(q, name):
    depth = 0
    in_str = None
    i = 0
    while i < len(q):
        c = q[i]
        if in_str:
            if c == in_str:
                if i + 1 < len(q) and q[i + 1] == in_str:  # doubled quote inside verbatim string
                    i += 2
                    continue
                in_str = None
        elif c in "\"'":
            in_str = c
        elif c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if depth < 0:
                raise SystemExit(f"{name}: unbalanced ')'")
        i += 1
    if depth or in_str:
        raise SystemExit(f"{name}: unbalanced parentheses or quotes")



RULES = []
for f in sorted((SOL / "Analytic Rules").glob("*.yaml")):
    d = yaml.safe_load(f.read_text(encoding="utf-8"))
    RULES.append({"id": d["id"], "name": d["name"], "description": d["description"].strip(), "severity": d["severity"],
                  "freq": d["queryFrequency"], "period": d["queryPeriod"], "tactics": d["tactics"],
                  "techniques": d.get("relevantTechniques", []), "query": d["query"].rstrip(),
                  "entities": d.get("entityMappings", [])})
HUNTING = []
for f in sorted((SOL / "Hunting Queries").glob("*.yaml")):
    d = yaml.safe_load(f.read_text(encoding="utf-8"))
    HUNTING.append({"id": d["id"], "name": d["name"], "description": d["description"].strip(), "tactics": d["tactics"],
                    "techniques": d.get("relevantTechniques", []), "query": d["query"].rstrip()})
for item in RULES + HUNTING:
    check_parens(item["query"], item["name"])

# ---- ARM package --------------------------------------------------------
def parser_resource(path):
    d = yaml.safe_load(path.read_text(encoding="utf-8"))
    check_parens(d["FunctionQuery"], d["FunctionName"])
    params = ",".join(f"{p['Name']}:{p['Type']} = {p['Default']}" for p in d.get("FunctionParams", []))
    props = {
        "category": "Microsoft Sentinel Parser",
        "displayName": d["Function"]["Title"],
        "query": d["FunctionQuery"],
        "functionAlias": d["FunctionAlias"],
        "version": 2,
    }
    if params:
        props["functionParameters"] = params
    return d["FunctionName"], {
        "type": "Microsoft.OperationalInsights/workspaces/savedSearches",
        "apiVersion": "2022-10-01",
        "name": f"[concat(parameters('workspace'), '/{d['FunctionName']}')]",
        "properties": props,
    }


PARSERS = dict(parser_resource(f) for f in sorted((SOL / "Parsers").glob("*.yaml")))
MAIN_PARSER = CFG["mainParser"]  # the parser the rules and hunting queries depend on
parser_res = PARSERS[MAIN_PARSER]
parser_id = f"[resourceId('Microsoft.OperationalInsights/workspaces/savedSearches', parameters('workspace'), '{MAIN_PARSER}')]"

ws_param = {
    "workspace": {"type": "string", "metadata": {"description": "Name of the Microsoft Sentinel Log Analytics workspace."}},
}


def rule_res(r, depends):
    techniques = sorted({t.split(".")[0] for t in r["techniques"]})
    res = {
        "type": "Microsoft.OperationalInsights/workspaces/providers/alertRules",
        "apiVersion": "2023-02-01",
        "name": f"[concat(parameters('workspace'), '/Microsoft.SecurityInsights/', '{r['id']}')]",
        "kind": "Scheduled",
        "properties": {
            "displayName": r["name"],
            "description": r["description"],
            "severity": r["severity"],
            "enabled": "[parameters('enableRules')]",
            "query": r["query"],
            "queryFrequency": iso(r["freq"]),
            "queryPeriod": iso(r["period"]),
            "triggerOperator": "GreaterThan",
            "triggerThreshold": 0,
            "suppressionDuration": "PT1H",
            "suppressionEnabled": False,
            "tactics": r["tactics"],
            "techniques": techniques,
            "entityMappings": r["entities"],
            "incidentConfiguration": {
                "createIncident": True,
                "groupingConfiguration": {
                    "enabled": True,
                    "reopenClosedIncident": False,
                    "lookbackDuration": "PT5H",
                    "matchingMethod": "Selected",
                    "groupByEntities": CFG["groupByEntities"],
                    "groupByAlertDetails": [],
                    "groupByCustomDetails": [],
                },
            },
            "eventGroupingSettings": {"aggregationKind": "SingleAlert"},
        },
    }
    if depends:
        res["dependsOn"] = [parser_id]
    return res


def hunt_res(h, depends):
    techniques = sorted({t.split(".")[0] for t in h["techniques"]})
    res = {
        "type": "Microsoft.OperationalInsights/workspaces/savedSearches",
        "apiVersion": "2022-10-01",
        "name": f"[concat(parameters('workspace'), '/{h['id']}')]",
        "properties": {
            "category": "Hunting Queries",
            "displayName": h["name"],
            "query": h["query"],
            "version": 2,
            "tags": [
                {"name": "description", "value": h["description"]},
                {"name": "tactics", "value": ",".join(h["tactics"])},
                {"name": "techniques", "value": ",".join(techniques)},
            ],
        },
    }
    if depends:
        res["dependsOn"] = [parser_id]
    return res


def template(resources, extra_params=None, description=""):
    p = dict(ws_param)
    if extra_params:
        p.update(extra_params)
    return {
        "$schema": "https://schema.management.azure.com/schemas/2019-04-01/deploymentTemplate.json#",
        "contentVersion": "1.0.0.0",
        "metadata": {"description": description},
        "parameters": p,
        "resources": resources,
    }


enable = {"enableRules": {"type": "bool", "defaultValue": True,
                          "metadata": {"description": "Create the analytic rules enabled. Set false to review them before switching on."}}}

pkg = SOL / "Package"
pkg.mkdir(exist_ok=True)
files = {
    "mainTemplate.json": template([parser_res] + [rule_res(r, True) for r in RULES] + [hunt_res(h, True) for h in HUNTING], enable,
                                  f"{CFG['title']}: {MAIN_PARSER} parser, analytic rules and hunting queries."),
    "parser.json": template([parser_res], None, f"{MAIN_PARSER} parser (KQL function) used by the rules and hunting queries."),
    "analyticRules.json": template([rule_res(r, False) for r in RULES], enable, f"{CFG['shortName']} analytic rules. Deploy parser.json first."),
    "huntingQueries.json": template([hunt_res(h, False) for h in HUNTING], None, f"{CFG['shortName']} hunting queries. Deploy parser.json first."),
}
for fname, res in PARSERS.items():
    if fname != MAIN_PARSER:
        files[f"parser-{fname}.json"] = template([res], None, f"{fname} parser (KQL function). Optional.")
for name, t in files.items():
    (pkg / name).write_text(json.dumps(t, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")

print(f"{len(RULES)} rules, {len(HUNTING)} hunting queries, {len(files)} ARM templates")
