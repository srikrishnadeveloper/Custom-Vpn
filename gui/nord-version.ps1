$script:version = "2.0.0"
$script:releaseDate = "2026-12-18"

function Get-Version {
    $info = @{
        version     = $script:version
        releaseDate = $script:releaseDate
        name        = "NordVPN Auto-Connect"
    }
    return $info | ConvertTo-Json
}

function Compare-Versions {
    param([string]$v1, [string]$v2)
    $parts1 = $v1 -split '\.'
    $parts2 = $v2 -split '\.'
    for ($i = 0; $i -lt [Math]::Max($parts1.Length, $parts2.Length); $i++) {
        $p1 = if ($i -lt $parts1.Length) { [int]$parts1[$i] } else { 0 }
        $p2 = if ($i -lt $parts2.Length) { [int]$parts2[$i] } else { 0 }
        if ($p1 -gt $p2) { return 1 }
        if ($p1 -lt $p2) { return -1 }
    }
    return 0
}

function Check-Update {
    $remoteUrl = "https://raw.githubusercontent.com/srikrishnadeveloper/Custom-Vpn/main/gui/nord-version.ps1"
    try {
        $remoteContent = (Invoke-WebRequest -Uri $remoteUrl -UseBasicParsing -TimeoutSec 10).Content
        $remoteVersion = $null
        $remoteReleaseDate = $null
        if ($remoteContent -match '(?m)^\$script:version\s*=\s*["'']([^"'']+)["'']') { $remoteVersion = $Matches[1] }
        if ($remoteContent -match '(?m)^\$script:releaseDate\s*=\s*["'']([^"'']+)["'']') { $remoteReleaseDate = $Matches[1] }
        if (-not $remoteVersion) {
            Write-Host "Unable to check"
            return
        }
        $comparison = Compare-Versions $remoteVersion $script:version
        if ($comparison -gt 0) {
            Write-Host "Update available: $remoteVersion (released $remoteReleaseDate)"
            Write-Host "Current version: $script:version"
            Write-Host "Update the whole repository rather than only this version file."
            Write-Host "Repository: https://github.com/srikrishnadeveloper/Custom-Vpn" -ForegroundColor Cyan
        } elseif ($comparison -eq 0) {
            Write-Host "You are up to date (version $script:version)"
        } else {
            Write-Host "Local version ($script:version) is newer than remote ($remoteVersion)"
        }
    } catch {
        Write-Host "Unable to check"
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    Check-Update
}
