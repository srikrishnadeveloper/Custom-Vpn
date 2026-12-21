Add-Type -AssemblyName System.Windows.Forms, System.Drawing

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    exit
}

if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    Start-Process powershell.exe -ArgumentList "-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    exit
}

$installedNordPs1 = "$env:USERPROFILE\.nordvpn\nord.ps1"
$repoNordPs1 = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts\nord.ps1'
$nordPs1 = @($installedNordPs1, $repoNordPs1) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
$authFile = "$env:USERPROFILE\.nordvpn\auth.txt"
$targetSsidFile = "$env:USERPROFILE\.nordvpn\target-ssid.txt"
$logDir = "$env:USERPROFILE\.nordvpn"
$srv = "us"; $proto = "tcp"; $lastCheck = Get-Date; $exiting = $false

$form = New-Object System.Windows.Forms.Form
$form.Text = "NordVPN Auto-Connect Manager"
$form.Size = New-Object System.Drawing.Size -ArgumentList 560,392
$form.StartPosition = "CenterScreen"
$form.FormBorderStyle = "FixedSingle"
$form.MaximizeBox = $false
$form.BackColor = [System.Drawing.Color]::FromArgb(245,247,250)
$form.ForeColor = [System.Drawing.Color]::FromArgb(32,32,32)
$form.Font = New-Object System.Drawing.Font -ArgumentList "Segoe UI",9

function B($p,$t,$loc,$sz,$col,$fn) {
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $t
    $b.Location = New-Object System.Drawing.Point -ArgumentList $loc
    $b.Size = New-Object System.Drawing.Size -ArgumentList $sz
    $c = $col -split ','
    $r=[int]$c[0]; $g=[int]$c[1]; $bl=[int]$c[2]
    $b.BackColor = [System.Drawing.Color]::FromArgb($r,$g,$bl)
    $brightness = (($r * 299) + ($g * 587) + ($bl * 114)) / 1000
    if ($brightness -gt 150) { $b.ForeColor = [System.Drawing.Color]::FromArgb(32,32,32) } else { $b.ForeColor = [System.Drawing.Color]::White }
    $b.FlatStyle = "Flat"
    $b.FlatAppearance.BorderSize = 0
    if ($fn) { $b.Add_Click($fn) }
    if ($p) { $p.Controls.Add($b) } else { $form.Controls.Add($b) }
    return $b
}

function L($p,$t,$loc,$sz,$col) {
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $t
    $l.Location = New-Object System.Drawing.Point -ArgumentList $loc
    $l.Size = New-Object System.Drawing.Size -ArgumentList $sz
    if ($col -and $col -ne "") {
        $c = $col -split ','
        $color = [System.Drawing.Color]::FromArgb([int]$c[0],[int]$c[1],[int]$c[2])
        if ([string]::IsNullOrEmpty($t)) { $l.BackColor = $color } else { $l.ForeColor = $color }
    }
    if ($p) { $p.Controls.Add($l) } else { $form.Controls.Add($l) }
    return $l
}

$script:statusJob = $null
$script:statusTimer = $null

