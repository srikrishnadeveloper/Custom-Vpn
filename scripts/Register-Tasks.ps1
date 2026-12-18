param(
    [switch]$Disable
)

$username = if ($env:USERDOMAIN -and $env:USERNAME) { "$env:USERDOMAIN\$env:USERNAME" } else { $env:USERNAME }
$usernameXml = [System.Security.SecurityElement]::Escape($username)
$tasks = @(
    @{Name='NordVPN-Ethernet-Connect'; Cmd='on-network-connect.cmd'}
    @{Name='NordVPN-WiFi-Connect'; Cmd='on-wifi-connect.cmd'}
    @{Name='NordVPN-Ethernet-Disconnect'; Cmd='on-network-disconnect.cmd'}
    @{Name='NordVPN-WiFi-Disconnect'; Cmd='on-wifi-disconnect.cmd'}
    @{Name='NordVPN-Watchdog'; Cmd='watchdog.cmd'}
)

function Disable-AllTasks {
    Write-Host "Disabling all NordVPN tasks..." -ForegroundColor Yellow
    $disableFailures = @()
    foreach ($t in $tasks) {
        $taskName = $t.Name
        $taskPath = "\$taskName"
        schtasks /query /tn $taskPath >$null 2>&1
        if ($LASTEXITCODE -eq 0) {
            schtasks /change /tn $taskPath /disable >$null 2>&1
            if ($LASTEXITCODE -eq 0) {
                Write-Host "  Disabled: $taskName" -ForegroundColor Gray
            } else {
                Write-Host "  FAILED: $taskName" -ForegroundColor Red
                $disableFailures += $taskName
            }
        } else {
            Write-Host "  Not found: $taskName" -ForegroundColor DarkGray
        }
    }
    if ($disableFailures.Count -gt 0) {
        Write-Host "FAILED: could not disable $($disableFailures.Count) task(s)." -ForegroundColor Red
        return 1
    }
    Write-Host "All tasks disabled." -ForegroundColor Green
    return 0
}

if ($Disable) {
    $disableExitCode = Disable-AllTasks | Select-Object -Last 1
    exit ([int]$disableExitCode)
}

Write-Host "Registering NordVPN Task Scheduler tasks..." -ForegroundColor Cyan

$ethernetConnectXml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.4" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo>
    <Description>Connects NordVPN when Ethernet network connects</Description>
  </RegistrationInfo>
  <Triggers>
    <BootTrigger>
      <Enabled>true</Enabled>
      <Delay>PT30S</Delay>
    </BootTrigger>
    <SessionStateChangeTrigger>
      <Enabled>true</Enabled>
      <UserId>$usernameXml</UserId>
      <StateChange>SessionUnlock</StateChange>
    </SessionStateChangeTrigger>
    <LogonTrigger>
      <Enabled>true</Enabled>
      <UserId>$usernameXml</UserId>
      <Delay>PT15S</Delay>
    </LogonTrigger>
    <EventTrigger>
      <Enabled>true</Enabled>
      <Subscription>&lt;QueryList&gt;&lt;Query Id="0" Path="Microsoft-Windows-Wired-AutoConfig/Operational"&gt;&lt;Select Path="Microsoft-Windows-Wired-AutoConfig/Operational"&gt;*[System[Provider[@Name='Microsoft-Windows-Wired-AutoConfig'] and EventID=15501]]&lt;/Select&gt;&lt;/Query&gt;&lt;/QueryList&gt;</Subscription>
    </EventTrigger>
    <EventTrigger>
      <Enabled>true</Enabled>
      <Subscription>&lt;QueryList&gt;&lt;Query Id="0" Path="Microsoft-Windows-NetworkProfile/Operational"&gt;&lt;Select Path="Microsoft-Windows-NetworkProfile/Operational"&gt;*[System[Provider[@Name='Microsoft-Windows-NetworkProfile'] and EventID=10000]]&lt;/Select&gt;&lt;/Query&gt;&lt;/QueryList&gt;</Subscription>
    </EventTrigger>
  </Triggers>
  <Principals>
    <Principal id="Author">
      <UserId>$usernameXml</UserId>
      <LogonType>InteractiveToken</LogonType>
      <RunLevel>HighestAvailable</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <Enabled>true</Enabled>
    <AllowStartOnDemand>true</AllowStartOnDemand>
    <StartWhenAvailable>true</StartWhenAvailable>
    <MultipleInstancesPolicy>Parallel</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <ExecutionTimeLimit>PT0S</ExecutionTimeLimit>
    <Priority>7</Priority>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>cmd.exe</Command>
      <Arguments>/c "%USERPROFILE%\.nordvpn\scripts\on-network-connect.cmd"</Arguments>
    </Exec>
  </Actions>
</Task>
"@

