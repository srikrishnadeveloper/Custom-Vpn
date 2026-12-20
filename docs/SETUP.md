# NordVPN Auto-Connect — Windows Setup Guide

Clean install guide for Windows 10/11. The installer is the canonical path; do not copy stale task XML from this document into Task Scheduler.

## 1 — Install OpenVPN

Download the community installer:

```
https://openvpn.net/community-downloads/
```

Run the installer, accept the defaults, and reboot after installation. The automation also checks common per-user/PATH locations, but the default `C:\Program Files\OpenVPN\bin\openvpn.exe` is the least surprising setup.

## 2 — Get NordVPN service credentials

1. Go to <https://my.nordaccount.com>
2. Sign in
3. Open **Services → NordVPN → Manual setup**
4. Copy the **service username** and **service password**

These are manual-setup service credentials, not necessarily your Nord account email address. OpenVPN reads them from plaintext `%USERPROFILE%\.nordvpn\auth.txt` because that is what `--auth-user-pass` requires. Treat the file as a local secret; do not commit it, share it, or store it in the repository.

## 3 — Run the installer

Open PowerShell as Administrator in the repository root and run:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

The installer:

- creates `%USERPROFILE%\.nordvpn`
- copies the 40 canonical `.ovpn` configs, canonical `nord.ps1`, `target-network.ps1`, thin `.cmd` trigger wrappers, and task repair script
- writes `auth.txt` if credentials are supplied or entered, then restricts it with `icacls` to the current user, SYSTEM, and Administrators
- writes the exact target WiFi SSID to `target-ssid.txt`
- disables IPv6 on adapters to reduce tunnel leakage
- registers the five scheduled tasks through `scripts/Register-Tasks.ps1`
- installs `C:\Windows\nord.cmd` when administrator rights allow it
- exits nonzero when important steps failed

You can pass parameters non-interactively, but command-line credentials can be visible to local process inspection while the installer runs:

```powershell
.\install.ps1 -NordUser "service-username" -NordPass "service-password" -WifiSSID "SSN"
```

Omit `-NordUser`/`-NordPass` if you prefer the interactive secure-string prompt. If the installer has to elevate itself, credentials are intentionally not forwarded through the elevation command line; enter them again in the elevated installer or start PowerShell elevated first.

## 4 — Verify installed layout

Expected layout:

```
%USERPROFILE%\.nordvpn\
├── auth.txt
├── target-ssid.txt
├── nord.ps1
├── configs\
│   ├── us-tcp.ovpn
│   └── ... other country configs
├── scripts\
│   ├── target-network.ps1
│   ├── Register-Tasks.ps1
│   ├── Fix-Permissions.ps1
│   ├── Disable-IPv6.ps1
│   ├── Download-Configs.ps1
│   ├── on-network-connect.cmd
│   ├── on-network-disconnect.cmd
│   ├── on-wifi-connect.cmd
│   ├── on-wifi-disconnect.cmd
│   └── watchdog.cmd
└── gui\
    ├── nord-gui.ps1
    ├── nord-gui.bat
    └── nord-version.ps1
```

`auth.txt` must contain exactly the service username on line 1 and service password on line 2. `target-ssid.txt` must contain only the exact target WiFi SSID on its first non-empty line.

## 5 — Understand what gets registered

The tasks use media-specific events when available plus broader NetworkProfile fallback events:

| Task | Fast trigger | Fallback trigger | Purpose |
|---|---|---|---|
| `NordVPN-Ethernet-Connect` | Wired-AutoConfig `15501` | NetworkProfile `10000` | connect when physical Ethernet is up |
| `NordVPN-Ethernet-Disconnect` | Wired-AutoConfig `15500` | NetworkProfile `10001` | evaluate Ethernet loss |
| `NordVPN-WiFi-Connect` | WLAN-AutoConfig `8001` | NetworkProfile `10000` | connect when exact target SSID is active |
| `NordVPN-WiFi-Disconnect` | WLAN-AutoConfig `8003` | NetworkProfile `10001` | evaluate target WiFi loss |
| `NordVPN-Watchdog` | every 5 minutes | — | recover missed connects and disconnect only automation-started off-target tunnels |