function Apply-StatusResult {
    param($Result)
    try {
        $line = @($Result | Where-Object { -not [string]::IsNullOrWhiteSpace("$_") } | Select-Object -First 1)
        if (-not $line) { throw "No status response from backend" }
        $state = "$($line[0])" | ConvertFrom-Json -ErrorAction Stop
        if ($state.connected) {
            if ($state.ip) { $statusLabel.Text = "Connected ($($state.ip))" } else { $statusLabel.Text = "Connected" }
            $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(46,125,50)
            $indicator.BackColor = [System.Drawing.Color]::FromArgb(46,125,50)
        }
        else {
            $tunnelState = if ($state.PSObject.Properties['tunnelState']) { [string]$state.tunnelState } else { 'down' }
            if ($state.processRunning -and $tunnelState -eq 'starting') {
                $statusLabel.Text = "Connecting"
                $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(230,126,34)
                $indicator.BackColor = [System.Drawing.Color]::FromArgb(230,126,34)
            } elseif ($state.processRunning -and $tunnelState -eq 'ambiguous') {
                $statusLabel.Text = "Unverifiable"
                $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(230,126,34)
                $indicator.BackColor = [System.Drawing.Color]::FromArgb(230,126,34)
            } elseif ($state.processRunning -and $tunnelState -eq 'degraded') {
                $statusLabel.Text = "Degraded"
                $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(198,40,40)
                $indicator.BackColor = [System.Drawing.Color]::FromArgb(198,40,40)
            } else {
                $statusLabel.Text = "Disconnected"
                $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(198,40,40)
                $indicator.BackColor = [System.Drawing.Color]::FromArgb(198,40,40)
            }
        }
        $d = (Get-Date) - $lastCheck
        if($d.TotalMinutes -lt 1){$statusBar.Text="Last check: just now"}else{$statusBar.Text="Last check: $([math]::Floor($d.TotalMinutes)) min ago"}
        $lastCheck = Get-Date
    }
    catch { $statusBar.Text = "Error: $_" }
}

function Update-Status {
    if ($script:statusJob) { return }
    if (-not $nordPs1 -or -not (Test-Path -LiteralPath $nordPs1)) {
        $statusBar.Text = "nord.ps1 not found."
        return
    }

    $script:statusStarted = Get-Date
    $script:statusJob = Start-Job -ScriptBlock {
        param($backend)
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $backend status -JSON 2>&1
    } -ArgumentList $nordPs1
    $script:statusTimer = New-Object System.Windows.Forms.Timer
    $script:statusTimer.Interval = 750
    $script:statusTimer.Add_Tick({
        if (-not $script:statusJob) { return }
        $finished = $script:statusJob.State -in @('Completed', 'Failed', 'Stopped')
        $timedOut = ((Get-Date) - $script:statusStarted).TotalSeconds -ge 10
        if (-not $finished -and -not $timedOut) { return }
        if ($timedOut -and -not $finished) {
            Stop-Job $script:statusJob -ErrorAction SilentlyContinue
            $result = @()
        } else {
            $result = Receive-Job $script:statusJob
        }
        Remove-Job $script:statusJob -Force -ErrorAction SilentlyContinue
        $script:statusJob = $null
        $script:statusTimer.Stop()
        $script:statusTimer.Dispose()
        $script:statusTimer = $null
        Apply-StatusResult $result
    })
    $script:statusTimer.Start()
}

$script:operationJob = $null
$script:operationTimer = $null
$script:operationStarted = $null

function Start-NordOperationAsync {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Action,
        [switch]$UseTCP
    )

    if ($script:operationJob) {
        $statusBar.Text = "Another connection action is already running."
        return
    }
    if (-not $nordPs1 -or -not (Test-Path -LiteralPath $nordPs1)) {
        $statusBar.Text = "nord.ps1 not found."
        return
    }

    $statusBar.Text = "Running $Action..."
    $script:operationStarted = Get-Date
    $script:operationJob = Start-Job -ScriptBlock {
        param($backend, $action, $useTcp)
        $backendArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $backend, $action)
        if ($useTcp) { $backendArgs += '-TCP' }
        $output = & powershell.exe @backendArgs 2>&1
        $exitCode = $LASTEXITCODE
        $text = $output | Out-String
        if ($exitCode -ne 0) { $text += "`nBackend exited with code $exitCode" }
        $text
    } -ArgumentList $nordPs1, $Action, [bool]$UseTCP

    $script:operationTimer = New-Object System.Windows.Forms.Timer
    $script:operationTimer.Interval = 1000
    $script:operationTimer.Add_Tick({
        if (-not $script:operationJob) { return }

        $finished = $script:operationJob.State -in @('Completed', 'Failed', 'Stopped')
        $timedOut = ((Get-Date) - $script:operationStarted).TotalSeconds -ge 70
        if (-not $finished -and -not $timedOut) { return }

        if ($timedOut -and -not $finished) {
            Stop-Job $script:operationJob -ErrorAction SilentlyContinue
            $result = "Connection action timed out after 70 seconds."
        } else {
            $result = Receive-Job $script:operationJob | Out-String
        }

        Remove-Job $script:operationJob -Force -ErrorAction SilentlyContinue
        $script:operationJob = $null
        $script:operationTimer.Stop()
        $script:operationTimer.Dispose()
        $script:operationTimer = $null
        Update-Status

        $clean = "$result".Trim()
        if ($clean -match 'Authentication failed|failed|Error|timed out|Backend exited') {
            [System.Windows.Forms.MessageBox]::Show($clean, "NordVPN","OK","Warning") | Out-Null
        } else {
            $lines = @($clean -split "`r?`n" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
            if ($lines.Count -gt 0) { $statusBar.Text = "Last action: $($lines[-1])" } else { $statusBar.Text = "Last action completed." }
        }
    })
    $script:operationTimer.Start()
}

