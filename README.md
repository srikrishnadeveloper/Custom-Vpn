# NordVPN Auto-Connect for College Networks

Event-driven Windows automation that connects NordVPN when trusted college Ethernet or the configured target WiFi SSID is active, then cleans up automation-started tunnels when that network is gone. It uses Task Scheduler events instead of a resident tray agent, and it is careful not to kill unrelated OpenVPN processes.

## Why this exists

The NordVPN desktop app is always resident and requires manual connect/disconnect decisions. This project instead wakes only on network/logon/recovery events, verifies live state, and exits. There is no project-owned background process when no VPN is needed.

## Architecture

Network events are wake-up signals, not proof of network state. Wired-AutoConfig and WLAN-AutoConfig provide media-specific fast lanes, NetworkProfile `10000`/`10001` provides broad connect/disconnect fallback coverage, and `target-network.ps1` evaluates the actual adapter/SSID/managed-process state before every action. NetworkProfile `Type` is deliberately not used as an Ethernet-versus-WiFi filter because it is a profile classification field, not reliable physical-media truth.

```text
Wired 15501 / NetworkProfile 10000 / boot-logon-unlock
  -> on-network-connect.cmd
  -> target-network.ps1 -Mode connect-ethernet
  -> connect only when physical Ethernet is up and managed VPN is down

WLAN 8001 / NetworkProfile 10000 / boot-logon-unlock
  -> on-wifi-connect.cmd
  -> target-network.ps1 -Mode connect-wifi
  -> connect only when the exact target SSID is active and managed VPN is down

Wired 15500 / NetworkProfile 10001
  -> target-network.ps1 -Mode disconnect-ethernet

WLAN 8003 / NetworkProfile 10001
  -> target-network.ps1 -Mode disconnect-wifi

every 5 minutes
  -> target-network.ps1 -Mode watchdog
```

Disconnect logic is source-aware:

- if target WiFi or Ethernet fallback remains active, the VPN is preserved;
- if no target network remains and the tunnel was recorded as `automation`, it is disconnected;
- manual or unknown-source tunnels are preserved off-target so intentional manual VPN use is not destroyed;
- unrelated OpenVPN processes are never treated as proof of this automation's tunnel.

### Scheduled tasks

| Task | Triggers | Purpose |
|---|---|---|
| `NordVPN-Ethernet-Connect` | Wired `15501`, NetworkProfile `10000`, boot, logon, unlock | recover/connect on trusted Ethernet |
| `NordVPN-WiFi-Connect` | WLAN `8001`, NetworkProfile `10000`, boot, logon, unlock | recover/connect on exact target SSID |
| `NordVPN-Ethernet-Disconnect` | Wired `15500`, NetworkProfile `10001` | evaluate Ethernet loss |
| `NordVPN-WiFi-Disconnect` | WLAN `8003`, NetworkProfile `10001` | evaluate WiFi loss |
| `NordVPN-Watchdog` | every 5 minutes | final missed-event recovery lane |

Tasks run as the configured interactive user with `HighestAvailable`. This is deliberate: this implementation launches `openvpn.exe` directly, and direct OpenVPN route/TAP/DNS mutation requires elevated privileges on Windows. The installer therefore requires an administrator-capable account; it does not claim unprivileged Interactive Service operation. The application-level lock remains necessary because Task Scheduler `Parallel` does not serialize independent event tasks.

## Managed OpenVPN ownership

OpenVPN supports multiple concurrent processes. `nord.ps1` therefore:

- launches OpenVPN with `--writepid`;
- records PID, process start time, and source (`manual` or `automation`) in `openvpn-process.json`;
- inspects `Win32_Process.CommandLine` for this user's `.nordvpn` config/auth/writepid boundary;
- uses that managed-process boundary for ownership, health, event decisions, watchdog decisions, and disconnect;
- treats complementary `/1` OpenVPN-adapter routes as connection evidence only when no unrelated OpenVPN process makes route ownership ambiguous; process existence, WireGuard interfaces, or another OpenVPN process are never proof that this tunnel protects traffic.

It never kills every `openvpn.exe` process by image name.

## OpenVPN configs

The repository bundles 40 current OpenVPN 2.6 configs: 20 countries × UDP/TCP, using canonical backend names such as `us.ovpn` and `us-tcp.ovpn`. Each config:

- uses TLS 1.2+ with `tls-crypt`;
- pins a server certificate name with `verify-x509-name`;
- reads credentials with `auth-user-pass`;
- immediately follows that line with `block-outside-dns` to reduce Windows DNS leakage;
- uses current NordVPN public server entries. Bundled TCP currently uses firewall-friendly TCP port 80.

