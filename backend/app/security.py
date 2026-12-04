"""Password hashing, session tokens and device-token hashing.

Deliberately stdlib-only. This backend runs on one small home server, and a
PBKDF2-HMAC-SHA256 hash at OWASP's recommended iteration count is stronger
than a mis-pinned bcrypt wheel that fails to build on an Ubuntu box at 23:00.
No native extension, no version drift, no surprises on `apt upgrade`.
"""
from __future__ import annotations

import base64
import hashlib
import hmac
import os
import secrets
from pathlib import Path

from .config import settings

# --- password hashing --------------------------------------------------------
_ALGO = "pbkdf2_sha256"
_ITERATIONS = 600_000          # OWASP 2023 guidance for PBKDF2-HMAC-SHA256
_SALT_BYTES = 16


def hash_password(password: str) -> str:
    """Return a self-describing hash: algo$iterations$salt$digest (all b64)."""
    salt = os.urandom(_SALT_BYTES)
    digest = hashlib.pbkdf2_hmac("sha256", password.encode(), salt, _ITERATIONS)
    return f"{_ALGO}${_ITERATIONS}${_b64(salt)}${_b64(digest)}"


def verify_password(password: str, stored: str) -> bool:
    """Constant-time check of `password` against a stored hash.

    Unknown/blank hashes return False rather than raising, so a half-migrated
    row can never be logged into.
    """
    try:
        algo, iters, salt_b64, digest_b64 = (stored or "").split("$")
        if algo != _ALGO:
            return False
        expected = _unb64(digest_b64)
        actual = hashlib.pbkdf2_hmac(
            "sha256", password.encode(), _unb64(salt_b64), int(iters), dklen=len(expected)
        )
    except (ValueError, TypeError):
        return False
    return hmac.compare_digest(actual, expected)


def needs_rehash(stored: str) -> bool:
    """True when a stored hash predates the current algorithm/cost settings.

    Anything unparseable counts as "needs rehashing" rather than raising: this
    runs on the success path of a sign-in, and a hash from some other tool
    should not turn a valid login into a 500.
    """
    try:
        algo, iters, _, _ = (stored or "").split("$")
        return algo != _ALGO or int(iters) < _ITERATIONS
    except (ValueError, TypeError):
        return True


# --- server secret -----------------------------------------------------------
_secret_file = Path(settings.data_dir) / ".session_secret"


def server_secret() -> bytes:
    """Stable per-install secret used to sign sessions and hash device tokens.

    SECRET_KEY wins when set (useful if you ever run more than one container);
    otherwise it is generated once and persisted next to the database so
    sessions and device tokens survive restarts and redeploys.
    """
    if settings.secret_key:
        return settings.secret_key.encode()
    if _secret_file.exists():
        return _secret_file.read_bytes()
    sec = secrets.token_bytes(32)
    _secret_file.parent.mkdir(parents=True, exist_ok=True)
    _secret_file.write_bytes(sec)
    try:
        _secret_file.chmod(0o600)
    except OSError:
        pass
    return sec


# --- device tokens -----------------------------------------------------------
def new_device_token() -> str:
    """A pairing token the user types into the device's captive portal.

    43 URL-safe chars — long enough to be unguessable, short enough to retype
    from a phone screen if the copy-paste goes wrong.
    """
    return secrets.token_urlsafe(32)


def hash_device_token(token: str) -> str:
    """Keyed hash, so a stolen database still cannot be used to talk to /ingest."""
    return hmac.new(server_secret(), token.encode(), hashlib.sha256).hexdigest()


# --- API keys (MCP / agent access) -------------------------------------------
def new_api_key() -> str:
    """A secret token for MCP clients and AI agents (psk_live_...)."""
    return f"psk_live_{secrets.token_urlsafe(32)}"


def hash_api_key(key: str) -> str:
    """Keyed hash for storing API keys securely."""
    return hmac.new(server_secret(), key.encode(), hashlib.sha256).hexdigest()



# --- session tokens ----------------------------------------------------------
def issue_session(user_id: int, token_version: int, ttl_days: int | None = None) -> str:
    """Signed, self-contained session cookie value: user.expiry.version.sig

    `token_version` is copied from the user row, so bumping it there (password
    change, "sign out everywhere", account disabled) invalidates every cookie
    already handed out without needing a session table.
    """
    import time

    ttl = ttl_days if ttl_days is not None else settings.session_days
    exp = int(time.time()) + ttl * 86400
    payload = f"{user_id}.{exp}.{token_version}"
    return f"{payload}.{_sign(payload)}"


def read_session(token: str | None) -> tuple[int, int] | None:
    """Return (user_id, token_version) for a valid, unexpired token, else None."""
    import time

    if not token:
        return None
    try:
        user_id, exp, version, sig = token.rsplit(".", 3)
        payload = f"{user_id}.{exp}.{version}"
    except ValueError:
        return None
    if not hmac.compare_digest(sig, _sign(payload)):
        return None
    try:
        if int(exp) < time.time():
            return None
        return int(user_id), int(version)
    except ValueError:
        return None


def _sign(payload: str) -> str:
    return hmac.new(server_secret(), payload.encode(), hashlib.sha256).hexdigest()


# --- helpers -----------------------------------------------------------------
def _b64(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).decode().rstrip("=")


def _unb64(text: str) -> bytes:
    return base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))
