# NordVPN Auto-Connect — Architecture

## Event Flow Diagram

Network events wake the automation; they do not prove network state by themselves. Wired-AutoConfig and WLAN-AutoConfig provide media-specific fast lanes, NetworkProfile `10000`/`10001` provides broad connect/disconnect fallback coverage, and `target-network.ps1` evaluates the live adapter/SSID/managed-process state before every action. NetworkProfile `Type` is deliberately not used as an interface-type filter because it is a profile classification field, not a reliable physical-media field.

```
Ethernet fast lane:  Wired-AutoConfig 15501 / 15500
WiFi fast lane:      WLAN-AutoConfig 8001 / 8003
Fallback lane:       NetworkProfile 10000 / 10001
Recovery lane:       boot + logon + SessionUnlock + 5-minute watchdog
             │
             ▼
     thin .cmd trigger wrapper
             │
             ▼
     target-network.ps1 mode
             │
             ├─ read exact active SSID from netsh output
             ├─ read Ethernet adapter up/down state
             ├─ read managed OpenVPN state through nord.ps1 status -JSON
             │
             ├─ connect-ethernet: Ethernet up + automation-actionable VPN absent/degraded ─► nord.ps1 us -tcp
             ├─ connect-wifi: exact target SSID + automation-actionable VPN absent/degraded ─► nord.ps1 us -tcp
             ├─ disconnect-*: no exact target WiFi or Ethernet fallback + automation-source VPN
             │                 ─► nord.ps1 disconnect (manual/unknown-source VPN is preserved)
             └─ watchdog: recover missing/degraded automation-owned target-network VPN; disconnect only automation-started
                           VPN off-target while preserving manual connections
             │
             ▼
     nord.ps1
       ├─ Acquire-Lock
       ├─ stop only existing managed OpenVPN process
       ├─ start OpenVPN hidden with --writepid
       ├─ wait for Initialization Sequence Completed
       └─ Release-Lock
```

## Scheduled Tasks

| Task Name | Trigger(s) | Action | Run As | Settings |
|---|---|---|---|---|
| `NordVPN-Ethernet-Connect` | Boot (30s delay), logon (15s delay), SessionUnlock, Wired-AutoConfig `15501`, NetworkProfile `10000` fallback | `on-network-connect.cmd` | Current user, HighestAvailable | Parallel, StartWhenAvailable |
| `NordVPN-WiFi-Connect` | Boot (30s delay), logon (15s delay), SessionUnlock, WLAN-AutoConfig `8001`, NetworkProfile `10000` fallback | `on-wifi-connect.cmd` | Current user, HighestAvailable | Parallel, StartWhenAvailable |
| `NordVPN-Ethernet-Disconnect` | Wired-AutoConfig `15500`, NetworkProfile `10001` fallback | `on-network-disconnect.cmd` | Current user, HighestAvailable | Parallel, StartWhenAvailable |
| `NordVPN-WiFi-Disconnect` | WLAN-AutoConfig `8003`, NetworkProfile `10001` fallback | `on-wifi-disconnect.cmd` | Current user, HighestAvailable | Parallel, StartWhenAvailable |
| `NordVPN-Watchdog` | Every 5 min, indefinite repetition | `watchdog.cmd` | Current user, HighestAvailable | Parallel, StartWhenAvailable |

`HighestAvailable` is deliberate rather than decorative. This implementation launches `openvpn.exe` directly; direct TAP/route/DNS mutation on Windows requires elevated privileges. OpenVPN's Interactive Service is the alternative unprivileged model, but this project does not currently implement the service named-pipe startup protocol, so claiming least-privilege operation would be false. The install target is therefore an administrator-capable personal Windows account.

## nord.ps1 Architecture

### Managed OpenVPN ownership

OpenVPN supports multiple concurrent processes. This automation therefore does not treat every `openvpn.exe` image as its own tunnel. `nord.ps1` launches OpenVPN with `--writepid`, records the child PID, process start time, and connection source (`manual` or `automation`) in `openvpn-process.json`, and inspects `Win32_Process.CommandLine` for this user's `.nordvpn` config/auth/writepid boundary. Ownership, health, watchdog decisions, and disconnect use that managed-process boundary. Process existence alone is not treated as protection: status evaluates route evidence and reports `down`, `starting`, `ready`, `ambiguous`, or `degraded`. Because adapter routes cannot be attributed to one of several concurrent OpenVPN processes, any unrelated OpenVPN process makes route evidence ambiguous; status reports `ambiguous`/unverifiable rather than claiming protection, and automation preserves rather than restart-loops because restarting cannot remove the ambiguity. WireGuard interfaces are not OpenVPN evidence. `connected` is true only in `ready`; a young routeless process is allowed a startup grace window, while an older routeless process is degraded and automation may restart it on a target network only when ownership is absent or explicitly automation-started; manual/unknown-source tunnels remain preserved. Unrelated OpenVPN processes are left running and do not suppress required auto-connect behavior. The watchdog uses the recorded source to avoid tearing down intentional manual off-target use.

### Lock Mechanism

