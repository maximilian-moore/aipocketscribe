# Setting up PocketScribe on your own server — step by step

This guide assumes you have never done this before. Every command is written
out in full, and after each one it says what you should see so you can tell
whether it worked.

**What you need before you start**

- A computer at home running Ubuntu (or Debian) Linux that stays switched on.
- Its address on your home network, e.g. `192.168.1.50`.
- The username and password (or SSH key) for that computer.
- Roughly 45 minutes. Most of it is waiting for things to download.

**A domain name is optional.** Steps 1–3 give you a working dashboard on your
home network. Step 4 is what makes it reachable from anywhere, and you only
need a domain for that part.

---

## Conventions used here

Lines that start with `$` are commands **you type**. Do not type the `$` itself.

```
$ whoami
max
```

Here you would type `whoami`, press Enter, and `max` is what the computer
printed back.

When a command needs something only you know, it appears in `ANGLE BRACKETS`,
like `<YOUR-SERVER-IP>`. Replace the whole thing, brackets included.

**If you get stuck**, jump to [Step 8: When something goes wrong](#step-8-when-something-goes-wrong).
Nothing here can break your server permanently.

---

## Step 1 — Connect to your server

Open the Terminal app on your own laptop:

- **macOS**: press `Cmd + Space`, type `Terminal`, press Enter.
- **Windows**: press the Start button, type `PowerShell`, press Enter.
- **Linux**: press `Ctrl + Alt + T`.

Now connect to your server. Replace `max` with your username on the server and
`192.168.1.50` with your server's address:

```
$ ssh you@192.168.1.50
```

The very first time, it asks something like:

```
The authenticity of host '192.168.1.50' can't be established.
ED25519 key fingerprint is SHA256:abc123...
Are you sure you want to continue connecting (yes/no/[fingerprint])?
```

Type `yes` and press Enter. This is normal and only happens once.

Then enter your password. **The screen will not move while you type** — no
dots, no stars. That is deliberate. Type it and press Enter.

You will know it worked because the prompt changes to show your server's name:

```
you@homeserver:~$
```

> **From here on, every command in this guide is typed into this SSH window**,
> not on your own laptop.

---

## Step 2 — Download PocketScribe onto the server

First make sure `git` is installed. Copy this whole line and press Enter:

```
$ sudo apt update && sudo apt install -y git
```

`sudo` means "do this as the administrator", so it will ask for your password
again. It prints a lot of text; that is fine. It is done when your prompt comes
back.

Now download the project:

```
$ git clone https://github.com/maximilian-moore/aipocketscribe.git ~/pocketscribe
```

You should see something ending in:

```
Resolving deltas: 100% (123/123), done.
```

Move into the folder you just downloaded. **Every remaining command assumes you
are in this folder.**

```
$ cd ~/pocketscribe
```

Check you are in the right place:

```
$ ls
```

You should see, among other things:

```
LICENSE  README.md  backend  dashboard  deploy  docs  firmware  tools
```

If instead you see `No such file or directory`, the download did not work —
scroll up and look for a red error message.

---

## Step 3 — Run the installer

One command does the whole setup:

```
$ ./deploy/install.sh
```

### 3a. It may install Docker first

Docker is the tool that runs PocketScribe. If your server does not have it, the
script installs it and then stops with:

```
[!] You were added to the 'docker' group. Log out and back in, then re-run this script.
```

This is expected, not an error. Do exactly that:

```
$ exit
```

You are back on your own laptop. Connect again and return to the folder:

```
$ ssh you@192.168.1.50
$ cd ~/pocketscribe
$ ./deploy/install.sh
```

### 3b. It asks you two questions

```
  Admin email for the first account [admin@localhost]:
```

Type the email address you want to log in with, e.g. `you@example.com`, and
press Enter. It does not send email anywhere — it is just your username.

```
  Public domain, if you have one (blank = LAN only):
```

- **If you own a domain** and want to reach this from outside your house, type
  it without `https://`, e.g. `notes.example.com`.
- **If you are not sure**, just press Enter. You can add it later.

### 3c. Write down your password

The script prints a box. **Copy the password out of it now** into your password
manager or a notes app:

```
  ------------------------------------------------------------
   Your dashboard login (also saved in backend/.env):
     email:    you@example.com
     password: Xk4mQp8vRn2wLt6y
   Change it after your first sign-in.
  ------------------------------------------------------------
```

If you lose it, Step 8 shows how to set a new one — nothing is unrecoverable.

### 3d. Wait for the build

```
==> Building the image (the first build takes a few minutes)
```

**This takes 5–15 minutes** and prints a great deal of text. It is downloading
the speech-recognition software. Leave the window alone; do not press `Ctrl+C`.

You are finished when you see:

```
==> Up.
  Open this in your browser now:
      http://192.168.1.50:8080
```

### 3e. Open the dashboard

On any device on your home network, open a browser and go to the address it
printed, e.g. `http://192.168.1.50:8080`.

Sign in with the email and password from step 3c.

**Change your password now**: click **Settings**, fill in the *Account* box, and
click *Change password*. Use something you will remember; it needs at least 10
characters.

> ### One more wait, the first time
> The very first start downloads the speech-recognition model — about
> 3.1 GB. Until it finishes, recordings will sit at "Processing". To watch it:
> ```
> $ docker compose logs -f backend
> ```
> Wait for a line containing `whisper model 'Systran/faster-whisper-large-v3' ready`. Press
> `Ctrl+C` to stop watching (this stops the *watching*, not the server).

**If you only wanted this on your home network, you are done.** Skip to
[Step 6: Connect your recorder](#step-6-connect-your-recorder).

---

## Step 4 — Reach it from anywhere

Right now the dashboard only works inside your house. To reach it from your
phone on mobile data, pick **one** of the two options below.

### Which one should I pick?

| | Option A: Cloudflare Tunnel | Option B: Your own ports |
|---|---|---|
| Change router settings? | **No** | Yes, port forwarding |
| Works behind any internet connection? | **Yes** | Not if your provider uses CGNAT |
| Is your home IP address published? | No | Yes |
| Difficulty | Easier | Harder |

**Pick Option A unless you have a specific reason not to.** It avoids the two
things that go wrong most often — router configuration and internet providers
that block incoming connections.

---

### Option A — Cloudflare Tunnel (recommended)

Your domain must be managed by Cloudflare. Adding a domain to Cloudflare's free
plan takes about 10 minutes and is done on their website.

**On your laptop, in a browser:**

1. Go to <https://one.dash.cloudflare.com/> and sign in.
2. In the left menu click **Networks**, then **Tunnels**.
3. Click **Create a tunnel** → choose **Cloudflared** → **Next**.
4. Name it `pocketscribe` → **Save tunnel**.
5. On the next screen it shows an install command containing a very long
   string of letters after `--token`. **That string is your token.** Copy just
   the token, not the whole command.
6. Scroll down to **Route Traffic**, and fill in:
   - **Subdomain**: `notes`
   - **Domain**: pick your domain from the dropdown
   - **Type**: `HTTP`
   - **URL**: `backend:8080`
7. Click **Save tunnel**.

**Back in your SSH window**, paste the token into the command below, replacing
`<YOUR-TOKEN>`:

```
$ echo "TUNNEL_TOKEN=<YOUR-TOKEN>" >> ~/pocketscribe/.env
```

Start the tunnel:

```
$ cd ~/pocketscribe
$ docker compose --profile tunnel up -d
```

Wait about a minute, then open `https://notes.example.com` in a browser.

When that page loads, continue to [Step 5](#step-5--lock-the-session-cookie-to-https).

---

### Option B — Your own domain and ports

**1. Point your domain at your home.**

Find your home's public address:

```
$ curl -4 ifconfig.me
```

It prints something like `84.132.55.10`. In your domain provider's control
panel, create an **A record**:

- **Name**: `notes`
- **Value**: the address you just got
- **TTL**: leave the default

> Most home internet addresses change every so often. If yours does, the site
> stops working until you update this record. Search your router's settings for
> "DynDNS" or "Dynamic DNS" to have it updated automatically.

**2. Forward ports 80 and 443 to your server.**

This part happens in your router's settings, and every router words it
differently. Look for **Port forwarding**, **NAT**, or **Virtual server**, and
create two rules pointing at your server's local address (`192.168.1.50`):

| External port | Internal port | Protocol | To |
|---|---|---|---|
| 80 | 80 | TCP | 192.168.1.50 |
| 443 | 443 | TCP | 192.168.1.50 |

Port 80 is required — it is how the security certificate is issued, not just
for redirects.

**3. Start it.**

```
$ cd ~/pocketscribe
$ echo "PS_DOMAIN=notes.example.com" >> .env
$ docker compose --profile https up -d
```

Give it 1–2 minutes to obtain its certificate, then open
`https://notes.example.com`.

You should see a padlock in the address bar. If instead you get a certificate
warning or the page never loads, see [Step 8](#step-8-when-something-goes-wrong).

---

## Step 5 — Lock the session cookie to HTTPS

**Only do this once `https://notes.example.com` actually loads.**

Until now the server allowed your login to travel over an unencrypted
connection, because that was the only way to sign in on your home network.
Now that HTTPS works, tell it to require encryption:

```
$ cd ~/pocketscribe
$ nano backend/.env
```

`nano` is a simple text editor inside the terminal. Use the arrow keys — the
mouse does not work here.

Find this line (press `Ctrl+W`, type `COOKIE_SECURE`, press Enter to jump to it):

```
COOKIE_SECURE=false
```

Change `false` to `true` so it reads:

```
COOKIE_SECURE=true
```

Save and exit:

1. `Ctrl+O` (letter O) then Enter — saves.
2. `Ctrl+X` — exits.

Apply it:

```
$ docker compose up -d
```

> **Important side effect:** from now on, signing in at
> `http://192.168.1.50:8080` will bounce you back to the login screen. That is
> the setting working as intended — your browser is refusing to send the login
> cookie over an unencrypted connection. **Use `https://notes.example.com`
> from now on**, at home and away.

---

## Step 6 — Connect your recorder

The recorder needs a **pairing token** — a long password that tells the server
which account its recordings belong to.

1. Open your dashboard and click **Settings**.
2. In the **Devices** box, type a name like `my recorder`.
3. Click **Pair a new device**.
4. A long string appears in a dashed box. **Copy it now** — it is shown once
   and never again. (Losing it is not a disaster; you just create another one.)

Now put it into the device:

1. Hold **Button B** (the PWR button) while switching the recorder on. It boots
   to its **Config** screen; press **Button B** again there to start its own
   Wi-Fi network, called `PocketScribe-Setup`.
   (Not Button A — that is the BOOT button, and holding it at power-on puts the
   board into USB flashing mode instead of starting the firmware.)
2. On your phone, join that network. Password: `pocket1234`.
3. A setup page opens by itself. If it does not, open a browser and go to
   `http://192.168.4.1`.
4. Tap **Configure Wi-Fi**, choose your home Wi-Fi, and enter its password.
5. Fill in the two extra boxes:
   - **Backend URL**: `https://notes.example.com`
     (or `http://192.168.1.50:8080` if you skipped step 4)
   - **Pairing token**: paste what you copied
6. Tap **Save**. The device restarts and joins your Wi-Fi.

Test it: press the record button, say something, then double-press to sync.
Within a minute or two the note appears in your dashboard.

---

## Step 7 — Two things to do before you forget

### 7a. Set up automatic backups

Your notes live only on this server. Set up a nightly backup:

```
$ crontab -e
```

If it asks which editor, type `1` and press Enter to choose nano.

Go to the very bottom of the file and add this line, replacing `max` with your
username:

```
30 3 * * * /home/you/pocketscribe/deploy/backup.sh >> /home/you/backup.log 2>&1
```

Save with `Ctrl+O`, Enter, then `Ctrl+X`.

That runs a backup every night at 3:30 am into `~/pocketscribe/backups/`,
keeping the most recent 14.

Test it right now rather than trusting it:

```
$ ~/pocketscribe/deploy/backup.sh
```

It should end with a line like `Done: 2.4M  /home/you/pocketscribe/backups/...`.

> **Backups on the same machine only protect you from mistakes, not from the
> machine dying.** If you have a NAS or a USB drive mounted, put the path at
> the end instead: `deploy/backup.sh /mnt/nas/backups`.

### 7b. Turn on automatic security updates

```
$ sudo apt install -y unattended-upgrades
$ sudo dpkg-reconfigure -plow unattended-upgrades
```

A blue screen appears. Press `Tab` to highlight **&lt;Yes&gt;**, then Enter.

---

## Step 8: When something goes wrong

### Useful commands

Run all of these from `~/pocketscribe`:

```
$ cd ~/pocketscribe
```

| What you want | Command |
|---|---|
| Is it running? | `docker compose ps` |
| What is it doing? | `docker compose logs -f backend` (`Ctrl+C` to stop watching) |
| Restart it | `docker compose restart backend` |
| Is it healthy? | `curl localhost:8080/health` |
| Update to the newest version | `git pull && docker compose up -d --build` |

### "I signed in and it threw me straight back to the login page"

Almost always `COOKIE_SECURE=true` combined with an `http://` address. Either
use your `https://` address, or set `COOKIE_SECURE=false` in `backend/.env`
(Step 5 explains how) and run `docker compose up -d`.

### "I forgot my password"

You can always reset it from the server:

```
$ cd ~/pocketscribe
$ docker compose exec backend python -m app.manage reset-password you@example.com
```

It asks for a new password twice. Nothing appears as you type — that is normal.

### "My notes all say the same thing about a quarterly report and Sarah"

That is the placeholder transcript, which means real transcription is off.
Check:

```
$ curl localhost:8080/health
```

If it says `"transcribe_engine":"mock"`, edit `backend/.env` (Step 5 shows how
to use nano), set `TRANSCRIBE_ENGINE=local`, then `docker compose up -d`.

### "A note is stuck on Processing"

On the first run the speech model is still downloading. Check with:

```
$ docker compose logs --tail 50 backend
```

If you see download progress, just wait. If you see an error, it will name the
problem.

### "The https address doesn't load, but the local one does"

Work through these in order:

1. **Is DNS pointing at you?** `curl -4 ifconfig.me` on the server, then check
   that your A record matches that number.
2. **Test from outside your house.** Many routers cannot reach your own public
   address from inside. Try it on your phone with Wi-Fi turned **off**.
3. **Check port forwarding** — both 80 and 443, both TCP, both pointing at the
   server's local address.
4. **Read Caddy's own explanation**: `docker compose logs caddy`.

### "The server ran out of disk space"

See what is using it:

```
$ df -h /
$ du -sh ~/pocketscribe/backups
```

Old backups are the usual culprit. Delete the oldest ones:

```
$ ls -t ~/pocketscribe/backups/*.tar.gz | tail -n +8 | xargs rm --
```

That keeps the newest 7.

### Starting completely over

This **deletes every note and recording**. Only do it if you mean it.

```
$ cd ~/pocketscribe
$ docker compose down -v
$ rm backend/.env
$ ./deploy/install.sh
```

---

## Adding other people later

Everyone gets their own account and sees only their own notes. Nobody can read
anybody else's.

1. Sign in and click **Settings**.
2. In the **Users** box, enter their email and a starting password (at least 10
   characters).
3. Leave *Make them an administrator* unticked unless they should be able to
   manage other people's accounts.
4. Click **Add user**, then tell them their password and ask them to change it.

They sign in at the same address and pair their own recorder from their own
Settings page.

> There is an `ALLOW_REGISTRATION` setting that lets anyone create their own
> account. Leave it off unless you truly want that — your dashboard is on the
> public internet, and anyone who finds the address could sign up.

---

## Where to go next

| Guide | What it covers |
|---|---|
| [`DEPLOY_HOME_SERVER.md`](./DEPLOY_HOME_SERVER.md) | The same ground in less detail, plus firewall hardening and running without Docker |
| [`USERS_AND_AUTH.md`](./USERS_AND_AUTH.md) | How accounts and device pairing work, and what is guaranteed |
| [`LOCAL_WHISPER.md`](./LOCAL_WHISPER.md) | Choosing a speech model, and what to do if transcription is slow |
| [`WIFI.md`](./WIFI.md) | Connecting the recorder to Wi-Fi in more detail |
