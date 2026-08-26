# Security policy

## Reporting a vulnerability

Please **do not open a public issue** for a security problem.

Report it privately through GitHub's
[Security Advisories](https://github.com/maximilian-moore/aipocketscribe/security/advisories/new)
form. That creates a private thread visible only to the maintainer.

This is a hobby project maintained by one person, so there is no response-time
guarantee — but reports are read and taken seriously. Please include what you
found, how to reproduce it, and what an attacker could do with it.

## What is in scope

The backend is designed to be **exposed to the internet**, so the interesting
surface is:

- **Tenancy** — any way to read or modify another account's recordings, notes,
  to-dos or devices. Every user-owned row carries a `user_id` and every handler
  is supposed to filter on it. A gap here is the most serious thing you can find.
- **Authentication** — session cookie handling, the device pairing token path,
  password hashing, or the sign-in rate limiter.
- **The device ingest path** — `/ingest` and the `/device/*` endpoints accept
  uploads from a paired recorder.

## What is out of scope

- Anything requiring physical access to the ESP32 board. Wi-Fi credentials and
  the pairing token live in NVS, which is not encrypted; this is a known and
  accepted property of the hardware.
- Findings that depend on running with `COOKIE_SECURE=false` over plain HTTP.
  That setting exists so first-time setup works on a LAN, and
  [`docs/SETUP_GUIDE.md`](docs/SETUP_GUIDE.md) turns it on once HTTPS is live.
- Vulnerabilities in upstream dependencies with no PocketScribe-specific
  exploit path — report those upstream.

## Running it safely

- Put it behind HTTPS and set `COOKIE_SECURE=true` before exposing it.
- Leave `ALLOW_REGISTRATION=false` unless you genuinely want open sign-up.
- Keep `SECRET_KEY` out of the repo. `deploy/install.sh` generates one; changing
  it signs everyone out and invalidates every paired device.
- Back up `DATA_DIR`. It holds the audio, the transcripts and the database —
  treat those backups as sensitive, because they contain everything the device
  ever recorded.
