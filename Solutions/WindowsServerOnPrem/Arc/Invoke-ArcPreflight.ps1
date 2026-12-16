<#
.SYNOPSIS
    Pre-flight check for onboarding an on-premises Windows Server to Azure Arc and the Azure Monitor Agent.

.DESCRIPTION
    Read-only. Checks OS version, PowerShell and .NET, TLS 1.2, outbound HTTPS to the Azure Arc and
    Azure Monitor endpoints (directly or through a proxy), time skew, an existing Arc agent, and the
    retired Log Analytics agent (MMA) that would cause duplicate data.

.PARAMETER Region
    Azure region the Arc machines and DCRs will use, e.g. southeastasia.

.PARAMETER Proxy
    Optional proxy URL, e.g. http://proxy.contoso.local:8080.

.EXAMPLE
    .\Invoke-ArcPreflight.ps1 -Region southeastasia
    .\Invoke-ArcPreflight.ps1 -Region eastasia -Proxy http://proxy.contoso.local:8080

.NOTES
    Part of ksl-microsoft-sentinel/Solutions/WindowsServerOnPrem. Run as Administrator.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Region,
    [string] $Proxy
)

$ErrorActionPreference = 'Stop'
$results = [System.Collections.Generic.List[object]]::new()
function Add-Result($Check, $Status, $Detail) {
    $results.Add([pscustomobject]@{ Check = $Check; Status = $Status; Detail = $Detail })
}

# --- Operating system ------------------------------------------------------
$os = Get-CimInstance Win32_OperatingSystem
$build = [int]$os.BuildNumber
if ($build -ge 9600) { Add-Result 'Operating system' 'PASS' "$($os.Caption) (build $build)" }
else { Add-Result 'Operating system' 'FAIL' "$($os.Caption) (build $build). Windows Server 2012 R2 or later is required." }

# --- Administrator ---------------------------------------------------------
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
Add-Result 'Running as Administrator' ($(if ($isAdmin) { 'PASS' } else { 'FAIL' })) 'Onboarding needs local administrator rights'

# --- PowerShell / .NET -----------------------------------------------------
Add-Result 'PowerShell version' ($(if ($PSVersionTable.PSVersion.Major -ge 4) { 'PASS' } else { 'FAIL' })) $PSVersionTable.PSVersion.ToString()
$net = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full' -ErrorAction SilentlyContinue).Release
Add-Result '.NET Framework 4.6+' ($(if ($net -ge 393295) { 'PASS' } else { 'WARN' })) "Release key: $net"

# --- TLS 1.2 ---------------------------------------------------------------
$tlsKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\SecurityProviders\SCHANNEL\Protocols\TLS 1.2\Client'
$tlsDisabled = (Get-ItemProperty $tlsKey -ErrorAction SilentlyContinue).Enabled -eq 0
Add-Result 'TLS 1.2 client' ($(if ($tlsDisabled) { 'FAIL' } else { 'PASS' })) ($(if ($tlsDisabled) { 'Explicitly disabled in SCHANNEL' } else { 'Not disabled' }))

# --- Time skew -------------------------------------------------------------
try {
    $w32 = w32tm /stripchart /computer:time.windows.com /samples:1 /dataonly 2>$null | Select-Object -Last 1
    Add-Result 'Time sync' 'INFO' "time.windows.com offset: $w32 (keep skew under 5 minutes)"
} catch { Add-Result 'Time sync' 'WARN' 'Could not query time.windows.com; check NTP' }

# --- Endpoints -------------------------------------------------------------
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$endpoints = @(
    'https://aka.ms',
    'https://download.microsoft.com',
    'https://login.microsoftonline.com',
    'https://login.windows.net',
    'https://management.azure.com',
    "https://gbl.his.arc.azure.com",
    "https://$Region.his.arc.azure.com",
    "https://agentserviceapi.guestconfiguration.azure.com",
    "https://$Region-gas.guestconfiguration.azure.com",
    'https://global.handler.control.monitor.azure.com',
    "https://$Region.handler.control.monitor.azure.com",
    'https://pas.windows.net'
)
foreach ($url in $endpoints) {
    try {
        $req = [System.Net.WebRequest]::Create($url)
        $req.Timeout = 10000
        $req.Method = 'HEAD'
        if ($Proxy) { $req.Proxy = New-Object System.Net.WebProxy($Proxy, $true) }
        try { $resp = $req.GetResponse(); $resp.Close(); Add-Result "HTTPS $url" 'PASS' 'Reachable' }
        catch [System.Net.WebException] {
            if ($_.Exception.Response) { Add-Result "HTTPS $url" 'PASS' "Reachable (HTTP $([int]$_.Exception.Response.StatusCode))" }
            else { Add-Result "HTTPS $url" 'FAIL' $_.Exception.Message }
        }
    } catch { Add-Result "HTTPS $url" 'FAIL' $_.Exception.Message }
}
Add-Result 'Workspace endpoints' 'INFO' 'AMA also needs <workspace-id>.ods.opinsights.azure.com; azcmagent check covers it after onboarding'

# --- Existing agents -------------------------------------------------------
$arc = Get-Service himds -ErrorAction SilentlyContinue
if ($arc) { Add-Result 'Azure Connected Machine agent' 'INFO' "Already installed (himds: $($arc.Status)). Run 'azcmagent show'." }
else { Add-Result 'Azure Connected Machine agent' 'INFO' 'Not installed yet' }

$mma = Get-Service HealthService -ErrorAction SilentlyContinue
if ($mma) { Add-Result 'Legacy Log Analytics agent (MMA)' 'WARN' 'Installed. Remove it after AMA is confirmed, or events are ingested twice.' }
else { Add-Result 'Legacy Log Analytics agent (MMA)' 'PASS' 'Not installed' }

$azureVm = $false
try {
    $imds = Invoke-RestMethod -Headers @{Metadata = 'true' } -Uri 'http://169.254.169.254/metadata/instance?api-version=2021-02-01' -TimeoutSec 2
    if ($imds) { $azureVm = $true }
} catch { }
Add-Result 'Not an Azure VM' ($(if ($azureVm) { 'FAIL' } else { 'PASS' })) ($(if ($azureVm) { 'Azure VMs use the VM extension, not Azure Arc' } else { 'No Azure IMDS response' }))

$results | Format-Table -AutoSize -Wrap
$fail = ($results | Where-Object Status -eq 'FAIL').Count
if ($fail) { Write-Warning "$fail check(s) failed. Fix them before onboarding."; exit 1 }
Write-Host 'Pre-flight passed. Continue with Install-ArcAgent.ps1.' -ForegroundColor Green