function Invoke-Connect {
    Start-NordOperationAsync -Action $srv -UseTCP:($proto -eq "tcp")
}
function Invoke-Disconnect { Start-NordOperationAsync -Action "disconnect" }
function Invoke-Reconnect { Start-NordOperationAsync -Action "reconnect" }

function Show-SettingsDialog {
    $sf = New-Object System.Windows.Forms.Form
    $sf.Text = "NordVPN Settings"
    $sf.Size = New-Object System.Drawing.Size -ArgumentList 360,260
    $sf.StartPosition = "CenterParent"
    $sf.FormBorderStyle = "FixedDialog"; $sf.MaximizeBox = $false; $sf.MinimizeBox = $false
    $sf.BackColor = [System.Drawing.Color]::FromArgb(245,247,250)
    L $sf "NordVPN Username:" (12,15) (120,20) "32,32,32"
    $ub = New-Object System.Windows.Forms.TextBox; $ub.Location=New-Object System.Drawing.Point -ArgumentList 140,12; $ub.Size=New-Object System.Drawing.Size -ArgumentList 190,22
    $ub.BackColor=[System.Drawing.Color]::White; $ub.ForeColor=[System.Drawing.Color]::FromArgb(32,32,32); $ub.BorderStyle="FixedSingle"; $sf.Controls.Add($ub)
    L $sf "NordVPN Password:" (12,45) (120,20) "32,32,32"
    $pb = New-Object System.Windows.Forms.TextBox; $pb.Location=New-Object System.Drawing.Point -ArgumentList 140,42; $pb.Size=New-Object System.Drawing.Size -ArgumentList 190,22
    $pb.BackColor=[System.Drawing.Color]::White; $pb.ForeColor=[System.Drawing.Color]::FromArgb(32,32,32); $pb.BorderStyle="FixedSingle"; $pb.UseSystemPasswordChar=$true; $sf.Controls.Add($pb)
    L $sf "Target WiFi SSID:" (12,75) (120,20) "32,32,32"
    $wb = New-Object System.Windows.Forms.TextBox; $wb.Location=New-Object System.Drawing.Point -ArgumentList 140,72; $wb.Size=New-Object System.Drawing.Size -ArgumentList 190,22
    $wb.BackColor=[System.Drawing.Color]::White; $wb.ForeColor=[System.Drawing.Color]::FromArgb(32,32,32); $wb.BorderStyle="FixedSingle"; $wb.Text="SSN"; $sf.Controls.Add($wb)
    if (Test-Path $targetSsidFile) { $savedSsid = Get-Content $targetSsidFile -ErrorAction SilentlyContinue | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -First 1; if ($savedSsid) { $wb.Text = $savedSsid.Trim() } }
    if (Test-Path $authFile) { $ln = Get-Content $authFile -ErrorAction SilentlyContinue; if ($ln.Count -ge 1) { $ub.Text = $ln[0] }; if ($ln.Count -ge 2) { $pb.Text = $ln[1] } }
    B $sf "Save" (90,110) (140,30) "0,120,212" {
        try {
            if ([string]::IsNullOrWhiteSpace($wb.Text)) { throw "Target WiFi SSID cannot be empty." }
            if ([string]::IsNullOrWhiteSpace($ub.Text) -or [string]::IsNullOrWhiteSpace($pb.Text)) { throw "NordVPN username and password cannot be empty." }
            "$($ub.Text)`n$($pb.Text)" | Out-File $authFile -Encoding ascii
            $account = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
            icacls $authFile /inheritance:r /grant:r "${account}:(R,W)" "SYSTEM:F" "Administrators:F" | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "Settings were written, but auth.txt permissions could not be restricted." }
            $wb.Text.Trim() | Out-File $targetSsidFile -Encoding utf8
            [System.Windows.Forms.MessageBox]::Show("Settings saved.", "NordVPN","OK","Information"); $sf.Close()
        } catch { [System.Windows.Forms.MessageBox]::Show("Error: $_", "Error","OK","Error") }
    }
    $sf.ShowDialog()
}

