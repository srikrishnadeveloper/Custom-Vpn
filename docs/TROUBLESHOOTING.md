# Troubleshooting

## Connection issues

| Symptom | Likely cause | Fix |
|---|---|---|
| `OpenVPN not found` | OpenVPN missing or outside searched locations | install the community OpenVPN package and reboot |
| `Missing ...auth.txt` | credentials were never created | create `%USERPROFILE%\.nordvpn\auth.txt` with manual-setup service credentials on exactly two lines |
| `auth.txt must have username on line 1 and password on line 2` | malformed credential file | rewrite the file with service username on line 1 and password on line 2 |
| `Authentication failed` | wrong/expired service credentials | regenerate manual-setup credentials at <https://my.nordaccount.com> and update `auth.txt` |
| `No config for '<server>'` | `.ovpn` files missing | rerun the installer or copy configs into `%USERPROFILE%\.nordvpn\configs` |
| `Already running (PID ...)` | another `nord.ps1` invocation holds the application lock | wait for it to finish; stale non-PowerShell lock files are cleaned automatically |
| connection times out | blocked server/protocol or unavailable network | try `nord reconnect`, another country, or TCP |
| VPN connects but websites fail | route/DNS/adapter issue | run `nord health` and inspect the failing check |
| `Degraded (managed process is running without VPN route evidence)` | OpenVPN stayed alive but did not finish/retain route setup | run `nord health`; use `nord reconnect`; automation may restart it when a target network is active |
| `Connecting (managed process started; VPN routes are not ready yet)` persists beyond about a minute | initialization is stuck or server/network is unreachable | inspect the country OpenVPN log, then reconnect or try TCP/another country |

## Auto-connect issues

| Symptom | Likely cause | Fix |
|---|---|---|
| no automatic connection after plugging Ethernet | task missing/disabled, Wired/NetworkProfile event missed, or Ethernet is not physically `Up` | run `nord monitor`; wait up to five minutes for watchdog; inspect `connect.log` |
| no automatic connection on target WiFi | exact SSID mismatch or event missed | compare `netsh wlan show interfaces` with `target-ssid.txt`; wait for watchdog |
| VPN connects on the wrong WiFi | should not happen through current target-state logic | run `python3 scripts/validate_static.py` before committing; verify `target-ssid.txt` has no extra text |
| VPN stays connected after leaving target network | target WiFi or Ethernet fallback is still active, the tunnel was started manually, or the disconnect event was missed | verify both fallback states; wait for the source-aware watchdog only when the connection was automation-started |
| unrelated OpenVPN tunnel is still running | intentional ownership boundary | this automation disconnects only processes launched through its own `.nordvpn` config/auth/writepid boundary |
| managed VPN is not detected although `openvpn.exe` exists | process is unrelated or ownership state is stale | run `nord health`; if it is your automation's tunnel but ownership proof is missing, reconnect once with `nord us -tcp` |

## Upgrade migration note

Connections started before source-aware ownership existed have `unknown` source. They are preserved conservatively off-target because the evaluator cannot prove whether they were manual or automation-started. After upgrading, run `nord disconnect` once when safe, then reconnect normally; the new connection records `manual` or `automation` explicitly.

## Scheduled task issues

Inspect tasks:

```powershell
schtasks /query /tn "NordVPN-Ethernet-Connect" /fo list /v
schtasks /query /tn "NordVPN-WiFi-Connect" /fo list /v
schtasks /query /tn "NordVPN-Watchdog" /fo list /v
```

Repair missing/disabled tasks:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\Fix-Permissions.ps1 -Fix
```

Registration is truthful: `Register-Tasks.ps1` prints per-task failure details and exits nonzero if any task cannot be created. Do not treat a green final summary as proof unless the exit code is zero.

The Wired-AutoConfig and WLAN-AutoConfig lanes depend on their Windows services/logs being available. NetworkProfile `10000`/`10001` is the broad fallback lane, and the five-minute watchdog is the final recovery lane. Media-specific events are wake-up signals only; `target-network.ps1` still verifies live state before acting. The watchdog reconnects missing or degraded target-network VPN, avoids restarting young starting tunnels, disconnects automation-started VPN after target loss even when degraded, and deliberately preserves manually started or unknown-source connections.

## Health-check failures

| Failure | Meaning | Fix |
|---|---|---|
| Managed OpenVPN process is not running | informational when intentionally disconnected; no automation-owned tunnel is active | connect with `nord us -tcp` only when you intentionally want a manual tunnel, or wait for the watchdog on a target network |
| Internet is not reachable | physical/network connectivity issue | test without VPN, then reconnect |
| DNS not using a NordVPN resolver | possible DNS leak or adapter mismatch | inspect `.ovpn` `block-outside-dns` and TAP adapter DNS |
| IPv6 enabled | possible IPv6 leak | disable `ms_tcpip6` bindings as Administrator |
| VPN routes not found | tunnel did not finish route setup | reconnect; inspect the OpenVPN country log |
| Lock file is stale | previous PowerShell owner crashed | normally self-corrects on next connect; delete only after confirming the PID is gone |
| blocked-site check returns 403 | site blocks the VPN IP | reconnect for another IP or choose another server |

## Logs

| Log | Purpose |
|---|---|
| `%USERPROFILE%\.nordvpn\scripts\connect.log` | Ethernet connect evaluations |
| `%USERPROFILE%\.nordvpn\scripts\wifi-connect.log` | WiFi connect evaluations |
| `%USERPROFILE%\.nordvpn\scripts\disconnect.log` | Ethernet disconnect evaluations |
| `%USERPROFILE%\.nordvpn\scripts\wifi-disconnect.log` | WiFi disconnect evaluations |
| `%USERPROFILE%\.nordvpn\scripts\watchdog.log` | watchdog decisions |
| `%USERPROFILE%\.nordvpn\<server>-tcp.log` | OpenVPN connection output |

Useful commands:

```powershell
Get-Content "$env:USERPROFILE\.nordvpn\scripts\watchdog.log" -Tail 20
Get-Content "$env:USERPROFILE\.nordvpn\us-tcp.log" -Tail 30
```

## Recovery order

1. `nord status`
2. `nord health`
3. `nord monitor`
4. inspect trigger logs and OpenVPN log
5. `nord disconnect` then `nord us -tcp`
6. `Fix-Permissions.ps1 -Fix`
7. reboot if adapter/TAP state is corrupt

Do not kill every `openvpn.exe` process as a recovery step. That is exactly the unsafe behavior this version removed.
