param(
    [string]$Action = "status",
    [switch]$TCP,
    [int]$Timeout = 45,
    [switch]$JSON
)

$installedBackend = "$env:USERPROFILE\.nordvpn\nord.ps1"
$repoBackend = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts\nord.ps1'
$backend = $null

foreach ($candidate in @($installedBackend, $repoBackend)) {
    if (Test-Path -LiteralPath $candidate) {
        $backend = $candidate
        break
    }
}

if (-not $backend) {
    Write-Error 'Canonical nord.ps1 was not found in the installation or repository.'
    exit 1
}

$invokeArgs = @{
    Action = $Action
    Timeout = $Timeout
}
if ($TCP) { $invokeArgs.TCP = $true }
if ($JSON) { $invokeArgs.JSON = $true }

& $backend @invokeArgs
