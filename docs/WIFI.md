# Connecting the device to Wi-Fi

The firmware uses a **captive-portal setup** (WiFiManager) — you never hard-code
credentials, and you can change networks later without reflashing.

## First-time setup
1. Power on the freshly flashed device. It boots to **Home**, showing
   `NEVER SYNCED` — it does **not** open the setup hotspot by itself. Ask for
   it in one of two ways:
   - **Menu route:** **Button A** → step to `Config` → **Button B**, then
     **Button B** again on the Config screen to start the hotspot.
   - **At power-on:** hold **Button B** (PWR) while switching the device on to
     boot straight to the Config screen, then press **Button B** to start the
     hotspot.

   > Not Button A. Button A is BOOT/GPIO0, a boot strap — holding it at
   > power-on puts the ESP32-S3 into USB download mode and the firmware never
   > runs at all.
2. On your **phone or laptop**, open Wi-Fi settings and join the network:
   - **Name:** `PocketScribe-Setup`
   - **Password:** `pocket1234`  *(change `SETUP_AP_PASSWORD` in `config.h` before building if you like)*
3. A **configuration page opens automatically** (if not, browse to `http://192.168.4.1`).
4. Tap **Configure Wi-Fi**, pick your home network, and enter its password.
5. Also fill in the two custom fields:
   - **Backend URL** — where your server runs, e.g. `http://192.168.1.20:8080`,
     or your public address, e.g. `https://notes.example.com`
   - **Pairing token** — generate one in the dashboard under
     **Settings → Devices → Pair a new device**. It is shown only once, so copy
     it before closing the page. Everything this device records lands in *that*
     account.
6. **Save.** The device reboots, joins your Wi-Fi, and shows the Home screen.

These settings are stored in flash (NVS) and reused on every boot.

## What "connected" looks like
The **Home** screen shows `Wi-Fi OK` and a battery %. If it can't reach the
backend, sync will say **No Wi-Fi** or fail — re-check the Backend URL and that
your server is running and reachable on the LAN.

## Changing networks or backend later
- **Moved house / new router / server IP changed:** a sync that cannot join any
  saved network shows `Wi-Fi connection not possible.` — press **A** there to
  jump to the Config screen, then **B** to start the setup hotspot. The device
  does **not** open the hotspot on its own. You can also get there any time via
  **Button A → `Config` → Button B**, or by **holding Button B (PWR) while
  powering the device on**.
- **Tip for a stable server address:** give your home server a **static/reserved
  IP** in your router, or a hostname, so the Backend URL doesn't drift.

## Reaching the dashboard away from home (optional, Phase 2)
Wi-Fi setup above puts the device and dashboard on your LAN. To open the
dashboard from anywhere, expose the backend on your own domain over HTTPS — a
**Cloudflare Tunnel** is the no-port-forwarding option (see `docker-compose.yml`
for the commented `cloudflared` service and `docs/` for setup).
