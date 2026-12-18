param(
    [string]$Destination = "$env:USERPROFILE\.nordvpn\configs",
    [switch]$Force
)

$ZipUrl = "https://downloads.nordcdn.com/configs/archives/servers/ovpn.zip"
$tempRoot = if ($env:TEMP) { $env:TEMP } else { [System.IO.Path]::GetTempPath() }
$ZipPath = Join-Path $tempRoot "nord-configs.zip"
$ExtractPath = Join-Path $tempRoot "nord-configs"
$Countries = @(
    "us", "de", "nl", "uk", "ch", "se", "no", "fr", "jp",
    "ca", "au", "in", "kr", "sg", "br", "za", "it", "es", "hk", "nz"
)

function Add-BlockOutsideDns {
    param([string]$Content, [string]$SourceName)

    if ($Content -match '(?m)^block-outside-dns\s*$') {
        return $Content
    }

    $pattern = '(?m)^auth-user-pass\s*$'
    if (-not ($Content -match $pattern)) {
        throw "auth-user-pass line not found in $SourceName"
    }

    return [regex]::Replace($Content, $pattern, "auth-user-pass`nblock-outside-dns", 1)
}

Write-Host "[1/6] Creating destination folder..." -ForegroundColor Cyan
if (-not (Test-Path -LiteralPath $Destination)) {
    $null = New-Item -ItemType Directory -Path $Destination -Force
}

try {
    Write-Host "[2/6] Downloading current NordVPN config archive..." -ForegroundColor Cyan
    try {
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest -Uri $ZipUrl -OutFile $ZipPath -UseBasicParsing -ErrorAction Stop | Out-Null
    } catch {
        Write-Host "  Invoke-WebRequest failed, trying curl..." -ForegroundColor Yellow
        $curlCommand = Get-Command curl.exe, curl -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $curlCommand) {
            throw "Failed to download with Invoke-WebRequest, and no curl executable is available"
        }
        & $curlCommand.Source -L --fail -o $ZipPath $ZipUrl 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to download with both Invoke-WebRequest and curl"
        }
    }

    Write-Host "[3/6] Extracting archive..." -ForegroundColor Cyan
    if (Test-Path -LiteralPath $ExtractPath) {
        Remove-Item -Path $ExtractPath -Recurse -Force
    }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::ExtractToDirectory($ZipPath, $ExtractPath)

    Write-Host "[4/6] Selecting one current OpenVPN 2.6 config per country/protocol..." -ForegroundColor Cyan
    $selected = @()
    foreach ($country in $Countries) {
        foreach ($protocol in @('udp', 'tcp')) {
            $folder = Join-Path $ExtractPath "ovpn_$protocol"
            $suffix = ".$($protocol)_2.6.ovpn"
            $candidate = Get-ChildItem -Path $folder -Filter "*.ovpn" -File -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -like "$country*" -and $_.Name.EndsWith($suffix) } |
                Sort-Object Name |
                Select-Object -First 1

            if (-not $candidate) {
                throw "No current $protocol OpenVPN 2.6 config found for country '$country'"
            }

            $canonicalSuffix = if ($protocol -eq 'tcp') { '-tcp' } else { '' }
            $selected += [pscustomobject]@{
                Source = $candidate.FullName
                SourceName = $candidate.Name
                DestinationName = "$country$canonicalSuffix.ovpn"
            }
        }
    }

    if ($selected.Count -ne 40) {
        throw "Expected 40 canonical configs, selected $($selected.Count)"
    }

    Write-Host "[5/6] Writing canonical config names with block-outside-dns..." -ForegroundColor Cyan
    $written = 0
    $skipped = 0
    foreach ($item in $selected) {
        $destFile = Join-Path $Destination $item.DestinationName
        if ((Test-Path -LiteralPath $destFile) -and -not $Force) {
            $skipped++
            continue
        }

        $content = Get-Content -Path $item.Source -Raw
        $content = Add-BlockOutsideDns -Content $content -SourceName $item.SourceName
        $utf8NoBom = New-Object System.Text.UTF8Encoding -ArgumentList $false
        [System.IO.File]::WriteAllText($destFile, $content, $utf8NoBom)
        $written++
    }

    Write-Host "[6/6] Done" -ForegroundColor Cyan
    Write-Host "Wrote $written config(s); skipped $skipped existing config(s). Destination: $Destination" -ForegroundColor Green
    if ($skipped -gt 0) {
        Write-Host "Use -Force to refresh existing configs." -ForegroundColor Yellow
    }
} finally {
    if ($ZipPath) { Remove-Item -Path $ZipPath -Force -ErrorAction SilentlyContinue }
    if ($ExtractPath) { Remove-Item -Path $ExtractPath -Recurse -Force -ErrorAction SilentlyContinue }
}