function Update-MonitorStatus {
    try {
        $tasks = @("NordVPN-Ethernet-Connect","NordVPN-WiFi-Connect","NordVPN-Ethernet-Disconnect","NordVPN-WiFi-Disconnect","NordVPN-Watchdog")
        $readyCount = 0
        foreach ($taskName in $tasks) {
            $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
            if ($task -and $task.State -ne 'Disabled') { $readyCount++ }
        }

        if ($readyCount -eq $tasks.Count) {
            $monOn.BackColor=[System.Drawing.Color]::FromArgb(0,120,212)
            $monOff.BackColor=[System.Drawing.Color]::FromArgb(225,229,235)
            $taskSt.Text="Status: all $($tasks.Count) tasks ready"
            $taskSt.ForeColor=[System.Drawing.Color]::FromArgb(32,32,32)
        } else {
            $monOn.BackColor=[System.Drawing.Color]::FromArgb(225,229,235)
            $monOff.BackColor=[System.Drawing.Color]::FromArgb(211,47,47)
            $taskSt.Text="Status: $readyCount/$($tasks.Count) tasks ready"
            $taskSt.ForeColor=[System.Drawing.Color]::FromArgb(255,171,0)
        }
    }
    catch { $taskSt.Text = "Error: $_" }
}

$script:healthJob = $null
$script:healthTimer = $null
$script:healthStarted = $null

function Start-HealthCheckAsync {
    if ($script:healthJob) {
        [System.Windows.Forms.MessageBox]::Show("A health check is already running.", "NordVPN","OK","Information") | Out-Null
        return
    }
    if (-not $nordPs1 -or -not (Test-Path -LiteralPath $nordPs1)) {
        [System.Windows.Forms.MessageBox]::Show("nord.ps1 not found.", "NordVPN","OK","Warning") | Out-Null
        return
    }

    $taskSt.Text = "Status: health check running..."
    $taskSt.ForeColor = [System.Drawing.Color]::FromArgb(255,171,0)
    $script:healthStarted = Get-Date
    $script:healthJob = Start-Job -ScriptBlock {
        param($backend)
        $output = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $backend health 2>&1
        $exitCode = $LASTEXITCODE
        $text = $output | Out-String
        if ($exitCode -ne 0) { $text += "`nHealth check exited with code $exitCode" }
        $text
    } -ArgumentList $nordPs1
    $script:healthTimer = New-Object System.Windows.Forms.Timer
    $script:healthTimer.Interval = 1000
    $script:healthTimer.Add_Tick({
        if (-not $script:healthJob) { return }

        $finished = $script:healthJob.State -in @('Completed', 'Failed', 'Stopped')
        $timedOut = ((Get-Date) - $script:healthStarted).TotalSeconds -ge 60
        if (-not $finished -and -not $timedOut) { return }

        if ($timedOut -and -not $finished) {
            Stop-Job $script:healthJob -ErrorAction SilentlyContinue
            $result = "Health check timed out after 60 seconds."
        } else {
            $result = Receive-Job $script:healthJob | Out-String
            if ([string]::IsNullOrWhiteSpace($result)) { $result = "Health check finished without output." }
        }

        Remove-Job $script:healthJob -Force -ErrorAction SilentlyContinue
        $script:healthJob = $null
        $script:healthTimer.Stop()
        $script:healthTimer.Dispose()
        $script:healthTimer = $null
        $taskSt.Text = "Status: health check finished"
        $taskSt.ForeColor = [System.Drawing.Color]::FromArgb(32,32,32)
        [System.Windows.Forms.MessageBox]::Show($result, "NordVPN Health Check","OK","Information") | Out-Null
    })
    $script:healthTimer.Start()
}