NordVPN retires and replaces servers over time. Refresh the canonical set on Windows with:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\Download-Configs.ps1 -Force
```

The downloader reads NordVPN's public archive, selects current OpenVPN 2.6 entries, inserts `block-outside-dns`, and writes exactly the filenames the backend expects.

Countries: `au`, `br`, `ca`, `ch`, `de`, `es`, `fr`, `hk`, `in`, `it`, `jp`, `kr`, `nl`, `no`, `nz`, `se`, `sg`, `uk`, `us`, `za`.

## Install

Install OpenVPN Community Edition first: <https://openvpn.net/community-downloads/>. Then open PowerShell as Administrator in the repository root:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

The interactive installer prompts for NordVPN **service credentials** (manual-setup username/password, not necessarily the account email), writes the exact target SSID, copies the canonical scripts/configs, restricts `auth.txt` permissions, disables IPv6 on Ethernet/WiFi adapter bindings, registers all five tasks, installs `nord.cmd`, and exits nonzero when important steps fail.

Non-interactive credentials are supported but visible to local process inspection while the installer runs:

```powershell
.\install.ps1 -NordUser "service-username" -NordPass "service-password" -WifiSSID "SSN"
```

Prefer the interactive prompt. Credentials are deliberately not forwarded through the elevation command line when the installer restarts itself as Administrator.

## Use

```cmd
nord status
nord us -tcp
nord us
nord de -tcp
nord list
nord disconnect
nord reconnect
nord health
nord monitor
nord monitor enable
nord monitor disable
```

`nord status` now distinguishes `down`, `starting`, `ready`, `ambiguous`, and `degraded`: `Connected` means the managed process exists and complementary `/1` VPN route evidence is present without multi-OpenVPN attribution ambiguity, while a young routeless process is `Connecting`, an ambiguous multi-OpenVPN state is `Unverifiable`, and an older routeless process is `Degraded`. Status does not perform an external IP lookup in ambiguous/degraded states. `nord health` runs process, internet, DNS, IPv6, route, lock-file, and site-reachability checks and exits nonzero when checks fail. Run connect/disconnect/reconnect from an elevated terminal because this implementation controls OpenVPN directly; `status`, `list`, health diagnostics, and monitor inspection are read-only.

## GUI utility

`gui/nord-gui.ps1` is a compact WinForms operator utility, not a second backend. After installation, launch it with `%USERPROFILE%\.nordvpn\gui\nord-gui.bat`; during development it can also be launched from `gui\nord-gui.bat`. It provides:

- live structured backend status;
- connect/disconnect/reconnect;
- country and UDP/TCP selection;
- monitor enable/disable with real scheduled-task state;
- health-check output;
- credential and target-SSID settings;
- tray minimize.

The GUI relaunches itself elevated in a real STA PowerShell process because direct OpenVPN route mutation and stopping an elevated managed tunnel require elevation. It uses the canonical `nord.ps1` and leaves backend logic in one place.

## Repository validation

Linux/macOS/Windows validation that does **not** require a real VPN connection:

```bash
python3 scripts/validate_static.py
```

This parses the PowerShell sources, validates scheduler XML shape/event lanes/actions, checks documentation drift, verifies all 40 configs, runs a mocked 26-case target-state truth table, and runs a 20-case managed-process ownership/tunnel-state harness. It is not Windows runtime, Task Scheduler, adapter, or real VPN connection proof; final validation must happen on the target Windows machine.

## Security boundaries and limitations

- `auth.txt` is plaintext because OpenVPN `--auth-user-pass` requires it. The installer restricts it to the current user, SYSTEM, and Administrators, but it is not secret-manager-grade protection.
- Any physical Ethernet connection is treated as trusted campus Ethernet in this product's explicit scope; Ethernet has no SSID equivalent. WiFi is trusted only by exact SSID equality.
- Wired/WLAN fast-lane events depend on their Windows services/logs. NetworkProfile is the broad fallback, and the watchdog is the final recovery lane.
- `krunker.io` and `chatgpt.com` can return HTTP 403 on shared VPN/datacenter IP ranges. That is a site-level block, not proof that the tunnel is broken.
- This is not a firewall kill switch: it corrects process-versus-tunnel automation truth and reduces DNS/IPv6 leakage, but traffic can still use the physical path before a tunnel is established or after catastrophic tunnel loss until automation evaluates it.
- Windows runtime verification is still required after installation: plug/unplug Ethernet, join/leave the target SSID, inspect logs, and verify unrelated OpenVPN processes remain untouched.

## File structure

```text
Custom-Vpn/
├── install.ps1
├── state-proof.txt                  # historical proof snapshot, superseded by current validation
├── scripts/
│   ├── nord.ps1                     # canonical backend
│   ├── nord.cmd                     # CLI/monitor wrapper
│   ├── target-network.ps1           # central network-state evaluator
│   ├── Register-Tasks.ps1           # truthful Task Scheduler registration
│   ├── Fix-Permissions.ps1          # diagnostics/repair checks
│   ├── Download-Configs.ps1         # canonical config refresh
│   ├── Disable-IPv6.ps1             # adapter binding helper
│   ├── validate_static.py           # executable repository validation
│   ├── test_target_network.ps1      # 26-case mocked target-state harness
│   ├── test_nord_ownership.ps1      # 20-case managed-process ownership harness
│   ├── on-network-connect.cmd       # thin trigger wrappers
│   ├── on-network-disconnect.cmd
│   ├── on-wifi-connect.cmd
│   ├── on-wifi-disconnect.cmd
│   ├── watchdog.cmd
│   └── *.ovpn                       # 40 canonical OpenVPN 2.6 configs
├── gui/
│   ├── nord-gui.ps1                 # compact operator utility
│   ├── nord-gui.bat                 # launcher
│   ├── nord-backend.ps1             # compatibility wrapper to canonical backend
│   └── nord-version.ps1
└── docs/
```

See [docs/SETUP.md](docs/SETUP.md), [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md), [docs/COMMANDS.md](docs/COMMANDS.md), and [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) for operator details.
