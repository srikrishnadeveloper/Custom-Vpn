# NordVPN Auto-Connect — Command Reference

## nord.ps1 / nord.cmd Commands

| Command | Description | Example |
|---|---|---|
| `nord <country>` | Connect to a country server (auto UDP) | `nord us` |
| `nord <country> -tcp` | Connect using TCP protocol | `nord us -tcp` |
| `nord disconnect` | Disconnect only the managed OpenVPN process owned by this automation | `nord disconnect` |
| `nord status` | Show truthful down/starting/ready/degraded tunnel state plus IP only when route-ready | `nord status` |
| `nord list` | List available countries | `nord list` |
| `nord health` | Full 8-point health check | `nord health` |
| `nord reconnect` | Disconnect + reconnect to last server | `nord reconnect` |
| `nord monitor` | Show monitor status | `nord monitor` |
| `nord monitor enable` | Enable all 5 auto tasks | `nord monitor enable` |
| `nord monitor disable` | Disable all 5 auto tasks | `nord monitor disable` |

## Scheduled Tasks

| Task | Trigger | Action |
|---|---|---|
| NordVPN-Ethernet-Connect | Boot + logon + SessionUnlock + Wired-AutoConfig `15501` + NetworkProfile `10000` fallback | on-network-connect.cmd |
| NordVPN-WiFi-Connect | Boot + logon + SessionUnlock + WLAN-AutoConfig `8001` + NetworkProfile `10000` fallback | on-wifi-connect.cmd |
| NordVPN-Ethernet-Disconnect | Wired-AutoConfig `15500` + NetworkProfile `10001` fallback | on-network-disconnect.cmd |
| NordVPN-WiFi-Disconnect | WLAN-AutoConfig `8003` + NetworkProfile `10001` fallback | on-wifi-disconnect.cmd |
| NordVPN-Watchdog | Every 5 minutes | watchdog.cmd |

The `.cmd` wrappers do not independently decide network state. They invoke `target-network.ps1`, which checks the exact active SSID, physical Ethernet state, managed OpenVPN process presence, route-derived tunnel state, and connection source before connecting or disconnecting. Young starting tunnels are not restarted; older degraded routeless tunnels can be restarted on target networks only when they are automation-owned; manual/unknown-source tunnels are not replaced. Automatic disconnect uses process presence so a degraded automation-owned tunnel is still cleaned up off-target. Automatic disconnect applies only to explicit automation-started tunnels; manual/unknown-source tunnels are preserved off-target.

## Task Management Commands

```powershell
# Enable/disable individual tasks
schtasks /change /tn "NordVPN-Ethernet-Connect" /enable
schtasks /change /tn "NordVPN-Ethernet-Connect" /disable

# Run task manually
schtasks /run /tn "NordVPN-Ethernet-Connect"

# View task details
schtasks /query /tn "NordVPN-Ethernet-Connect" /fo list /v
```

## Log Files

| Log | Location | Contents |
|---|---|---|
| Connect | ~\.nordvpn\scripts\connect.log | Ethernet connect events |
| WiFi Connect | ~\.nordvpn\scripts\wifi-connect.log | WiFi connect events with SSID |
| Disconnect | ~\.nordvpn\scripts\disconnect.log | Ethernet disconnect events |
| WiFi Disconnect | ~\.nordvpn\scripts\wifi-disconnect.log | WiFi disconnect events |
| Watchdog | ~\.nordvpn\scripts\watchdog.log | Watchdog runs |
| OpenVPN | ~\.nordvpn\<country>-tcp.log | OpenVPN connection log |

## Health Check Output Legend

- `[PASS]` — Everything is working correctly
- `[FAIL]` — Something is broken
- `[WARN]` — Site-specific block (not a system issue)