$titleLabel = L $null "NordVPN Auto-Connect Manager" (10,10) (520,30) "0,120,212"
$titleLabel.Font = New-Object System.Drawing.Font -ArgumentList "Segoe UI",14,[System.Drawing.FontStyle]::Bold

L $null "" (10,45) (520,1) "210,215,222"

L $null "Status:" (10,55) (60,20) "32,32,32"
$indicator = L $null "" (75,55) (16,16) "244,67,54"
$statusLabel = L $null "Checking..." (95,55) (340,20) "32,32,32"
B $null "Refresh" (440,50) (80,28) "0,120,212" { try { Update-Status } catch { [System.Windows.Forms.MessageBox]::Show("$_","Error","OK","Error") } }

L $null "Connection" (10,85) (520,20) "0,120,212"
B $null "Connect" (10,110) (90,30) "16,124,16" { try { Invoke-Connect } catch { [System.Windows.Forms.MessageBox]::Show("$_","Error","OK","Error") } }
B $null "Disconnect" (110,110) (100,30) "211,47,47" { try { Invoke-Disconnect } catch { [System.Windows.Forms.MessageBox]::Show("$_","Error","OK","Error") } }
B $null "Reconnect" (220,110) (100,30) "255,140,0" { try { Invoke-Reconnect } catch { [System.Windows.Forms.MessageBox]::Show("$_","Error","OK","Error") } }

L $null "Server:" (10,155) (50,20) "32,32,32"
$sc = New-Object System.Windows.Forms.ComboBox; $sc.Location=New-Object System.Drawing.Point -ArgumentList 65,152; $sc.Size=New-Object System.Drawing.Size -ArgumentList 100,24
$sc.BackColor=[System.Drawing.Color]::White; $sc.ForeColor=[System.Drawing.Color]::FromArgb(32,32,32); $sc.DropDownStyle="DropDownList"
@("us","de","nl","uk","ch","se","no","fr","jp","ca","au","in","kr","sg","br","za","it","es","hk","nz") | ForEach-Object { [void]$sc.Items.Add($_) }
$sc.SelectedIndex=0; $sc.Add_SelectedIndexChanged({$srv=$sc.Text}); $form.Controls.Add($sc)

$tcpBtn = B $null "TCP" (175,152) (50,24) "0,120,212" { $proto="tcp"; $tcpBtn.BackColor=[System.Drawing.Color]::FromArgb(0,120,212); $udpBtn.BackColor=[System.Drawing.Color]::FromArgb(225,229,235) }
$udpBtn = B $null "UDP" (235,152) (50,24) "225,229,235" { $proto="udp"; $udpBtn.BackColor=[System.Drawing.Color]::FromArgb(0,120,212); $tcpBtn.BackColor=[System.Drawing.Color]::FromArgb(225,229,235) }

