# NordVPN Auto-Connect — Quick Start

## Already installed

```powershell
nord status          # managed VPN status
nord health          # diagnostics
nord us -tcp         # connect using TCP
nord disconnect      # disconnect only this automation's managed OpenVPN process
nord reconnect       # reconnect to the last selected server
nord monitor         # inspect the five scheduled tasks
```

## Fresh machine

Use the installer rather than copying individual scripts:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

Then verify:

```powershell
nord list
nord monitor
nord health
```

See [SETUP.md](SETUP.md) for exact install behavior, credential requirements, trigger architecture, and physical plug/unplug verification.

## Files you may need to edit

| File | Purpose |
|---|---|
| `%USERPROFILE%\.nordvpn\auth.txt` | NordVPN manual-setup service username on line 1, service password on line 2 |
| `%USERPROFILE%\.nordvpn\target-ssid.txt` | exact target WiFi SSID on the first non-empty line |

Do not edit the `.cmd` trigger wrappers to change the SSID. They intentionally delegate to `target-network.ps1`, which reads `target-ssid.txt`.

## Useful commands

| Need | Command |
|---|---|
| Full diagnostics | `nord health` |
| Enable all auto-connect tasks | `nord monitor enable` |
| Disable all auto-connect tasks | `nord monitor disable` |
| Reconnect with a new IP | `nord reconnect` |
| Inspect logs | `Get-Content "$env:USERPROFILE\.nordvpn\scripts\watchdog.log" -Tail 20` |
| Repair installation/tasks | `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\Fix-Permissions.ps1 -Fix` |

## If something breaks

1. Run `nord health`.
2. Run `nord monitor` and confirm all five tasks are ready.
3. Check `%USERPROFILE%\.nordvpn\scripts\*.log` for the most recent trigger evaluation.
4. Confirm `target-ssid.txt` exactly matches the active SSID, including capitalization and spaces.
5. Confirm no unrelated OpenVPN tunnel is being mistaken for the managed tunnel — status intentionally reports only this automation's managed process.
6. Use [TROUBLESHOOTING.md](TROUBLESHOOTING.md) for symptom-specific fixes.
