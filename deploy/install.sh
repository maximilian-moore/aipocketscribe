#!/usr/bin/env bash
# PocketScribe — first-time setup on a Debian/Ubuntu home server.
#
#   git clone <repo> ~/pocketscribe && cd ~/pocketscribe
#   ./deploy/install.sh
#
# Installs Docker if it is missing, writes backend/.env with generated secrets,
# builds the image and starts the stack. Safe to re-run: it never overwrites an
# existing .env, and every step checks before it acts.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="$REPO_DIR/backend/.env"

say()  { printf '\n\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

[[ $EUID -eq 0 ]] && warn "running as root — the stack will work, but you don't need to."

# --- 1. Docker ---------------------------------------------------------------
if ! command -v docker >/dev/null 2>&1; then
  say "Installing Docker from get.docker.com"
  curl -fsSL https://get.docker.com | sudo sh
  sudo usermod -aG docker "$USER" || true
  warn "You were added to the 'docker' group. Log out and back in, then re-run this script."
  exit 0
fi
docker compose version >/dev/null 2>&1 || die "The Docker Compose v2 plugin is missing. Install docker-compose-plugin."
say "Docker $(docker --version | cut -d' ' -f3 | tr -d ,) is ready"

# --- 2. Configuration --------------------------------------------------------
gen() { openssl rand -base64 32 2>/dev/null | tr -d '\n=+/' | cut -c1-32; }

if [[ -f "$ENV_FILE" ]]; then
  say "Keeping the existing backend/.env (delete it if you want a fresh one)"
else
  say "Writing backend/.env"
  read -rp "  Admin email for the first account [admin@localhost]: " ADMIN_EMAIL
  ADMIN_EMAIL="${ADMIN_EMAIL:-admin@localhost}"
  read -rp "  Public domain, if you have one (blank = LAN only): " PS_DOMAIN

  ADMIN_PASSWORD="$(gen)"
  SECRET_KEY="$(gen)"

  # Deliberately left false even when a domain was given. COOKIE_SECURE=true
  # tells the browser to send the session cookie over HTTPS only, so signing in
  # at http://<lan-ip>:8080 would appear to succeed and then bounce straight
  # back to the login screen. You sign in on the LAN first, confirm everything
  # works, and step 4 of docs/SETUP_GUIDE.md turns it on once HTTPS is live.
  COOKIE_SECURE=false

  sed -e "s|^SECRET_KEY=.*|SECRET_KEY=$SECRET_KEY|" \
      -e "s|^ADMIN_EMAIL=.*|ADMIN_EMAIL=$ADMIN_EMAIL|" \
      -e "s|^ADMIN_PASSWORD=.*|ADMIN_PASSWORD=$ADMIN_PASSWORD|" \
      -e "s|^COOKIE_SECURE=.*|COOKIE_SECURE=$COOKIE_SECURE|" \
      "$REPO_DIR/backend/.env.example" > "$ENV_FILE"
  chmod 600 "$ENV_FILE"

  cat <<EOF

  ------------------------------------------------------------
   Your dashboard login (also saved in backend/.env):
     email:    $ADMIN_EMAIL
     password: $ADMIN_PASSWORD
   Change it after your first sign-in.
  ------------------------------------------------------------

EOF
  [[ -n "$PS_DOMAIN" ]] && echo "PS_DOMAIN=$PS_DOMAIN" >> "$REPO_DIR/.env"
fi

# --- 3. Firewall -------------------------------------------------------------
if command -v ufw >/dev/null 2>&1 && sudo ufw status 2>/dev/null | grep -q "Status: active"; then
  say "ufw is active — opening what the stack needs"
  sudo ufw allow 8080/tcp comment 'PocketScribe (LAN + device sync)' >/dev/null
  if grep -q '^PS_DOMAIN=' "$REPO_DIR/.env" 2>/dev/null; then
    sudo ufw allow 80/tcp  comment 'Caddy ACME' >/dev/null
    sudo ufw allow 443/tcp comment 'Caddy HTTPS' >/dev/null
  fi
fi

# --- 4. Build and start ------------------------------------------------------
say "Building the image (the first build takes a few minutes)"
cd "$REPO_DIR"
docker compose build

say "Starting"
if grep -q '^PS_DOMAIN=' "$REPO_DIR/.env" 2>/dev/null; then
  docker compose --profile https up -d
else
  docker compose up -d
fi

# --- 5. Wait for health ------------------------------------------------------
say "Waiting for the backend to report healthy"
for _ in $(seq 1 60); do
  if curl -fsS http://127.0.0.1:8080/health >/dev/null 2>&1; then
    LAN_IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
    say "Up."
    echo "  Open this in your browser now:"
    echo "      http://${LAN_IP:-localhost}:8080"
    echo "  and sign in with the email and password printed above."
    echo
    if grep -q '^PS_DOMAIN=' "$REPO_DIR/.env" 2>/dev/null; then
      DOMAIN="$(grep '^PS_DOMAIN=' "$REPO_DIR/.env" | cut -d= -f2)"
      echo "  Your public address will be:"
      echo "      https://$DOMAIN"
      echo "  Caddy needs a minute to get its certificate, and it only works"
      echo "  once your DNS and router port-forwarding are set up. Once that"
      echo "  address loads, set COOKIE_SECURE=true in backend/.env and run"
      echo "  'docker compose up -d' — see step 4 of docs/SETUP_GUIDE.md."
      echo
    fi
    echo "  The recorder syncs to the same address. Pair it under Settings -> Devices."
    echo
    echo "  Next: docs/SETUP_GUIDE.md walks through the rest step by step."
    exit 0
  fi
  sleep 2
done

die "The backend never came up. Check: docker compose logs backend"