```
Acquire-Lock
  │
  ├── Clean-StaleLock
  │     ├── Read PID from ~\.nordvpn\.nord.lock
  │     ├── If PID doesn't match a running powershell/pwsh process → delete lock
  │     └── If file is empty/non-numeric → delete lock
  │
  └── Retry loop (5 attempts, 200ms delay)
        ├── Open lock file with FileShare.None (exclusive write)
        ├── Write current PID to lock file
        └── On conflict:
              ├── Read existing PID
              ├── If existing PID is a valid powershell/pwsh → warn "Already running" and exit
              └── Else → delete stale lock and retry

Release-Lock
  ├── Verify lock file contains our PID
  └── Delete lock file
```

### Connect Flow

```
nord.ps1 <country> [-tcp]
  │
  ├── Validate action parameter (alphanumeric + hyphens only)
  ├── Read auth.txt (line 1 = username, line 2 = password)
  ├── Validate auth.txt — reject placeholder values and missing fields
  ├── Locate .ovpn config at ~\.nordvpn\configs\<country>[-tcp].ovpn
  ├── Locate openvpn.exe (checked paths):
  │     ├── C:\Program Files\OpenVPN\bin\openvpn.exe
  │     ├── C:\Program Files (x86)\OpenVPN\bin\openvpn.exe
  │     ├── ~\AppData\Local\OpenVPN\bin\openvpn.exe
  │     └── PATH fallback
  │
  ├── Acquire-Lock  (returns false if already running)
  ├── Disconnect-VPN (stop only the existing managed OpenVPN process)
  ├── Start OpenVPN hidden (WindowStyle.Hidden, CreateNoWindow)
  │     └── --config <file> --auth-user-pass <authfile> --log <file> --auth-nocache --writepid <pidfile>
  │
  └── Poll log file for status (1s intervals, 45s timeout):
        ├── "Initialization Sequence Completed" → success
        ├── "AUTH_FAILED" → kill process, print error
        ├── "FATAL:" / "Exiting due to fatal error" → kill process
        └── Timeout → print last 3 log lines, kill process
```

### Disconnect

```
Disconnect-VPN
  ├── enumerate Win32_Process rows for openvpn.exe
  ├── match this automation's config/auth/writepid command-line boundary
  ├── match PID + process start time recorded in openvpn-process.json
  ├── stop only those managed processes
  └── clear openvpn-process.json only when no managed process remains
```

### Tunnel-state truth

`status -JSON` exposes `connected`, `processRunning`, `tunnelState`, `ip`, and `source`. `connected` means `tunnelState=ready`; `processRunning` means the owned process exists. The external IP lookup is deliberately skipped when the process is already known to be routeless/ambiguous/degraded so the diagnostic does not add direct-network exposure.

### Health Checks (8 total)

| # | Check | Method | Pass Criteria |
|---|---|---|---|
| 1 | Process | `Get-ManagedOpenVpnProcesses` | pass when a managed tunnel is running; informational when intentionally disconnected |
| 2 | Internet | HTTP request to ipify.org, google.com, cloudflare.com | At least one succeeds |
| 3 | DNS | `Get-DnsClientServerAddress` on the OpenVPN adapter | `103.86.96.100` or `103.86.99.100` present; skipped when disconnected |
| 4 | IPv6 | `Get-NetAdapterBinding -ComponentID ms_tcpip6` | IPv6 disabled on Ethernet/WiFi; skipped when bindings cannot be evaluated |
| 5 | Routes | `Get-NetRoute` on the OpenVPN adapter | complementary `/1` VPN routes present; skipped when disconnected |
| 6 | Lock | Validate PID in lock file matches running process | Lock file is valid |
| 7 | krunker.io | curl GET with 8s timeout | HTTP 200 or 403 |
| 8 | chatgpt.com | curl GET with 8s timeout | HTTP 200 or 403 |

### Reconnect

```
Save-LastServer → writes JSON to ~\.nordvpn\.nord.last
  { "server": "us", "tcp": true }

Load-LastServer → reads JSON from ~\.nordvpn\.nord.last

nord reconnect
  ├── Load last server from .nord.last
  ├── Disconnect-VPN
  ├── Sleep 2s
  └── Connect to saved server with saved protocol
```

## Network Stack

### Routing

NordVPN servers are expected to push a `redirect-gateway def1` style route configuration. In the common OpenVPN implementation this creates complementary `/1` routes through the VPN interface instead of replacing the physical adapter's default route. This is server-pushed behavior, not locally hard-coded truth; physical verification should inspect the actual routes after connection.

### DNS

- TAP adapter DNS servers: `103.86.96.100` (primary), `103.86.99.100` (secondary) — NordVPN's non-logging DNS resolvers
- `block-outside-dns` directive in `.ovpn` config — blocks all DNS queries not directed at the TAP adapter on Windows
- Prevents DNS leaks even if an application bypasses the VPN interface

### IPv6

- IPv6 is **disabled** on physical Ethernet and Wi-Fi adapters via `Disable-NetAdapterBinding -ComponentID ms_tcpip6`
- Prevents IPv6 traffic from leaking outside the VPN tunnel (OpenVPN routes IPv4 only)
- TAP adapter retains IPv6 disabled by default

