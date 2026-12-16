<#
.SYNOPSIS
    Installs the Azure Connected Machine agent and connects an on-premises Windows Server to Azure Arc
    with a service principal. Suitable for GPO startup scripts, SCCM, Intune or a remote PowerShell loop.

.DESCRIPTION
    1. Downloads the agent MSI from Microsoft (or uses -MsiPath for offline installs).
    2. Installs it silently.
    3. Configures an optional proxy.
    4. Runs 'azcmagent connect' with the service principal and tags.
    5. Prints 'azcmagent show'.
    Skips the install and connect when the server is already connected.

.PARAMETER ServicePrincipalId
    App ID from Arc/New-ArcOnboardingServicePrincipal.sh.

.PARAMETER ServicePrincipalSecret
    Secret for the service principal. Pass it as a SecureString; do not hard-code it in a GPO script.

.EXAMPLE
    $secret = Read-Host -AsSecureString 'SP secret'
    .\Install-ArcAgent.ps1 -TenantId <tenant> -SubscriptionId <sub> -ResourceGroup rg-arc-servers `
        -Location southeastasia -ServicePrincipalId <appId> -ServicePrincipalSecret $secret `
        -Tags @{ Site = 'HK-DC1'; Environment = 'Production'; Owner = 'Infrastructure' }

.NOTES
    Part of ksl-microsoft-sentinel/Solutions/WindowsServerOnPrem. Run as Administrator.
    Run Invoke-ArcPreflight.ps1 first.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $TenantId,
    [Parameter(Mandatory)] [string] $SubscriptionId,
    [Parameter(Mandatory)] [string] $ResourceGroup,
    [Parameter(Mandatory)] [string] $Location,
    [Parameter(Mandatory)] [string] $ServicePrincipalId,
    [Parameter(Mandatory)] [securestring] $ServicePrincipalSecret,
    [hashtable] $Tags = @{},
    [string] $Proxy,
    [string] $MsiPath,
    [ValidateSet('AzureCloud', 'AzureUSGovernment', 'AzureChinaCloud')] [string] $Cloud = 'AzureCloud'
)

$ErrorActionPreference = 'Stop'
$azcmagent = "$env:ProgramW6432\AzureConnectedMachineAgent\azcmagent.exe"
$log = Join-Path $env:TEMP "arc-onboarding-$(Get-Date -Format yyyyMMdd-HHmmss).log"
Start-Transcript -Path $log | Out-Null

try {
    # Already connected? Nothing to do.
    if (Test-Path $azcmagent) {
        $status = & $azcmagent show --json 2>$null | ConvertFrom-Json -ErrorAction SilentlyContinue
        if ($status.status -eq 'Connected') {
            Write-Host "Already connected to Azure Arc as $($status.resourceName)." -ForegroundColor Green
            return
        }
    }

    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

    if (-not (Test-Path $azcmagent)) {
        if (-not $MsiPath) {
            $MsiPath = Join-Path $env:TEMP 'AzureConnectedMachineAgent.msi'
            Write-Host 'Downloading the Azure Connected Machine agent'
            $wc = New-Object System.Net.WebClient
            if ($Proxy) { $wc.Proxy = New-Object System.Net.WebProxy($Proxy, $true) }
            $wc.DownloadFile('https://aka.ms/AzureConnectedMachineAgent', $MsiPath)
        }
        Write-Host "Installing $MsiPath"
        $p = Start-Process msiexec.exe -ArgumentList @('/i', "`"$MsiPath`"", '/qn', '/l*v', "`"$env:TEMP\arc-agent-install.log`"") -Wait -PassThru
        if ($p.ExitCode -notin 0, 3010) { throw "Agent install failed with exit code $($p.ExitCode). See $env:TEMP\arc-agent-install.log" }
    }

    if ($Proxy) {
        Write-Host "Configuring proxy $Proxy"
        & $azcmagent config set proxy.url $Proxy | Out-Null
    }

    $plain = [Runtime.InteropServices.Marshal]::PtrToStringAuto(
        [Runtime.InteropServices.Marshal]::SecureStringToBSTR($ServicePrincipalSecret))
    $tagArg = ($Tags.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ','

    $connectArgs = @(
        'connect',
        '--service-principal-id', $ServicePrincipalId,
        '--service-principal-secret', $plain,
        '--tenant-id', $TenantId,
        '--subscription-id', $SubscriptionId,
        '--resource-group', $ResourceGroup,
        '--location', $Location,
        '--cloud', $Cloud,
        '--correlation-id', ([guid]::NewGuid().ToString())
    )
    if ($tagArg) { $connectArgs += @('--tags', $tagArg) }

    Write-Host 'Connecting to Azure Arc'
    & $azcmagent @connectArgs
    $code = $LASTEXITCODE
    $plain = $null
    if ($code -ne 0) { throw "azcmagent connect failed with exit code $code. Run 'azcmagent check --location $Location'." }

    & $azcmagent show
    Write-Host "Connected. Next: associate the DCRs (DCR/deploy-dcr.sh) or let the Azure Policy in Policy/ do it." -ForegroundColor Green
}
finally {
    Stop-Transcript | Out-Null
}