Both connect tasks also include boot, logon, and session-unlock recovery triggers; those are recovery opportunities, not proof of network state.

Network events are wake-up signals, not truth. Every wrapper invokes `target-network.ps1`, which checks the live physical Ethernet state, exact active WiFi SSID, managed OpenVPN state, and recorded connection source before acting. That evaluator preserves the tunnel if either target WiFi or Ethernet fallback remains active, and it preserves manual/unknown-source tunnels even when the target network is absent.

Ethernet cannot be tied to an SSID. In this product's explicit scope, any physical Ethernet connection is treated as the trusted campus Ethernet network; wireless is trusted only when the active SSID exactly matches `target-ssid.txt`.

## 6 — Verify operation

From Command Prompt or PowerShell:

```
nord list
nord monitor
nord status
nord health
```

Then test the real state transitions:

1. Plug in Ethernet and wait about 15 seconds; `nord status` should become `Connected` if the network is usable and credentials are valid.
2. Disconnect Ethernet, connect to the exact target WiFi SSID, and wait about 15 seconds; `nord status` should remain or become `Connected`.
3. Disconnect both target networks; the next disconnect event or watchdog evaluation should stop only automation-started managed OpenVPN processes while preserving manually started tunnels.
4. Reconnect a target network; the watchdog should recover within five minutes even if an event is missed.

## 7 — Repair checks

Run the repository/static validation before committing code changes:

```bash
python3 scripts/validate_static.py
```

On Windows, inspect the actual installation with:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.nordvpn\scripts\Fix-Permissions.ps1"
```

Attempt repairs with:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.nordvpn\scripts\Fix-Permissions.ps1" -Fix
```

Static validation now covers 24 target-state cases and 18 ownership/tunnel-state cases, but it is not Windows runtime proof. The final proof is the physical plug/unplug and SSID connect/disconnect test on the target Windows machine.

## 8 — Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `OpenVPN not found` | OpenVPN missing or installed outside searched locations | Install the community OpenVPN package and reboot |
| `Missing ...auth.txt` | credentials were not supplied | create `auth.txt` with service credentials on exactly two lines |
| `Authentication failed` | wrong/expired service credentials | regenerate manual-setup credentials and update `auth.txt` |
| `No config for 'us'` | `.ovpn` files not copied | rerun the installer or copy configs into `%USERPROFILE%\.nordvpn\configs` |
| no automatic connection | task missing/disabled or event lane unavailable | run `Fix-Permissions.ps1 -Fix`; watchdog should still recover within five minutes |
| VPN does not disconnect after target loss | another target fallback is still active, the connection was manually started, or disconnect event was missed | verify Ethernet/target SSID state and wait for the source-aware watchdog |
| unrelated OpenVPN tunnel is still running | intentional ownership boundary | this automation only manages tunnels launched with its own `.nordvpn` config/auth/writepid boundary |
| `[FAIL] IPv6 is enabled` | adapter binding re-enabled | rerun installer or disable `ms_tcpip6` as Administrator |

## 9 — Logs

| Log | Contents |
|---|---|
| `%USERPROFILE%\.nordvpn\scripts\connect.log` | Ethernet-connect trigger evaluations |
| `%USERPROFILE%\.nordvpn\scripts\wifi-connect.log` | WiFi-connect trigger evaluations |
| `%USERPROFILE%\.nordvpn\scripts\disconnect.log` | Ethernet-disconnect trigger evaluations |
| `%USERPROFILE%\.nordvpn\scripts\wifi-disconnect.log` | WiFi-disconnect trigger evaluations |
| `%USERPROFILE%\.nordvpn\scripts\watchdog.log` | watchdog evaluations |
| `%USERPROFILE%\.nordvpn\<country>-tcp.log` | OpenVPN connection output |

Inspect recent entries with:

```powershell
Get-Content "$env:USERPROFILE\.nordvpn\scripts\watchdog.log" -Tail 20
Get-Content "$env:USERPROFILE\.nordvpn\us-tcp.log" -Tail 20
```