### Protocol

- **TCP** on port **80** in the current NordVPN OpenVPN 2.6 configs
- UDP uses the current NordVPN OpenVPN 2.6 config endpoint/port (currently port 53 for the bundled deterministic server choices)
- TCP is the default automation transport because restrictive campus networks commonly interfere with UDP

## Script Architecture

### nord.ps1 (Main)

| Aspect | Detail |
|---|---|
| Path | `~\.nordvpn\nord.ps1` |
| Purpose | Core VPN management — connect, disconnect, status, health, reconnect, list, monitor |
| Arguments | `<action> [tcp]` — action is a country code, `disconnect`, `status`, `health`, `reconnect`, `list`, or `monitor` |
| Configs location | `~\.nordvpn\configs\*.ovpn` (40 `.ovpn` files, 2 variants each: UDP + TCP) |
| Logs | `~\.nordvpn\<country>[-tcp].log` |
| Lock file | `~\.nordvpn\.nord.lock` (hidden, contains PID) |
| Last server | `~\.nordvpn\.nord.last` (hidden, JSON) |
| Auth file | `~\.nordvpn\auth.txt` (line 1 = username, line 2 = password) |

### nord.cmd (CLI Wrapper)

| Aspect | Detail |
|---|---|
| Path | `C:\Windows\nord.cmd` |
| Purpose | Provides `nord` command from any terminal |
| Structure | Batch `goto` dispatch |
| Special commands | `nord monitor` — checks task enabled status; `nord monitor enable` / `nord monitor disable` — toggles scheduled tasks |
| Passthrough | All other args forwarded to `powershell.exe -File nord.ps1 <args>` |

### target-network.ps1

| Aspect | Detail |
|---|---|
| Path | `~\.nordvpn\scripts\target-network.ps1` |
| Purpose | Central conservative network-state evaluator used by every trigger wrapper |
| Inputs | `connect-ethernet`, `disconnect-ethernet`, `connect-wifi`, `disconnect-wifi`, or `watchdog` mode |
| Network truth | exact active SSID from `netsh wlan show interfaces`, Ethernet adapter up/down state, and configured target SSID from `target-ssid.txt` |
| VPN truth | `nord.ps1 status -JSON`, filtered to this automation's managed OpenVPN process boundary and separated into `processRunning` plus route-evidenced `tunnelState` |
| Connect behavior | connect only when the target Ethernet/WiFi state is active and the managed VPN is down |
| Disconnect behavior | disconnect only automation-started VPN when no target WiFi and no Ethernet fallback remain; preserve VPN when either fallback is active and preserve manual/unknown-source tunnels off-target |
| Watchdog behavior | recover missing target-network VPN; disconnect automation-started VPN off-target; preserve manual or unknown-source connections |

### Thin trigger wrappers

| Script | Mode | Log |
|---|---|---|
| `on-network-connect.cmd` | `connect-ethernet` | `~\.nordvpn\scripts\connect.log` |
| `on-network-disconnect.cmd` | `disconnect-ethernet` | `~\.nordvpn\scripts\disconnect.log` |
| `on-wifi-connect.cmd` | `connect-wifi` | `~\.nordvpn\scripts\wifi-connect.log` |
| `on-wifi-disconnect.cmd` | `disconnect-wifi` | `~\.nordvpn\scripts\wifi-disconnect.log` |
| `watchdog.cmd` | `watchdog` | `~\.nordvpn\scripts\watchdog.log` |

The `.cmd` files intentionally contain no independent decision tree. They only record that a trigger fired and invoke the central evaluator. This keeps event behavior testable and prevents the previous duplication drift where each trigger implemented different fallback/SSID logic.

## Security

### Credential Storage

- Credentials stored in `~\.nordvpn\auth.txt` — **NordVPN service credentials** (username/password from NordAccount manual setup), **not** email/password
- File format: line 1 = manual-setup service username, line 2 = manual-setup service password
- `auth-nocache` flag passed to OpenVPN — prevents OpenVPN from caching credentials in memory after authentication

### OpenVPN Configuration

- 40 current OpenVPN 2.6 server configs (20 countries × TCP/UDP) in `~\.nordvpn\configs\`
- All configs include `block-outside-dns` immediately after `auth-user-pass` to prevent DNS leaks
- TLS 1.2+ minimum with `tls-crypt` (the control channel is encrypted before authentication)
- `remote-cert-tls server` — strict server certificate verification
- `verify-x509-name` — pins connection to a specific server certificate CN

### What is NOT stored in the repository

- No NordVPN credentials or auth.txt
- No `.nord.lock` or `.nord.last` files (user-local runtime state)
- No OpenVPN log files
- No private keys or certificates (CA cert is bundled in `.ovpn`; it's public)

### Notes

- Lock file contains only a PID (numeric, newline-terminated) — no secrets
- Log files contain OpenVPN connection output only — no credentials logged
- Tasks run as the configured interactive user rather than SYSTEM. Because OpenVPN is launched directly, they use `HighestAvailable`; on an administrator account the VPN process may therefore run with an elevated token.
