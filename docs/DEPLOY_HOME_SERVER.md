# Deploying on your home server

Goal: PocketScribe running on a Linux/Ubuntu box at home, reachable from
anywhere over HTTPS on your own domain, behind a login.

Everything here assumes Ubuntu 22.04 or later (or Debian 12). Adjust the
package manager and it works on anything else.

> This page is the condensed version, written for someone comfortable on a
> Linux box. If you would rather be walked through it one command at a time,
> with what to expect after each one, use
> [**SETUP_GUIDE.md**](./SETUP_GUIDE.md) instead — same result, more hand-holding.

---

## 1. The fast path

```bash
git clone <your-repo> ~/pocketscribe
cd ~/pocketscribe
./deploy/install.sh
```

The script installs Docker if it is missing, generates your secrets, writes
`backend/.env`, opens firewall ports, builds the image, starts the stack, and
waits until `/health` answers. It prints your admin login at the end.

It is safe to re-run: it never overwrites an existing `.env`.

Then open `http://<server-ip>:8080` and sign in. Skip to
[§4 Reaching it from the internet](#4-reaching-it-from-the-internet).

---

## 2. What you are running

```
              internet
                 │  HTTPS (443)
        ┌────────▼─────────┐
        │  Caddy or        │   automatic Let's Encrypt certificate
        │  Cloudflare      │   or an outbound-only tunnel
        └────────┬─────────┘
                 │  HTTP (8080, inside Docker's network)
        ┌────────▼─────────┐
        │  backend         │   FastAPI + dashboard + Whisper
        │  (one container) │
        └────────┬─────────┘
                 │
        ┌────────▼─────────┐   pocketscribe-data   ← back this up
        │  volumes         │   pocketscribe-models ← re-downloadable
        └──────────────────┘
```

The e-paper device talks to the **same URL** as your browser. On your LAN it
can use `http://<server-ip>:8080` directly; from outside the house it uses the
public HTTPS address.

### One worker, on purpose

The backend runs a single uvicorn worker. This is not an oversight:

- the processing queue is in-process (FastAPI `BackgroundTasks`), so a second
  worker would have a second queue that cannot see the first;
- the database is SQLite, which wants one writer;
- Whisper already saturates every core on one transcription, so a second
  worker would compete for the same CPU rather than add throughput.

For a handful of users recording a few notes a day, one worker is not close
to the limit.

---

## 3. Manual setup

If you would rather not run the script.

### 3.1 Docker

```bash
curl -fsSL https://get.docker.com | sudo sh
sudo usermod -aG docker $USER      # log out and back in afterwards
```

### 3.2 Configuration

```bash
cp backend/.env.example backend/.env
chmod 600 backend/.env
openssl rand -base64 32            # paste into SECRET_KEY
nano backend/.env
```

The settings that matter before first start:

| Setting | Why |
|---|---|
| `SECRET_KEY` | Signs session cookies and hashes device tokens. Set it explicitly so a restore from backup keeps working sessions. **Changing it later signs everyone out and invalidates every device token.** |
| `ADMIN_EMAIL` / `ADMIN_PASSWORD` | Your first account, created on first start. Leave the password blank and a strong one is generated and written to `DATA_DIR/initial-admin-password.txt`. |
| `COOKIE_SECURE` | `true` once you are behind HTTPS. Keep it `false` while testing over plain http on the LAN, or the browser will drop your session cookie. |
| `ALLOW_REGISTRATION` | Leave `false`. Add people from Settings → Users instead. |
| `TRANSCRIBE_ENGINE` | `local` for on-server Whisper — see [LOCAL_WHISPER.md](./LOCAL_WHISPER.md). |

### 3.3 Start

```bash
docker compose up -d --build       # first build takes several minutes
docker compose logs -f backend     # watch until it says "PocketScribe up"
curl localhost:8080/health
```

---

## 4. Reaching it from the internet

Two options. Pick one.

### Option A — Cloudflare Tunnel (recommended for home connections)

No open ports, no port forwarding, works behind CGNAT, and your home IP
address is never published. This is the right answer for most residential
internet.

1. In the [Cloudflare Zero Trust dashboard](https://one.dash.cloudflare.com/),
   go to **Networks → Tunnels → Create a tunnel**, pick **Cloudflared**, and
   name it.
2. Add a **public hostname**: your domain (e.g. `notes.example.com`), service
   type **HTTP**, URL `backend:8080`.
3. Copy the tunnel token.

```bash
echo "TUNNEL_TOKEN=eyJhIjoi..." >> .env
docker compose --profile tunnel up -d
```

Once `https://notes.example.com` actually loads, and **not before**, require
HTTPS for the session cookie:

```bash
sed -i 's/^COOKIE_SECURE=.*/COOKIE_SECURE=true/' backend/.env
docker compose up -d
```

Flipping it first is the classic way to lock yourself out: the LAN address is
still `http://`, so the browser accepts your login and then refuses to send the
cookie back, and you bounce to the login screen with no error to explain it.

Your domain must already be on Cloudflare's nameservers. Cloudflare terminates
TLS, so there is no certificate for you to manage.

> Cloudflare's free plan has a **100 MB request body limit**. The device
> uploads in chunks of at most `UPLOAD_CHUNK_BYTES` (firmware `config.h`, 128 KB
> — 64 KB on a board without PSRAM), so this never applies. Check it before
> raising that constant much further, and do not switch the firmware to
> single-shot uploads of long meetings.

### Option B — Your own ports, with Caddy

Full control, no third party in the path. Requires that your ISP does not
block ports 80/443 and does not put you behind CGNAT.

1. Point an `A` record for `notes.example.com` at your public IP. If that IP
   changes, use a dynamic-DNS updater.
2. Forward ports **80** and **443** on your router to the server. Port 80 is
   needed for the certificate challenge, not just redirects.

```bash
echo "PS_DOMAIN=notes.example.com" >> .env
docker compose --profile https up -d
```

Caddy obtains and renews the Let's Encrypt certificate itself. There is no
certbot and no renewal cron job to forget. It registers with Let's Encrypt
anonymously; to get expiry warnings by email, uncomment and fill in the
`email` line in `deploy/Caddyfile`.

Once `https://notes.example.com` loads — again, **not before** — require HTTPS
for the session cookie:

```bash
sed -i 's/^COOKIE_SECURE=.*/COOKIE_SECURE=true/' backend/.env
docker compose up -d
```

Getting a certificate wrong is rate-limited hard by Let's Encrypt — five
failures per hostname per hour, and the limit lasts a week. If your DNS is
not settled yet, uncomment the `acme_ca` staging line in `deploy/Caddyfile`
first, confirm it works, then comment it out again.

### Then close the direct port

Once either option works, stop publishing 8080 to the world:

```bash
echo "BIND_ADDR=127.0.0.1" >> .env    # or delete the ports: line entirely
docker compose up -d
sudo ufw delete allow 8080/tcp
```

Note that this also stops the device syncing over your LAN by IP — it will
need the public HTTPS URL instead, which is fine and arguably better.

---

## 5. Hardening

The stack is reasonable out of the box: passwords are PBKDF2-hashed with
600,000 iterations, sessions are HMAC-signed HTTP-only cookies, device tokens
are stored only as keyed hashes, and sign-in is rate-limited to 10 failures
per IP per 5 minutes. Beyond that:

```bash
# Firewall: allow only what you use
sudo ufw default deny incoming
sudo ufw allow ssh
sudo ufw allow 80,443/tcp        # only for Option B
sudo ufw enable

# Unattended security updates
sudo apt install unattended-upgrades
sudo dpkg-reconfigure -plow unattended-upgrades

# SSH keys only
sudo sed -i 's/^#*PasswordAuthentication.*/PasswordAuthentication no/' /etc/ssh/sshd_config
sudo systemctl restart ssh
```

Worth doing as well:

- **`chmod 600 backend/.env`** — it holds your API keys.
- **Turn off `ALLOW_REGISTRATION`** unless you genuinely want open sign-up.
  Anyone who can reach the URL can otherwise create an account.
- **Add Cloudflare Access** (Option A) if you want a second factor in front of
  the login. It is free for up to 50 users and enforces at the edge, so
  unauthenticated traffic never reaches your house.
- **Watch the logs occasionally**: `docker compose logs backend | grep -i "sign-in"`.

---

## 6. Backups

`pocketscribe-data` holds the database, your audio, and the session secret.
Losing it loses every note. `pocketscribe-models` is just cached Whisper
weights and re-downloads itself.

```bash
./deploy/backup.sh                    # -> ./backups/
./deploy/backup.sh /mnt/nas/backups   # somewhere off this machine
```

Nightly, via `crontab -e`:

```
30 3 * * * /home/YOU/pocketscribe/deploy/backup.sh /mnt/nas/backups >> /var/log/pocketscribe-backup.log 2>&1
```

The script uses SQLite's own backup API rather than copying the file, because
a plain `cp` taken mid-write produces an archive that restores into a corrupt
database. Restore instructions are printed at the end of every run.

**Test a restore before you need one.** A backup you have never restored is a
hypothesis.

---

## 7. Day-to-day

```bash
docker compose logs -f backend           # follow the logs
docker compose restart backend           # restart
docker compose ps                        # health status
docker stats                             # what Whisper is doing to your CPU

# Update to a new version
git pull && docker compose up -d --build

# Accounts, from the shell
docker compose exec backend python -m app.manage list-users
docker compose exec backend python -m app.manage reset-password you@example.com
docker compose exec backend python -m app.manage pair-device you@example.com
```

### Locked out?

`reset-password` above works without logging in. If the database has somehow
lost every admin:

```bash
docker compose exec backend python -m app.manage create-user you@example.com --admin
```

---

## 8. Running without Docker

`deploy/pocketscribe.service` is a systemd unit for running straight on the
host — worth it if you want Whisper talking to the CPU with no container
layer, or you simply do not want Docker on the box. Installation steps are in
the comments at the top of the file. You will need your own reverse proxy in
front (Caddy or nginx), since the unit binds to `127.0.0.1` only.

---

## 9. Troubleshooting

| Symptom | Cause |
|---|---|
| Login succeeds, then immediately bounces back to the login screen | `COOKIE_SECURE=true` while browsing over plain `http://`. The browser accepts the cookie and refuses to send it back. Set it `false` for LAN access, or use HTTPS. |
| `502` from Caddy | The backend is not healthy yet. Whisper's first-run model download takes minutes: `docker compose logs backend`. |
| Certificate never issues | Port 80 is not actually reaching the server. Check from *outside* your network — many routers do not loop back to your own public IP from inside. |
| Device syncs on the LAN but not remotely | Its stored backend URL is still `http://192.168.x.x:8080`. Re-provision it through the captive portal with the public HTTPS URL. |
| `database is locked` in the logs | Something else is writing to the SQLite file — usually a second container or a stray host process. Only one backend may hold it. |
| Notes are all the same canned text | `TRANSCRIBE_ENGINE` is still `mock`. See [LOCAL_WHISPER.md](./LOCAL_WHISPER.md). |
| Everyone is signed out after a redeploy | `SECRET_KEY` was empty and got regenerated. Set it explicitly in `backend/.env`. |
