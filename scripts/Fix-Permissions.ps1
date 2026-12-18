param([switch]$Fix)

$script:exitCode = 0
$script:isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

function Write-Result {
    param([string]$Check, [bool]$Pass, [string]$Message)
    $symbol = if ($Pass) { "PASS" } else { "FAIL" }
    $color = if ($Pass) { "Green" } else { "Red" }
    Write-Host ("{0,-10} {1,-40} {2}" -f $symbol, $Check, $Message) -ForegroundColor $color
    if (-not $Pass) { $script:exitCode = 1 }
}

function Test-Admin {
    if (-not $script:isAdmin) {
        Write-Result "admin" $false "Not running as administrator"
        if ($Fix) {
            $choice = Read-Host "Restart as administrator? (Y/N)"
            if ($choice -eq 'Y') {
                Start-Process powershell -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" $(if($Fix){'-Fix'}else{''})"
                exit
            }
        }
    } else {
        Write-Result "admin" $true "Running as administrator"
    }
}

function Test-NordVpnDir {
    $path = "$env:USERPROFILE\.nordvpn"
    if (Test-Path $path) {
        Write-Result ".nordvpn dir" $true $path
    } else {
        Write-Result ".nordvpn dir" $false "Missing: $path"
        if ($Fix) { New-Item -ItemType Directory -Path $path -Force | Out-Null }
    }
}

