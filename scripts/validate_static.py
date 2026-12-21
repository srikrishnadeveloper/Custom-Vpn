#!/usr/bin/env python3
"""Linux-safe validation for the Windows VPN automation repo.

This does not prove real Windows Task Scheduler, adapter, WiFi, OpenVPN, or VPN
network behavior. It verifies repository contracts statically and, when `pwsh`
is available, parses every PowerShell source and runs mocked executable tests
for the target-state truth table and managed-process ownership boundary.
"""

from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
failures = []
passes = []


def read(rel):
    return (ROOT / rel).read_text(encoding="utf-8-sig")


def check(name, condition, detail=""):
    if condition:
        passes.append(name)
        print(f"[PASS] {name}", flush=True)
    else:
        failure = f"{name}: {detail}" if detail else name
        failures.append(failure)
        print(f"[FAIL] {failure}", flush=True)


def contains(rel, needle):
    return needle in read(rel)


def count(rel, needle):
    return read(rel).count(needle)


def run_pwsh(script_text):
    pwsh = shutil.which("pwsh")
    if not pwsh:
        return None
    with tempfile.NamedTemporaryFile("w", suffix=".ps1", delete=False, encoding="utf-8") as handle:
        handle.write(script_text)
        script_path = handle.name
    try:
        return subprocess.run(
            [pwsh, "-NoLogo", "-NoProfile", "-File", script_path],
            cwd=ROOT,
            text=True,
            capture_output=True,
            timeout=60,
        )
    finally:
        Path(script_path).unlink(missing_ok=True)


def pwsh_file_execution(rel):
    pwsh = shutil.which("pwsh")
    if not pwsh:
        return None
    return subprocess.run(
        [pwsh, "-NoLogo", "-NoProfile", "-File", str(ROOT / rel)],
        cwd=ROOT,
        text=True,
        capture_output=True,
        timeout=60,
    )


def local_name(element):
    return element.tag.rsplit("}", 1)[-1]


def descendants(element, name):
    return [node for node in element.iter() if local_name(node) == name]


def parse_task_xml_blocks(register_text):
    blocks = {}
    errors = []
    pattern = re.compile(r"\$(\w+Xml)\s*=\s*@\"\r?\n(.*?)\r?\n\"@", re.S)
    for match in pattern.finditer(register_text):
        name, xml_text = match.groups()
        xml_text = xml_text.replace("$username", "TEST\\user")
        try:
            blocks[name] = ET.fromstring(xml_text)
        except ET.ParseError as exc:
            errors.append(f"{name}: {exc}")
    return blocks, errors


