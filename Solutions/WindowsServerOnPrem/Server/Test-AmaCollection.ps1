<#
.SYNOPSIS
    Checks, on an on-premises Windows Server, every local hop between Windows and Microsoft Sentinel.

.DESCRIPTION
    Read-only. Reports the Azure Arc agent status, the Azure Monitor Agent extension and process,
    whether AMA has downloaded a DCR configuration, which XPath queries it holds, and whether each
    XPath query matches local events. Run it when the server has Heartbeat but no SecurityEvent rows.

.EXAMPLE
    .\Test-AmaCollection.ps1

.NOTES
    Part of ksl-microsoft-sentinel/Solutions/WindowsServerOnPrem. Run as Administrator.
#>
[CmdletBinding()]
param()

function Section($t) { Write-Host "`n=== $t ===" -ForegroundColor Cyan }

Section 'Azure Arc (Connected Machine agent)'
$azcmagent = "$env:ProgramW6432\AzureConnectedMachineAgent\azcmagent.exe"
if (Test-Path $azcmagent) {
    $s = & $azcmagent show --json 2>$null | ConvertFrom-Json -ErrorAction SilentlyContinue
    if ($s) {
        '{0,-22} {1}' -f 'Status', $s.status
        '{0,-22} {1}' -f 'Resource', $s.resourceName
        '{0,-22} {1}' -f 'Resource group', $s.resourceGroup
        '{0,-22} {1}' -f 'Location', $s.location
        '{0,-22} {1}' -f 'Last heartbeat', $s.lastHeartbeat
    } else { & $azcmagent show }
} else { Write-Warning 'Azure Connected Machine agent not installed. Run Arc/Install-ArcAgent.ps1.' }

Section 'Azure Monitor Agent'
$ext = Get-ChildItem 'C:\Packages\Plugins' -Directory -ErrorAction SilentlyContinue | Where-Object Name -like '*AzureMonitorWindowsAgent*'
if ($ext) { "Extension: $($ext.Name)"; Get-ChildItem $ext.FullName -Directory | Select-Object -ExpandProperty Name | ForEach-Object { "  version $_" } }
else { Write-Warning 'AMA extension folder not found. Install AMA (DCR/deploy-dcr.sh or Azure Policy).' }
foreach ($p in 'MonAgentHost', 'MonAgentCore', 'MonAgentLauncher', 'MonAgentManager') {
    $proc = Get-Process $p -ErrorAction SilentlyContinue
    '{0,-18} {1}' -f $p, $(if ($proc) { 'running' } else { 'not running' })
}
$svc = Get-Service AzureMonitorAgent -ErrorAction SilentlyContinue
if ($svc) { '{0,-18} {1}' -f 'Service', $svc.Status }

Section 'DCR configuration downloaded by AMA'
$store = Get-ChildItem 'C:\WindowsAzure\Resources' -Directory -Filter 'AMADataStore.*' -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $store) { Write-Warning 'No AMADataStore folder: AMA has not received any DCR. Check the DCR association (DCR > Resources).'; return }
$chunks = Get-ChildItem (Join-Path $store.FullName 'mcs\configchunks') -Filter '*.json' -ErrorAction SilentlyContinue
if (-not $chunks) { Write-Warning 'configchunks is empty: no DCR associated, or AMA cannot reach the control endpoint.'; return }
"$($chunks.Count) config chunk(s), newest $((($chunks | Sort-Object LastWriteTime -Descending)[0]).LastWriteTime)"

$xpaths = foreach ($c in $chunks) {
    $raw = Get-Content $c.FullName -Raw
    [regex]::Matches($raw, '(Security|System|Application)![^"\]]+\]\]') | ForEach-Object { $_.Value }
}
$xpaths = $xpaths | Sort-Object -Unique
if (-not $xpaths) { Write-Warning 'No Windows event XPath queries found in the DCR config. Is the right DCR associated?' }

Section 'XPath queries and local matches'
foreach ($x in $xpaths) {
    $log, $filter = $x -split '!', 2
    $count = 0
    try { $count = (Get-WinEvent -LogName $log -FilterXPath $filter -MaxEvents 50 -ErrorAction Stop | Measure-Object).Count } catch { }
    '{0,-4} {1}' -f $(if ($count) { $count } else { '0' }), $x
}
Write-Host "`nA query with 0 local matches will never send data: check the audit policy (AuditPolicy/Get-AuditPolicyStatus.ps1)."

Section 'Connectivity'
if (Test-Path $azcmagent) { & $azcmagent check 2>&1 | Select-Object -Last 15 }