L $null "Auto-Connect" (10,190) (520,20) "0,120,212"
$monOn = B $null "Monitor: ON" (10,215) (110,28) "225,229,235" {
    try {
        $tasks = @("NordVPN-Ethernet-Connect","NordVPN-WiFi-Connect","NordVPN-Ethernet-Disconnect","NordVPN-WiFi-Disconnect","NordVPN-Watchdog")
        $failedTasks = @()
        foreach ($t in $tasks) {
            schtasks /change /tn $t /enable 2>$null | Out-Null
            if ($LASTEXITCODE -ne 0) { $failedTasks += $t }
        }
        if ($failedTasks.Count -gt 0) { [System.Windows.Forms.MessageBox]::Show("Failed to enable: $($failedTasks -join ', ')","Task Scheduler","OK","Warning") | Out-Null }
        Update-MonitorStatus
    } catch { [System.Windows.Forms.MessageBox]::Show("$_","Error","OK","Error") }
}
$monOff = B $null "Monitor: OFF" (130,215) (110,28) "211,47,47" {
    try {
        $tasks = @("NordVPN-Ethernet-Connect","NordVPN-WiFi-Connect","NordVPN-Ethernet-Disconnect","NordVPN-WiFi-Disconnect","NordVPN-Watchdog")
        $failedTasks = @()
        foreach ($t in $tasks) {
            schtasks /change /tn $t /disable 2>$null | Out-Null
            if ($LASTEXITCODE -ne 0) { $failedTasks += $t }
        }
        if ($failedTasks.Count -gt 0) { [System.Windows.Forms.MessageBox]::Show("Failed to disable: $($failedTasks -join ', ')","Task Scheduler","OK","Warning") | Out-Null }
        Update-MonitorStatus
    } catch { [System.Windows.Forms.MessageBox]::Show("$_","Error","OK","Error") }
}
$taskSt = L $null "Status: Checking..." (250,215) (270,28) "32,32,32"

L $null "Actions" (10,255) (520,20) "0,120,212"
B $null "Health Check" (10,280) (110,30) "0,120,212" {
    try { Start-HealthCheckAsync } catch { [System.Windows.Forms.MessageBox]::Show("$_","Error","OK","Error") | Out-Null }
}
B $null "View Logs" (130,280) (110,30) "0,120,212" { try { if(Test-Path $logDir){Start-Process explorer.exe $logDir}else{[System.Windows.Forms.MessageBox]::Show("Logs not found","NordVPN","OK","Warning")} } catch { [System.Windows.Forms.MessageBox]::Show("$_","Error","OK","Error") } }
B $null "Settings" (250,280) (110,30) "0,120,212" { try { Show-SettingsDialog } catch { [System.Windows.Forms.MessageBox]::Show("$_","Error","OK","Error") } }

L $null "" (10,320) (520,1) "210,215,222"
$statusBar = L $null "Last check: just now" (10,328) (520,20) "95,95,95"

$notifyIcon = New-Object System.Windows.Forms.NotifyIcon
$notifyIcon.Icon = [System.Drawing.Icon]::ExtractAssociatedIcon((Get-Process -Id $pid | Select-Object -ExpandProperty Path))
$notifyIcon.Text = "NordVPN"
$notifyIcon.Visible = $true
$notifyIcon.Add_DoubleClick({ $form.Show(); $form.WindowState = "Normal"; $form.BringToFront() })

$trayMenu = New-Object System.Windows.Forms.ContextMenuStrip
$showItem = New-Object System.Windows.Forms.ToolStripMenuItem("Show")
$showItem.Add_Click({ $form.Show(); $form.WindowState = "Normal"; $form.BringToFront() })
$hideItem = New-Object System.Windows.Forms.ToolStripMenuItem("Hide")
$hideItem.Add_Click({ $form.Hide() })
$exitItem = New-Object System.Windows.Forms.ToolStripMenuItem("Exit")
$exitItem.Add_Click({
    $exiting = $true
    $notifyIcon.Visible = $false
    $notifyIcon.Dispose()
    [System.Windows.Forms.Application]::Exit()
})
$trayMenu.Items.AddRange(@($showItem, $hideItem, (New-Object System.Windows.Forms.ToolStripSeparator), $exitItem))
$notifyIcon.ContextMenuStrip = $trayMenu

$form.Add_Resize({
    if ($form.WindowState -eq "Minimized") { $form.Hide() }
})
$form.Add_FormClosing({
    param($sender, $e)
    if (-not $exiting) { $e.Cancel = $true; $form.Hide() }
})

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 30000
$timer.Add_Tick({
    if ($form.InvokeRequired) { $form.BeginInvoke([Action]{ Update-Status; Update-MonitorStatus }) }
    else { Update-Status; Update-MonitorStatus }
})
$timer.Start()

Update-Status; Update-MonitorStatus
[System.Windows.Forms.Application]::Run($form)