def main():
    target = read("scripts/target-network.ps1")
    nord = read("scripts/nord.ps1")
    register = read("scripts/Register-Tasks.ps1")
    install = read("install.ps1")
    gui_backend = read("gui/nord-backend.ps1")
    gui = read("gui/nord-gui.ps1")
    readme = read("README.md")
    architecture = read("docs/ARCHITECTURE.md")
    commands = read("docs/COMMANDS.md")

    wrappers = {
        "scripts/on-network-connect.cmd": "connect-ethernet",
        "scripts/on-network-disconnect.cmd": "disconnect-ethernet",
        "scripts/on-wifi-connect.cmd": "connect-wifi",
        "scripts/on-wifi-disconnect.cmd": "disconnect-wifi",
        "scripts/watchdog.cmd": "watchdog",
    }
    for rel, mode in wrappers.items():
        body = read(rel)
        check(f"{rel} delegates to target-network mode {mode}", "target-network.ps1" in body and f"-Mode {mode}" in body)
        check(f"{rel} has no legacy inline network decision logic", "Get-Process -Name 'openvpn'" not in body and "netsh wlan show interfaces" not in body)

    check("target-network uses exact SSID equality", "$activeSsid -eq $target" in target)
    check("target-network invokes TCP and disconnect without positional array splatting", "Invoke-Nord @(" not in target and "-File $nordScript us -TCP" in target and "-File $nordScript disconnect" in target)
    check("target-network isolates backend exits in a child PowerShell process", "$powerShellExe" in target and "Get-Process -Id $PID" in target)
    check("target-network excludes virtual adapters from Ethernet truth", "Get-NetAdapter -Physical" in target and "TAP|VPN|OpenVPN|WireGuard" in target)
    check("target-network keeps target WiFi as Ethernet fallback", "target WiFi fallback is still active" in target)
    check("target-network distinguishes WiFi still active from absent", "exact target SSID is still active" in target and "target SSID is absent" in target)
    check("target-network reads configurable SSID file", "target-ssid.txt" in target)
    check("target-network uses managed VPN status", "status -JSON" in target and "Get-ManagedVpnStatus" in target)
    check("target-network distinguishes automation and manual VPN ownership", "vpn_source" in target and "automation-started" in target and "manually started VPN" in target)
    check("target-network does not kill processes", ".Kill(" not in target and "Get-CimInstance Win32_Process" not in target)

    operational_path_count = register.count('Path="Microsoft-Windows-NetworkProfile/Operational"')
    check("scheduler subscriptions use NetworkProfile operational log", operational_path_count == 8, f"got {operational_path_count}/8")
    check("scheduler subscriptions do not use System log", 'Path="System"' not in register)
    check("scheduler uses NetworkProfile connect fallback event 10000", register.count("EventID=10000") == 2)
    check("scheduler uses NetworkProfile disconnect fallback event 10001", register.count("EventID=10001") == 2)
    check("scheduler uses wired connect event 15501", register.count("EventID=15501") == 1)
    check("scheduler uses wired disconnect event 15500", register.count("EventID=15500") == 1)
    check("scheduler uses WLAN connect event 8001", register.count("EventID=8001") == 1)
    check("scheduler uses WLAN disconnect event 8003", register.count("EventID=8003") == 1)
    check("scheduler does not misuse NetworkProfile Type as interface type", "InterfaceType" not in register)
    check("scheduler SessionUnlock XML uses schema enum", "<StateChange>SessionUnlock</StateChange>" in register and "<StateChange>8</StateChange>" not in register)
    check("connect tasks include logon recovery triggers", register.count("<LogonTrigger>") == 2)
    check("logon and unlock recovery are scoped to the installing interactive user", register.count("<UserId>$usernameXml</UserId>") == 9)
    check("tasks honestly request highest available privileges for direct OpenVPN operation", register.count("<RunLevel>HighestAvailable</RunLevel>") == 5 and "LeastPrivilege" not in register)
    check("scheduler XML escapes the interactive username", "SecurityElement]::Escape($username)" in register and "<UserId>$usernameXml</UserId>" in register)
    check("watchdog calendar trigger uses schema-compatible element order", register.find("<Enabled>true</Enabled>", register.find("<CalendarTrigger>")) < register.find("<StartBoundary>2024-01-01T00:00:00</StartBoundary>"))
    check("scheduler registration reports per-task failure", "Register-TaskXml" in register and "FAILED:" in register and "exit 1" in register)
    check("scheduler disable mode propagates task mutation failure", "disableFailures" in register and "disableExitCode" in register)
    check("scheduler no longer contains dead XML generator", "function New-TaskXml" not in register)
    check("scheduler relies on /f overwrite instead of pre-delete", "schtasks /delete /f /tn $taskPath" not in register)

    xml_blocks, xml_errors = parse_task_xml_blocks(register)
    expected_xml = {"ethernetConnectXml", "wifiConnectXml", "ethernetDisconnectXml", "wifiDisconnectXml", "watchdogXml"}
    check("all five scheduler XML blocks are XML-well-formed", not xml_errors and set(xml_blocks) == expected_xml, "; ".join(xml_errors) or f"got {sorted(xml_blocks)}")
    if not xml_errors and set(xml_blocks) == expected_xml:
        event_counts = {
            name: len(descendants(root, "EventTrigger"))
            for name, root in xml_blocks.items()
        }
        check(
            "connect/disconnect tasks each have media plus fallback event lanes",
            event_counts == {
                "ethernetConnectXml": 2,
                "wifiConnectXml": 2,
                "ethernetDisconnectXml": 2,
                "wifiDisconnectXml": 2,
                "watchdogXml": 0,
            },
            str(event_counts),
        )
        state_changes = [
            node.text
            for root in xml_blocks.values()
            for node in descendants(root, "StateChange")
        ]
        check("all SessionStateChange XML values use SessionUnlock enum", state_changes == ["SessionUnlock", "SessionUnlock"], str(state_changes))
        subscriptions = [
            (node.text or "")
            for root in xml_blocks.values()
            for node in descendants(root, "Subscription")
        ]
        check(
            "scheduler subscriptions use single-predicate XPath shape",
            all(sub.startswith("<QueryList><Query") and "*[System[Provider" in sub and "]]</Select>" in sub and "] and *[" not in sub for sub in subscriptions),
            str(len(subscriptions)),
        )
        calendar_nodes = descendants(xml_blocks["watchdogXml"], "CalendarTrigger")
        if calendar_nodes:
            calendar_order = [child.tag.split("}", 1)[-1] for child in list(calendar_nodes[0])]
            calendar_positions = [calendar_order.index(name) for name in ("Enabled", "StartBoundary", "Repetition", "ScheduleByDay") if name in calendar_order]
            check(
                "watchdog calendar trigger preserves schema child order",
                len(calendar_positions) == 4 and calendar_positions == sorted(calendar_positions),
                str(calendar_order),
            )
        logon_orders = [
            [child.tag.split("}", 1)[-1] for child in list(node)]
            for root in xml_blocks.values()
            for node in descendants(root, "LogonTrigger")
        ]
        check(
            "logon triggers preserve schema child order",
            len(logon_orders) == 2 and all("Enabled" in order and "Delay" in order and order.index("Enabled") < order.index("Delay") for order in logon_orders),
            str(logon_orders),
        )
        actions = [
            (node.text or "")
            for root in xml_blocks.values()
            for node in descendants(root, "Arguments")
        ]
        check(
            "scheduler actions invoke the five thin wrappers",
            sum("on-network-connect.cmd" in action for action in actions) == 1
            and sum("on-network-disconnect.cmd" in action for action in actions) == 1
            and sum("on-wifi-connect.cmd" in action for action in actions) == 1
            and sum("on-wifi-disconnect.cmd" in action for action in actions) == 1
            and sum("watchdog.cmd" in action for action in actions) == 1,
            str(actions),
        )

    check("nord passes writepid to OpenVPN", "--writepid" in nord and "$pidFile" in nord)
    check("nord lock owner validation distinguishes PID reuse", "Test-LockOwnerActive" in nord and "nord\\.ps1" in nord and "preserve the lock conservatively" in nord)
    check("nord records PID plus start time ownership state", "openvpn-process.json" in nord and "start_time" in nord)
    check("nord records connection source ownership state", "source = $Source" in nord and "NORDVPN_AUTOMATION" in nord and "'automation'" in nord and "'manual'" in nord)
    check("automation connect preserves a manual/unknown managed tunnel race winner", "automation connect skipped" in nord and "$existingSource -ne 'automation'" in nord)
    check("managed state write uses a temporary file before replacement", "openvpn-process.json.tmp" in nord or "$managedProcessFile.tmp" in nord)
    check("connect aborts rather than leaving an untracked tunnel when ownership state cannot be written", "aborting unsafe untracked tunnel" in nord)
    check("nord uses command-line ownership boundary", "Test-CommandLineOwnership" in nord and "IndexOf($marker" in nord and "-lt 0" in nord)
    check("nord disconnects managed processes only", "Get-ManagedOpenVpnProcesses" in nord and 'Get-Process -Name "openvpn"' not in nord)
    check("nord status uses managed process state", re.search(r"function Status-VPN[\s\S]*?Get-ManagedOpenVpnProcesses", nord) is not None)
    check("nord status separates process presence from tunnel readiness", "processRunning" in nord and "tunnelState" in nord and "Get-ManagedTunnelState" in nord)
    check("nord status treats connected as route-ready rather than process-only", "connected = ($tunnelState -eq 'ready')" in nord and "Degraded (managed process is running without VPN route evidence)" in nord)
    check("nord degraded status avoids generating external IP exposure", "diagnostic itself must not add" in nord and "$ip = if ($connected) { Get-IP } else { $null }" in nord)
    check("nord startup grace avoids restart churn while routes are being pushed", "youngestAgeSeconds -lt 75" in nord and "return 'starting'" in nord)
    check("nord multi-OpenVPN route evidence fails closed instead of false-protecting", "unrelatedOpenVpn.Count -gt 0" in nord and "managedIds" in nord and "privacy status must fail closed" in nord.lower())
    check("target-network connect decisions distinguish starting, degraded, and ambiguous tunnels", "Test-ManagedVpnNeedsConnect" in target and "$vpnNeedsConnect" in target and "starting" in target and "degraded" in target and "ambiguous" in target)
    check("target-network does not replace degraded manual or unknown tunnels", "$vpnAutomationActionable" in target and "$vpnSource -eq 'automation'" in target)
    check("target-network disconnect decisions use process presence for degraded tunnels", "$vpnProcessRunning" in target and "managed VPN process is not running" in target)
    check("nord health checks managed process state", "Managed OpenVPN process" in nord)
    check("nord health treats intentional disconnected state honestly", "tunnel-dependent checks are skipped" in nord and "DNS resolver check requires a running managed tunnel" in nord)
    check("nord health identifies OpenVPN adapters without WireGuard false evidence and verifies routes/DNS", "InterfaceDescription -match 'TAP|OpenVPN'" in nord and "TAP|OpenVPN|WireGuard" not in nord and "TAP|Nord" not in nord and "Test-ManagedTunnelRoutes" in nord and "Get-VpnTunnelAdapters" in nord)
    check("nord disconnect reports remaining managed process failure", "Failed to stop $($remaining.Count) managed OpenVPN process(es)" in nord and "Cannot replace the existing managed tunnel" in nord)
    check("nord health exits nonzero on failed checks", "LastHealthFailCount" in nord and "exit 1" in nord)
    check("nord health validates curl reachability exit status", "if ($LASTEXITCODE -eq 0)" in nord and "103.86.99.100" in nord)
    check("nord health resolves curl portably and does not pass unknown IPv6 state", "Get-CurlExecutable" in nord and "IPv6 adapter bindings could not be evaluated" in nord)
    check("nord fails clearly when tunnel mutation is unelevated", "Tunnel mutation requires an elevated PowerShell terminal" in nord and "requiresElevation" in nord)
    check("nord connect reports failure through process exit codes", "exit 0" in nord and "exit 1" in nord and "Authentication failed" in nord)
    check("nord fatal error reporting does not bypass cleanup under ErrorActionPreference Stop", nord.count("Write-Error") == nord.count("-ErrorAction Continue"))
    check("reconnect validates saved server before mutation", "No valid previous connection found" in nord and "$lastData.server -match '[^\\w-]'" in nord)
    check("target-network surfaces child backend exit codes", "managed connect exited with code" in target and "managed disconnect exited with code" in target)

    check("GUI backend is a wrapper, not a duplicate backend", len(gui_backend.splitlines()) < 80 and "Get-ManagedOpenVpnProcesses" not in gui_backend)
    check("GUI backend delegates to canonical nord.ps1 with named arguments", "scripts\\nord.ps1" in gui_backend and "& $backend @invokeArgs" in gui_backend and "@args" not in gui_backend)
    check("GUI does not invoke mutating backend in-process", "& $backend $action" not in gui and "& $nordPs1" not in gui)
    check("GUI relaunches itself in a real STA process", "-STA" in gui and "Start-Process powershell.exe" in gui and "[PowerShell]::Create" not in gui)
    check("GUI honestly elevates for direct OpenVPN control", "Verb RunAs" in gui and "WindowsBuiltInRole]::Administrator" in gui)
    check("GUI uses canonical uk config and has no dead wifi-script reference", '"uk"' in gui and '"gb"' not in gui and "wifiScript" not in gui)
    check("GUI has a compact light utility surface", "245,247,250" in gui and "560,392" in gui and "FlatAppearance.BorderSize = 0" in gui)
    check("GUI writes target SSID file", "target-ssid.txt" in gui and "Out-File $targetSsidFile" in gui)
    check("GUI monitor state reads real scheduled tasks", "Get-ScheduledTask" in gui and "tasks ready" in gui)
    check("GUI monitor mutation failures surface to operator", "failedTasks" in gui and "Failed to enable" in gui and "Failed to disable" in gui)
    check("GUI connection actions are genuinely nonblocking", "Start-NordOperationAsync" in gui and "Wait-Job" not in gui and "operationTimer" in gui)
    check("GUI backend mutation runs in an isolated PowerShell process", "powershell.exe @backendArgs" in gui and "Backend exited with code" in gui)
    check("GUI status refresh is genuinely nonblocking", "statusJob" in gui and "statusTimer" in gui and "Apply-StatusResult" in gui)
    check("GUI surfaces starting, ambiguous, and degraded tunnel states truthfully", "Connecting" in gui and "Unverifiable" in gui and "Degraded" in gui and "tunnelState" in gui)
    check("GUI status refresh has a bounded timeout", "statusStarted" in gui and "TotalSeconds -ge 10" in gui)
    check("GUI health check is genuinely nonblocking", "Start-HealthCheckAsync" in gui and "Wait-Job -Timeout 60" not in gui and "System.Windows.Forms.Timer" in gui)
    check("GUI health job cleanup is scoped", "Remove-Job $script:healthJob" in gui and "Remove-Job -Name *" not in gui)
    check("GUI opens the real OpenVPN log directory", '$logDir = "$env:USERPROFILE\\.nordvpn"' in gui)
    check("GUI refuses to overwrite credentials with blanks", "username and password cannot be empty" in gui)
    check("GUI restricts credential file permissions after settings save", "icacls $authFile" in gui and "/inheritance:r" in gui)
    version_script = read("gui/nord-version.ps1")
    check("version checker parses scoped assignments correctly", "\\$script:version\\s*=" in version_script and "VariablePath.UserPath" not in version_script and "Check-Update" in version_script)

    check("installer copies target-network helper", "Copied target-network.ps1" in install)
    check("installer copies task registration repair script", "Copied Register-Tasks.ps1" in install)
    check("installer copies operator repair and maintenance scripts", all(name in install for name in ["Fix-Permissions.ps1", "Disable-IPv6.ps1", "Download-Configs.ps1"]))
    check("installer copies the GUI operator utility", "Copied GUI operator utility" in install and "nord-gui.ps1" in install and "nord-gui.bat" in install)
    check("installer writes target SSID file as Unicode-capable UTF-8", "target-ssid.txt" in install and "Encoding utf8" in install and "target-ssid.txt\" -Encoding ascii" not in install)
    check("installer rejects quote/newline SSID elevation injection shapes", "WifiSSID cannot contain quotation marks or line breaks" in install)
    check("installer no longer rewrites scripts by SSID string", "Failed to update SSID in scripts" not in install)
    check("installer no longer creates placeholder credentials", "placeholder_username" not in install and "auth.txt was not created" in install)
    check("installer asks for service credentials, not email", "service credential username" in install and "email or service credentials" not in install)
    check("installer reports errors through script-scope state", "$script:ErrorLog += $Message" in install and "$global:ErrorLog" not in install)
    check("installer restricts auth.txt permissions", "icacls $AuthFile" in install and "/inheritance:r" in install)
    check("installer health check runs in a child PowerShell process", "powershell.exe -NoProfile -ExecutionPolicy Bypass -File $nordScript health" in install and "& $nordScript health" not in install)
    check("installer does not forward credentials through elevation", "Credentials are not forwarded" in install and '$elevatedArgs += "-NordPass' not in install and '$elevatedArgs += "-NordUser' not in install)
    check("installer rejects silent credential loss during self-elevation", "already elevated PowerShell terminal" in install and "using -Silent with credentials" in install)
    check("installer rejects blank interactive credentials", "service username and password cannot be empty" in install)
    check("uninstall disconnects managed VPN before deleting state", "Disconnected managed OpenVPN tunnel before removal" in install)
    check("uninstall treats already-missing tasks as clean and propagates real failure", "schtasks /query" in install and "taskRemoveFailures" in install)

    check("CLI monitor controls include the watchdog task", "NordVPN-Watchdog" in read("scripts/nord.cmd") and "target WiFi + watchdog" in read("scripts/nord.cmd"))
    check("CLI monitor control failures propagate nonzero", "monfail" in read("scripts/nord.cmd") and "exit /b 1" in read("scripts/nord.cmd") and "exit /b %ERRORLEVEL%" in read("scripts/nord.cmd"))
    fix_permissions = read("scripts/Fix-Permissions.ps1")
    check("repair diagnostic inspects media event service lanes", "dot3svc" in fix_permissions and "wlansvc" in fix_permissions and "NetworkProfile fallback" in fix_permissions)
    check("repair diagnostic scopes IPv6 checks to Ethernet/WiFi adapters", "Where-Object { $_.Name -match '^(Ethernet|Wi-?Fi)' }" in fix_permissions)
    check("repair diagnostic verifies IPv6 mutation instead of assuming success", "-Fix did not leave IPv6 disabled" in fix_permissions and "Get-NetAdapterBinding -Name $adapter.Name" in fix_permissions)
    disable_ipv6 = read("scripts/Disable-IPv6.ps1")
    check("IPv6 helper handles scoped adapters and elevation honestly", "run this script from an elevated PowerShell session" in disable_ipv6 and "Wi-?Fi" in disable_ipv6 and "exit 1" in disable_ipv6)

    countries = ["us", "de", "nl", "uk", "ch", "se", "no", "fr", "jp", "ca", "au", "in", "kr", "sg", "br", "za", "it", "es", "hk", "nz"]
    config_errors = []
    for country in countries:
        pair_servers = []
        for suffix, protocol in (("", "udp"), ("-tcp", "tcp")):
            rel = f"scripts/{country}{suffix}.ovpn"
            path = ROOT / rel
            if not path.exists():
                config_errors.append(f"missing {rel}")
                continue
            text = path.read_text(encoding="utf-8")
            if f"proto {protocol}" not in text:
                config_errors.append(f"{rel} is not proto {protocol}")
            if "auth-user-pass\nblock-outside-dns" not in text.replace("\r\n", "\n"):
                config_errors.append(f"{rel} lacks auth-user-pass followed by block-outside-dns")
            if "<tls-crypt>" not in text or "tls-version-min" not in text:
                config_errors.append(f"{rel} lacks modern tls-crypt/tls-version-min config")
            server_match = re.search(r"verify-x509-name CN=([^\s]+)", text)
            if not server_match:
                config_errors.append(f"{rel} lacks pinned server certificate name")
            else:
                pair_servers.append(server_match.group(1))
        if len(pair_servers) == 2 and pair_servers[0] != pair_servers[1]:
            config_errors.append(f"{country} UDP/TCP configs use different servers: {pair_servers}")
    check("all 40 canonical country/protocol OpenVPN configs exist and are coherent", not config_errors, "; ".join(config_errors[:8]))
    downloader = read("scripts/Download-Configs.ps1")
    check("config downloader uses current OpenVPN 2.6 archive entries", "_2.6.ovpn" in downloader and "ovpn_$protocol" in downloader and "@('udp', 'tcp')" in downloader)
    check("config downloader writes backend-compatible canonical names", "DestinationName" in downloader and "-tcp" in downloader and "uk" in downloader and "gb" not in downloader)

    for rel, body in (("README.md", readme), ("docs/ARCHITECTURE.md", architecture), ("docs/COMMANDS.md", commands), ("docs/SETUP.md", read("docs/SETUP.md"))):
        check(f"{rel} uses NetworkProfile fallback event 10000", "10000" in body)
        check(f"{rel} uses NetworkProfile fallback event 10001", "10001" in body)
        check(f"{rel} removes stale NetworkProfile Type interface filtering", "Type=0" not in body and "Type=1" not in body and "interface type" not in body.lower())
        check(f"{rel} documents media-specific Wired/WLAN triggers", "15501" in body and "15500" in body and "8001" in body and "8003" in body)
        check(f"{rel} removes stale event IDs 100/101/11005/11006", not re.search(r"\b(?:11005|11006)\b", body) and "Event ID 100)" not in body and "Event ID 101)" not in body)
        check(f"{rel} documents managed OpenVPN ownership", "managed OpenVPN" in body.lower() or "managed openvpn" in body.lower())

    check("watchdog no longer uses loose SSID regex matching", "%TARGET_SSID%" not in read("scripts/watchdog.cmd") and "-match" not in read("scripts/watchdog.cmd"))
    wrapper_names = ["on-network-connect.cmd", "on-network-disconnect.cmd", "on-wifi-connect.cmd", "on-wifi-disconnect.cmd", "watchdog.cmd"]
    check("trigger wrapper logs are size-bounded", all("%%~zI GTR 1048576" in read("scripts/" + name) for name in wrapper_names))
    gitattributes = read(".gitattributes")
    check("Windows batch files check out with CRLF line endings", "*.cmd text eol=crlf" in gitattributes and "*.bat text eol=crlf" in gitattributes)

    parser_script = r'''
$files = @(
    'install.ps1',
    'scripts/nord.ps1',
    'scripts/target-network.ps1',
    'scripts/Register-Tasks.ps1',
    'scripts/Fix-Permissions.ps1',
    'scripts/Download-Configs.ps1',
    'scripts/test_target_network.ps1',
    'scripts/test_nord_ownership.ps1',
    'gui/nord-backend.ps1',
    'gui/nord-gui.ps1'
)
$bad = $false
foreach ($file in $files) {
    $tokens = $null
    $errors = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $file).Path, [ref]$tokens, [ref]$errors)
    if ($errors.Count -gt 0) {
        $bad = $true
        foreach ($parseError in $errors) {
            Write-Output ("{0}:{1}:{2}: {3}" -f $file, $parseError.Extent.StartLineNumber, $parseError.Extent.StartColumnNumber, $parseError.Message)
        }
    }
}
if ($bad) { exit 1 }
Write-Output "PowerShell parser validation passed"
'''
    parser_run = run_pwsh(parser_script)
    if parser_run is None:
        print("[SKIP] PowerShell parser/runtime validation: pwsh not found on PATH")
    else:
        check(
            "PowerShell parser accepts all PowerShell sources",
            parser_run.returncode == 0,
            (parser_run.stdout + parser_run.stderr).strip(),
        )

        target_run = pwsh_file_execution("scripts/test_target_network.ps1")
        check(
            "executable target-state truth table passes 26/26",
            target_run.returncode == 0 and "26 passed, 0 failed" in target_run.stdout,
            (target_run.stdout + target_run.stderr).strip(),
        )

        ownership_run = pwsh_file_execution("scripts/test_nord_ownership.ps1")
        check(
            "executable managed-ownership validation passes 20/20",
            ownership_run.returncode == 0 and "20 passed, 0 failed" in ownership_run.stdout,
            (ownership_run.stdout + ownership_run.stderr).strip(),
        )

    print(f"Static validation: {len(passes)} passed, {len(failures)} failed")
    print("Boundary: this validates repository logic, PowerShell syntax, and mocked decision/ownership behavior only; it is not Windows runtime, Task Scheduler, adapter, or real VPN connection proof.")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
