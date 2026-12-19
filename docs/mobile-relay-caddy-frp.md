# BotLoft Mobile Sync — Public HTTPS/WSS Relay (Caddy + frp)

BotLoft Mobile Sync normally connects over the local Wi-Fi LAN (`http://<LAN_IP>:19472`).  
To use BotLoft iOS away from home (4G/5G or another Wi-Fi network) **without running a separate relay daemon**, expose the desktop's loopback Mobile Sync port (`127.0.0.1:19472`) through an existing **Caddy + frp** reverse-tunnel VPS (for example, the same VPS running `link-harness-mcp`).

## Traffic Flow

```text
iPhone (LAN / 4G / 5G)
  ├─ 1. Probe LAN IP (1.8s timeout) ──► http://<DESKTOP_LAN_IP>:19472  (preferred on same Wi-Fi)
  └─ 2. Fallback HTTPS/WSS (4.5s)   ──► https://botloft.<VPS_IP_DASHED>.sslip.io
                                           │
                                           ▼ (TLS 443 via sslh / Caddy)
                                      VPS Caddy (127.0.0.1:8443 or :443)
                                           │ reverse_proxy (HTTP + WebSocket)
                                           ▼
                                      VPS frps (127.0.0.1:19472)
                                           │ TLS-encrypted frp tunnel (:7000)
                                           ▼
                                      Desktop frpc ──► BotLoft Desktop (127.0.0.1:19472)
```

- When on the same Wi-Fi, the iOS app automatically chooses direct LAN for lowest latency.
- When leaving Wi-Fi, the iOS app automatically falls back to `https://` + `wss://` through the configured `relayUrl`.
- No desktop router port forwarding or public IP is required.

---

## 1. VPS: Allow Port `19472` in `frps.toml`

Add `{ single = 19472 }` to `allowPorts` so `frps` binds the tunnel endpoint on VPS loopback only (`proxyBindAddr = "127.0.0.1"`):

```toml
bindAddr = "0.0.0.0"
bindPort = 7000
proxyBindAddr = "127.0.0.1"

auth.method = "token"
auth.token = "<YOUR_FRP_AUTH_TOKEN>"

transport.tls.force = true

# Existing link-harness port (e.g. 18000) + BotLoft Mobile Sync (19472)
allowPorts = [
  { single = 18000 },
  { single = 19472 },
]
```

Reload or restart `frps`:

```bash
sudo systemctl restart frps
```

---

## 2. VPS: Add HTTPS + WebSocket Site Block in `Caddyfile`

Add a site block for BotLoft using `sslip.io` (or your own domain pointing to the VPS).  
Disable response buffering (`flush_interval -1`) and read timeout (`read_timeout 0`) so long-lived WebSocket connections stay open:

```caddyfile
botloft.<VPS_IP_DASHED>.sslip.io {
    reverse_proxy 127.0.0.1:19472 {
        flush_interval -1
        transport http {
            read_timeout 0
        }
    }
}
```

> Example: for VPS IP `203.0.113.10`, the `sslip.io` hostname is `botloft.203-0-113-10.sslip.io`.  
> If your VPS runs `sslh` on `:443` forwarding TLS to Caddy on `127.0.0.1:8443`, keep your existing global `http_port 80` / `https_port 8443` options — Caddy will automatically obtain and renew the Let's Encrypt certificate for the new hostname.

Validate and reload Caddy:

```bash
sudo caddy validate --config /etc/caddy/Caddyfile
sudo systemctl reload caddy
```

---

## 3. Desktop: Add Proxy Entry in `frpc.toml`

Append a TCP proxy to your desktop `frpc.toml` (alongside any existing `link-harness` proxy):

```toml
[[proxies]]
name = "botloft-mobile-sync"
type = "tcp"
localIP = "127.0.0.1"
localPort = 19472
remotePort = 19472
```

Restart `frpc`, then verify from any external network:

```bash
curl -sS https://botloft.<VPS_IP_DASHED>.sslip.io/api/mobile/v1/health
```

Expected response:

```json
{"ok":true,"protocol":1,"name":"..."}
```

---

## 4. Configure BotLoft Desktop & iOS

1. **BotLoft Desktop**: Open **Settings → Mobile Sync**, turn on Mobile Sync, paste `https://botloft.<VPS_IP_DASHED>.sslip.io` into **Public HTTPS Relay (Optional)**, and click **Save**.
   - The pairing QR code and `botloft://pair?...` URI now automatically include `&relay=https%3A%2F%2F...`.
2. **BotLoft iOS**:
   - **New pairing**: Scan the QR code — both LAN hosts and the HTTPS relay are stored automatically.
   - **Already paired**: Open **Sync Settings → Public HTTPS Relay**, paste `https://botloft.<VPS_IP_DASHED>.sslip.io`, and tap **Save & Reconnect**.
   - The connection badge shows `LIVE · LAN` on local Wi-Fi and `LIVE · HTTPS RELAY` over cellular/remote networks.

---

## Security Notes

- **Transport encryption**: All public traffic is encrypted with HTTPS/WSS at Caddy, and the VPS-to-desktop tunnel uses `frp` TLS (`transport.tls.force = true`). Only `https://` relay URLs are accepted by Desktop and iOS (plain `http://` is rejected).
- **Authentication**: Every `/api/mobile/v1/*` endpoint (except `/health` and `/pair`) requires a per-device random Bearer token (`crypto.randomBytes(24)`).
- **Pairing protection**: Pairing tokens expire after 10 minutes and are single-use. Repeated invalid `/pair` attempts from the same IP are rate-limited (10 failures per 5-minute window → HTTP `429`).
- **Loopback exposure only**: `frps` binds port `19472` on `127.0.0.1`, so the raw HTTP port is never directly reachable from the public internet.