$wifiConnectXml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.4" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo>
    <Description>Connects NordVPN when WiFi network connects</Description>
  </RegistrationInfo>
  <Triggers>
    <BootTrigger>
      <Enabled>true</Enabled>
      <Delay>PT30S</Delay>
    </BootTrigger>
    <SessionStateChangeTrigger>
      <Enabled>true</Enabled>
      <UserId>$usernameXml</UserId>
      <StateChange>SessionUnlock</StateChange>
    </SessionStateChangeTrigger>
    <LogonTrigger>
      <Enabled>true</Enabled>
      <UserId>$usernameXml</UserId>
      <Delay>PT15S</Delay>
    </LogonTrigger>
    <EventTrigger>
      <Enabled>true</Enabled>
      <Subscription>&lt;QueryList&gt;&lt;Query Id="0" Path="Microsoft-Windows-WLAN-AutoConfig/Operational"&gt;&lt;Select Path="Microsoft-Windows-WLAN-AutoConfig/Operational"&gt;*[System[Provider[@Name='Microsoft-Windows-WLAN-AutoConfig'] and EventID=8001]]&lt;/Select&gt;&lt;/Query&gt;&lt;/QueryList&gt;</Subscription>
    </EventTrigger>
    <EventTrigger>
      <Enabled>true</Enabled>
      <Subscription>&lt;QueryList&gt;&lt;Query Id="0" Path="Microsoft-Windows-NetworkProfile/Operational"&gt;&lt;Select Path="Microsoft-Windows-NetworkProfile/Operational"&gt;*[System[Provider[@Name='Microsoft-Windows-NetworkProfile'] and EventID=10000]]&lt;/Select&gt;&lt;/Query&gt;&lt;/QueryList&gt;</Subscription>
    </EventTrigger>
  </Triggers>
  <Principals>
    <Principal id="Author">
      <UserId>$usernameXml</UserId>
      <LogonType>InteractiveToken</LogonType>
      <RunLevel>HighestAvailable</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <Enabled>true</Enabled>
    <AllowStartOnDemand>true</AllowStartOnDemand>
    <StartWhenAvailable>true</StartWhenAvailable>
    <MultipleInstancesPolicy>Parallel</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <ExecutionTimeLimit>PT0S</ExecutionTimeLimit>
    <Priority>7</Priority>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>cmd.exe</Command>
      <Arguments>/c "%USERPROFILE%\.nordvpn\scripts\on-wifi-connect.cmd"</Arguments>
    </Exec>
  </Actions>
</Task>
"@

$ethernetDisconnectXml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.4" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo>
    <Description>Disconnects NordVPN when Ethernet disconnects</Description>
  </RegistrationInfo>
  <Triggers>
    <EventTrigger>
      <Enabled>true</Enabled>
      <Subscription>&lt;QueryList&gt;&lt;Query Id="0" Path="Microsoft-Windows-Wired-AutoConfig/Operational"&gt;&lt;Select Path="Microsoft-Windows-Wired-AutoConfig/Operational"&gt;*[System[Provider[@Name='Microsoft-Windows-Wired-AutoConfig'] and EventID=15500]]&lt;/Select&gt;&lt;/Query&gt;&lt;/QueryList&gt;</Subscription>
    </EventTrigger>
    <EventTrigger>
      <Enabled>true</Enabled>
      <Subscription>&lt;QueryList&gt;&lt;Query Id="0" Path="Microsoft-Windows-NetworkProfile/Operational"&gt;&lt;Select Path="Microsoft-Windows-NetworkProfile/Operational"&gt;*[System[Provider[@Name='Microsoft-Windows-NetworkProfile'] and EventID=10001]]&lt;/Select&gt;&lt;/Query&gt;&lt;/QueryList&gt;</Subscription>
    </EventTrigger>
  </Triggers>
  <Principals>
    <Principal id="Author">
      <UserId>$usernameXml</UserId>
      <LogonType>InteractiveToken</LogonType>
      <RunLevel>HighestAvailable</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <Enabled>true</Enabled>
    <AllowStartOnDemand>true</AllowStartOnDemand>
    <StartWhenAvailable>true</StartWhenAvailable>
    <MultipleInstancesPolicy>Parallel</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <ExecutionTimeLimit>PT0S</ExecutionTimeLimit>
    <Priority>7</Priority>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>cmd.exe</Command>
      <Arguments>/c "%USERPROFILE%\.nordvpn\scripts\on-network-disconnect.cmd"</Arguments>
    </Exec>
  </Actions>
</Task>
"@