function Test-EssentialFiles {
    $files = @(
        "$env:USERPROFILE\.nordvpn\nord.ps1",
        "$env:USERPROFILE\.nordvpn\auth.txt",
        "$env:USERPROFILE\.nordvpn\scripts\target-network.ps1",
        "$env:USERPROFILE\.nordvpn\scripts\Register-Tasks.ps1",
        "$env:USERPROFILE\.nordvpn\target-ssid.txt",
        "$env:USERPROFILE\.nordvpn\scripts\on-network-connect.cmd",
        "$env:USERPROFILE\.nordvpn\scripts\on-network-disconnect.cmd",
        "$env:USERPROFILE\.nordvpn\scripts\on-wifi-connect.cmd",
        "$env:USERPROFILE\.nordvpn\scripts\on-wifi-disconnect.cmd",
        "$env:USERPROFILE\.nordvpn\scripts\watchdog.cmd"
    )
    $ovpnFiles = Get-ChildItem "$env:USERPROFILE\.nordvpn\configs\*.ovpn" -ErrorAction SilentlyContinue
    if ($ovpnFiles.Count -eq 40) {
        Write-Result "configs/*.ovpn" $true "40 canonical .ovpn files found"
    } elseif ($ovpnFiles.Count -eq 0) {
        Write-Result "configs/*.ovpn" $false "No .ovpn files found in configs\"
    } else {
        Write-Result "configs/*.ovpn" $false "Only $($ovpnFiles.Count)/40 canonical .ovpn files found"
    }

    foreach ($f in $files) {
        $name = $f.Replace("$env:USERPROFILE\.nordvpn\", "")
        if (Test-Path $f) {
            if ($name -eq "auth.txt") {
                $content = Get-Content $f -Raw -ErrorAction SilentlyContinue
                if ($content -and $content -notmatch "YOUR_NORDVPN_USERNAME|placeholder_username") {
                    Write-Result $name $true "Exists with real credentials"
                } else {
                    Write-Result $name $false "Exists but has placeholder credentials"
                }
            } else {
                Write-Result $name $true "Exists"
            }
        } else {
            Write-Result $name $false "Missing: $f"
        }
    }
}

function Test-AuthTxtCredentials {
    $path = "$env:USERPROFILE\.nordvpn\auth.txt"
    if (Test-Path $path) {
        $content = Get-Content $path -Raw -ErrorAction SilentlyContinue
        if ($content -match "YOUR_NORDVPN_USERNAME|placeholder_username") {
            Write-Result "auth.txt creds" $false "Contains placeholder credentials"
        } elseif ([string]::IsNullOrWhiteSpace($content)) {
            Write-Result "auth.txt creds" $false "File is empty"
        } else {
            $lines = @($content -split "`r?`n" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
            if ($lines.Count -ge 2) {
                Write-Result "auth.txt creds" $true "Two non-empty credential lines present"
            } else {
                Write-Result "auth.txt creds" $false "Expected username and password on separate lines"
            }
        }
    } else {
        Write-Result "auth.txt creds" $false "File not found"
    }
}

function Test-OpenVpnBinary {
    $paths = @(
        "C:\Program Files\OpenVPN\bin\openvpn.exe",
        "C:\Program Files (x86)\OpenVPN\bin\openvpn.exe",
        "C:\Program Files\OpenVPN Connect\openvpn.exe",
        "$env:USERPROFILE\AppData\Local\OpenVPN\bin\openvpn.exe"
    )
    foreach ($path in $paths) {
        if (Test-Path $path) {
            Write-Result "OpenVPN binary" $true $path
            return
        }
    }
    $pathCommand = Get-Command openvpn.exe -ErrorAction SilentlyContinue
    if ($pathCommand) {
        Write-Result "OpenVPN binary" $true $pathCommand.Source
    } else {
        Write-Result "OpenVPN binary" $false "openvpn.exe not found in standard locations or PATH"
    }
}

function Test-NordCmd {
    $path = "C:\Windows\nord.cmd"
    if (Test-Path $path) {
        Write-Result "C:\Windows\nord.cmd" $true "Exists"
    } else {
        Write-Result "C:\Windows\nord.cmd" $false "Missing: $path"
        if ($Fix -and $script:isAdmin) {
            $canonical = "$env:USERPROFILE\.nordvpn\scripts\nord.cmd"
            if (Test-Path $canonical) {
                Copy-Item -LiteralPath $canonical -Destination $path -Force
                Write-Result "C:\Windows\nord.cmd" $true "Copied canonical wrapper by -Fix"
            } else {
                Write-Result "C:\Windows\nord.cmd" $false "Canonical wrapper missing; rerun install.ps1"
            }
        }
    }
}

function Test-ScheduledTasks {
    $tasks = @(
        "NordVPN-Ethernet-Connect",
        "NordVPN-WiFi-Connect",
        "NordVPN-Ethernet-Disconnect",
        "NordVPN-WiFi-Disconnect",
        "NordVPN-Watchdog"
    )

    $missingBeforeRepair = @()
    foreach ($task in $tasks) {
        if (-not (Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue)) {
            $missingBeforeRepair += $task
        }
    }

    if ($Fix -and $missingBeforeRepair.Count -gt 0) {
        $registerScript = "$env:USERPROFILE\.nordvpn\scripts\Register-Tasks.ps1"
        if (Test-Path -LiteralPath $registerScript) {
            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $registerScript | Out-Null
            if ($LASTEXITCODE -ne 0) {
                Write-Result "task repair" $false "Register-Tasks.ps1 exited with code $LASTEXITCODE"
            }
        } else {
            Write-Result "task repair" $false "Register-Tasks.ps1 missing; rerun install.ps1"
        }
    }

    foreach ($task in $tasks) {
        $t = Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue
        if ($t) {
            $state = $t.State
            if ($state -eq "Ready" -or $state -eq "Running") {
                Write-Result $task $true "Enabled ($state)"
            } else {
                Write-Result $task $false "Disabled ($state)"
                if ($Fix) {
                    Enable-ScheduledTask -TaskName $task | Out-Null
                    $afterEnable = Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue
                    if ($afterEnable -and $afterEnable.State -ne 'Disabled') {
                        Write-Result $task $true "Enabled by -Fix"
                    }
                }
            }
        } else {
            Write-Result $task $false "Task not found"
        }
    }
}

function Test-EventServices {
    $lanes = @(
        @{ Service = 'dot3svc'; Label = 'Wired AutoConfig fast lane' },
        @{ Service = 'wlansvc'; Label = 'WLAN AutoConfig fast lane' }
    )
    foreach ($lane in $lanes) {
        $service = Get-Service -Name $lane.Service -ErrorAction SilentlyContinue
        if (-not $service) {
            Write-Result $lane.Label $true "Service not present; NetworkProfile fallback and watchdog still apply"
        } elseif ($service.Status -eq 'Running') {
            Write-Result $lane.Label $true "$($lane.Service) is running"
        } else {
            Write-Result $lane.Label $false "$($lane.Service) is $($service.Status); fast events unavailable until started"
            if ($Fix -and $script:isAdmin) {
                try {
                    Start-Service -Name $lane.Service -ErrorAction Stop
                    Write-Result $lane.Label $true "$($lane.Service) started by -Fix"
                } catch {
                    Write-Result $lane.Label $false "Could not start $($lane.Service): $_"
                }
            }
        }
    }
}

function Test-IPv6Disabled {
    $adapters = Get-NetAdapterBinding -ComponentID ms_tcpip6 -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^(Ethernet|Wi-?Fi)' }
    if (-not $adapters) {
        Write-Result "IPv6 disabled" $false "No Ethernet/WiFi adapters found to inspect"
        return
    }
    $failCount = 0
    foreach ($adapter in $adapters) {
        if ($adapter.Enabled -eq $true) {
            Write-Result "IPv6: $($adapter.Name)" $false "IPv6 is ENABLED"
            $failCount++
            if ($Fix -and $script:isAdmin) {
                try {
                    Disable-NetAdapterBinding -Name $adapter.Name -ComponentID ms_tcpip6 -Confirm:$false -ErrorAction Stop | Out-Null
                    $afterDisable = Get-NetAdapterBinding -Name $adapter.Name -ComponentID ms_tcpip6 -ErrorAction SilentlyContinue
                    if ($afterDisable -and -not $afterDisable.Enabled) {
                        Write-Result "IPv6: $($adapter.Name)" $true "Disabled by -Fix"
                    } else {
                        Write-Result "IPv6: $($adapter.Name)" $false "-Fix did not leave IPv6 disabled"
                    }
                } catch {
                    Write-Result "IPv6: $($adapter.Name)" $false "-Fix failed: $_"
                }
            }
        }
    }
    if ($failCount -eq 0) {
        Write-Result "IPv6 disabled" $true "All adapters have IPv6 disabled"
    }
}

function Start-HealthCheck {
    Write-Host "`nNordVPN Auto-Connect - Permission Check`n" -ForegroundColor Cyan
    Test-Admin
    Test-NordVpnDir
    Test-EssentialFiles
    Test-AuthTxtCredentials
    Test-OpenVpnBinary
    if ($script:isAdmin) { Test-NordCmd }
    Test-ScheduledTasks
    Test-EventServices
    Test-IPv6Disabled
    Write-Host ""
    if ($script:exitCode -eq 0) {
        Write-Host "All checks PASSED" -ForegroundColor Green
    } else {
        Write-Host "Some checks FAILED - run with -Fix to attempt repairs" -ForegroundColor Yellow
    }
    exit $script:exitCode
}

Start-HealthCheck