$wifiDisconnectXml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.4" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo>
    <Description>Disconnects NordVPN when WiFi disconnects</Description>
  </RegistrationInfo>
  <Triggers>
    <EventTrigger>
      <Enabled>true</Enabled>
      <Subscription>&lt;QueryList&gt;&lt;Query Id="0" Path="Microsoft-Windows-WLAN-AutoConfig/Operational"&gt;&lt;Select Path="Microsoft-Windows-WLAN-AutoConfig/Operational"&gt;*[System[Provider[@Name='Microsoft-Windows-WLAN-AutoConfig'] and EventID=8003]]&lt;/Select&gt;&lt;/Query&gt;&lt;/QueryList&gt;</Subscription>
    </EventTrigger>
    <EventTrigger>
      <Enabled>true</Enabled>
      <Subscription>&lt;QueryList&gt;&lt;Query Id="0" Path="Microsoft-Windows-NetworkProfile/Operational"&gt;&lt;Select Path="Microsoft-Windows-NetworkProfile/Operational"&gt;*[System[Provider[@Name='Microsoft-Windows-NetworkProfile'] and EventID=10001]]&lt;/Select&gt;&lt;/Query&gt;&lt;/QueryList&gt;</Subscription>
    </EventTrigger>
  </Triggers>
  <Principals>
    <Principal id="Author">
      <UserId>$usernameXml</UserId>
      <LogonType>InteractiveToken</LogonType>
      <RunLevel>HighestAvailable</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <Enabled>true</Enabled>
    <AllowStartOnDemand>true</AllowStartOnDemand>
    <StartWhenAvailable>true</StartWhenAvailable>
    <MultipleInstancesPolicy>Parallel</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <ExecutionTimeLimit>PT0S</ExecutionTimeLimit>
    <Priority>7</Priority>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>cmd.exe</Command>
      <Arguments>/c "%USERPROFILE%\.nordvpn\scripts\on-wifi-disconnect.cmd"</Arguments>
    </Exec>
  </Actions>
</Task>
"@

$watchdogXml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.4" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo>
    <Description>NordVPN connectivity watchdog - checks VPN status every 5 minutes</Description>
  </RegistrationInfo>
  <Triggers>
    <CalendarTrigger>
      <Enabled>true</Enabled>
      <StartBoundary>2024-01-01T00:00:00</StartBoundary>
      <Repetition>
        <Interval>PT5M</Interval>
        <Duration>P1D</Duration>
        <StopAtDurationEnd>false</StopAtDurationEnd>
      </Repetition>
      <ScheduleByDay>
        <DaysInterval>1</DaysInterval>
      </ScheduleByDay>
    </CalendarTrigger>
  </Triggers>
  <Principals>
    <Principal id="Author">
      <UserId>$usernameXml</UserId>
      <LogonType>InteractiveToken</LogonType>
      <RunLevel>HighestAvailable</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <Enabled>true</Enabled>
    <AllowStartOnDemand>true</AllowStartOnDemand>
    <StartWhenAvailable>true</StartWhenAvailable>
    <MultipleInstancesPolicy>Parallel</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <ExecutionTimeLimit>PT0S</ExecutionTimeLimit>
    <Priority>7</Priority>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>cmd.exe</Command>
      <Arguments>/c "%USERPROFILE%\.nordvpn\scripts\watchdog.cmd"</Arguments>
    </Exec>
  </Actions>
</Task>
"@

function Register-TaskXml {
    param(
        [string]$TaskName,
        [string]$Xml,
        [string]$UserName
    )

    $tmp = Join-Path $env:TEMP ("_task_" + ($TaskName -replace '[^\w-]', '_') + ".xml")
    try {
        $Xml | Out-File -FilePath $tmp -Encoding Unicode
        $output = schtasks /create /tn "\$TaskName" /xml $tmp /ru $UserName /f 2>&1
        $exitCode = $LASTEXITCODE
        if ($exitCode -eq 0) {
            Write-Host "  Created: $TaskName" -ForegroundColor Green
            return $true
        }

        Write-Host "  FAILED: $TaskName" -ForegroundColor Red
        $output | ForEach-Object { Write-Host "    $_" -ForegroundColor DarkRed }
        return $false
    } finally {
        Remove-Item $tmp -Force -ErrorAction SilentlyContinue
    }
}

$results = @()

Write-Host "Creating NordVPN-Ethernet-Connect..." -ForegroundColor Cyan
$results += Register-TaskXml -TaskName 'NordVPN-Ethernet-Connect' -Xml $ethernetConnectXml -UserName $username

Write-Host "Creating NordVPN-WiFi-Connect..." -ForegroundColor Cyan
$results += Register-TaskXml -TaskName 'NordVPN-WiFi-Connect' -Xml $wifiConnectXml -UserName $username

Write-Host "Creating NordVPN-Ethernet-Disconnect..." -ForegroundColor Cyan
$results += Register-TaskXml -TaskName 'NordVPN-Ethernet-Disconnect' -Xml $ethernetDisconnectXml -UserName $username

Write-Host "Creating NordVPN-WiFi-Disconnect..." -ForegroundColor Cyan
$results += Register-TaskXml -TaskName 'NordVPN-WiFi-Disconnect' -Xml $wifiDisconnectXml -UserName $username

Write-Host "Creating NordVPN-Watchdog..." -ForegroundColor Cyan
$results += Register-TaskXml -TaskName 'NordVPN-Watchdog' -Xml $watchdogXml -UserName $username

$failedCount = @($results | Where-Object { $_ -eq $false }).Count
if ($failedCount -gt 0) {
    Write-Host "FAILED: $failedCount of 5 NordVPN tasks could not be registered." -ForegroundColor Red
    exit 1
}

Write-Host "SUCCESS: All 5 NordVPN tasks registered." -ForegroundColor Green
exit 0
