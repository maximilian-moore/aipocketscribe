"""Account, device and first-run bootstrap logic.

Kept out of main.py because it is the part you audit when you decide whether
it is safe to put this on the open internet.
"""
from __future__ import annotations

import logging
import re
import secrets
from pathlib import Path

from sqlmodel import Session, select

from .config import settings
from .db import adopt_orphan_rows, delete_user_categories, session_scope
from .models import ApiKey, Device, Note, Recording, Todo, User, now
from . import security, storage

log = logging.getLogger("pocketscribe.users")

_EMAIL = re.compile(r"^[^@\s]+@[^@\s]+\.[^@\s]+$")
MIN_PASSWORD_LEN = 10


class UserError(ValueError):
    """A problem the caller should show to the user verbatim."""


def normalise_email(email: str) -> str:
    return (email or "").strip().lower()


def validate_new_account(email: str, password: str) -> str:
    email = normalise_email(email)
    if not _EMAIL.match(email):
        raise UserError("that does not look like an email address")
    if len(password or "") < MIN_PASSWORD_LEN:
        raise UserError(f"password must be at least {MIN_PASSWORD_LEN} characters")
    return email


# --- users -------------------------------------------------------------------
def create_user(
    s: Session, email: str, password: str, *, is_admin: bool = False, display_name: str = ""
) -> User:
    email = validate_new_account(email, password)
    if s.exec(select(User).where(User.email == email)).first():
        raise UserError("an account with that email already exists")
    user = User(
        email=email,
        password_hash=security.hash_password(password),
        display_name=(display_name or email.split("@")[0]).strip()[:80],
        is_admin=is_admin,
    )
    s.add(user)
    s.flush()
    log.info("created user #%s <%s>%s", user.id, user.email, " (admin)" if is_admin else "")
    return user


def set_password(s: Session, user: User, password: str) -> None:
    if len(password or "") < MIN_PASSWORD_LEN:
        raise UserError(f"password must be at least {MIN_PASSWORD_LEN} characters")
    user.password_hash = security.hash_password(password)
    user.token_version += 1     # signs every existing session out
    s.add(user)


def authenticate(s: Session, email: str, password: str) -> User | None:
    """Return the user on a correct password, else None.

    A missing account still runs a hash so the response time does not reveal
    which emails exist.
    """
    user = s.exec(select(User).where(User.email == normalise_email(email))).first()
    stored = user.password_hash if user else security.hash_password("no-such-user")
    if not security.verify_password(password, stored):
        return None
    if user is None or not user.is_active:
        return None
    if security.needs_rehash(user.password_hash):
        user.password_hash = security.hash_password(password)
    user.last_login_at = now()
    s.add(user)
    return user


def delete_user(s: Session, user: User) -> None:
    """Delete an account's database rows.

    Files are NOT touched here. The caller removes them with
    storage.delete_user_data() *after* the transaction commits — deleting audio
    first would, on a failed commit, leave the rows intact and pointing at
    files that no longer exist.
    """
    delete_user_categories(s, user.id)
    for todo in s.exec(select(Todo).where(Todo.user_id == user.id)).all():
        s.delete(todo)
    for note in s.exec(select(Note).where(Note.user_id == user.id)).all():
        s.delete(note)
    for rec in s.exec(select(Recording).where(Recording.user_id == user.id)).all():
        s.delete(rec)
    for dev in s.exec(select(Device).where(Device.user_id == user.id)).all():
        s.delete(dev)
    s.delete(user)
    log.info("deleting user #%s <%s> and all their data", user.id, user.email)


def count_admins(s: Session) -> int:
    """Admins who could actually sign in right now."""
    return len(s.exec(select(User).where(User.is_admin == True, User.is_active == True)).all())  # noqa: E712


def is_last_usable_admin(s: Session, target: User) -> bool:
    """Would demoting, disabling or deleting `target` leave nobody able to administer?

    The check has to include `target.is_active`: count_admins() only counts
    admins who can sign in, so an *already disabled* admin is not among them.
    Comparing the count alone would refuse to demote or delete that account
    while claiming it is the last admin, which is both wrong and unfixable
    through the UI.
    """
    return target.is_admin and target.is_active and count_admins(s) <= 1


# --- devices -----------------------------------------------------------------
def create_device(s: Session, user: User, name: str = "AI PocketScribe") -> tuple[Device, str]:
    """Mint a pairing token. Returns (device, plaintext_token).

    The plaintext is the only copy — it is returned to the caller once and
    never stored, so a lost token is re-issued, not recovered.
    """
    token = security.new_device_token()
    device = Device(
        user_id=user.id,
        name=(name or "AI PocketScribe").strip()[:60],
        token_hash=security.hash_device_token(token),
        token_prefix=token[:6],
    )
    s.add(device)
    s.flush()
    return device, token


def device_for_token(s: Session, token: str) -> Device | None:
    """Resolve a pairing token to its device. This is the whole device-side
    authorisation check: the device it returns names the account the upload
    belongs to."""
    if not token:
        return None
    device = s.exec(
        select(Device).where(Device.token_hash == security.hash_device_token(token))
    ).first()
    if device is None or device.revoked:
        return None
    return device


# --- API keys (MCP / agent access) -------------------------------------------
def create_api_key(s: Session, user: User, name: str = "AI Agent") -> tuple[ApiKey, str]:
    """Mint a scoped API key for an AI assistant. Returns (api_key_row, plaintext_key)."""
    raw_key = security.new_api_key()
    api_key = ApiKey(
        user_id=user.id,
        name=(name or "AI Agent").strip()[:60],
        key_hash=security.hash_api_key(raw_key),
        key_prefix=raw_key[:14],  # e.g., "psk_live_a1b2..."
    )
    s.add(api_key)
    s.flush()
    log.info("user #%s minted API key %s... (%s)", user.id, api_key.key_prefix, api_key.name)
    return api_key, raw_key


def user_for_api_key(s: Session, key: str) -> User | None:
    """Resolve an API key to the active user that owns it."""
    if not key:
        return None
    k_hash = security.hash_api_key(key)
    api_key = s.exec(select(ApiKey).where(ApiKey.key_hash == k_hash)).first()
    if api_key is None or api_key.revoked:
        return None
    user = s.get(User, api_key.user_id)
    if user is None or not user.is_active:
        return None
    api_key.last_used_at = now()
    s.add(api_key)
    s.flush()
    return user


# --- first run ---------------------------------------------------------------
def bootstrap() -> None:
    """Make sure the install has an admin (and, if upgrading, keeps its data).

    Runs on every start; does nothing once an account exists. Each step commits
    before the next begins — SQLite allows one writer, and holding this
    transaction open across adopt_orphan_rows() deadlocks against itself.
    """
    with session_scope() as s:
        already_set_up = s.exec(select(User)).first() is not None

    if already_set_up:
        _warn_unused_legacy_token()
        return

    email = normalise_email(settings.admin_email) or "admin@localhost"
    password, generated = _bootstrap_password()

    with session_scope() as s:
        user = User(
            email=email,
            password_hash=security.hash_password(password),
            display_name=email.split("@")[0],
            is_admin=True,
        )
        s.add(user)
        s.flush()
        user_id = user.id

    adopt_orphan_rows(user_id)
    with session_scope() as s:
        _adopt_legacy_device(s, s.get(User, user_id))

    if generated:
        _announce_generated_password(email, password)
    else:
        log.info("created the first admin account <%s> from your .env", email)


def _bootstrap_password() -> tuple[str, bool]:
    """The first admin's password, and whether it had to be generated.

    ADMIN_PASSWORD is a new install and must meet the length rule. A legacy
    DASHBOARD_PASSWORD is honoured *whatever its length*: it is already the
    password its owner has been using, and silently swapping it for a random
    one during an upgrade would lock them out of their own notes — which is
    precisely what this path exists to prevent.
    """
    legacy = (settings.dashboard_password or "").strip()
    if legacy in ("change-me", "changeme"):
        legacy = ""     # the old default was never a real password

    if settings.admin_password:
        if len(settings.admin_password) >= MIN_PASSWORD_LEN:
            return settings.admin_password, False
        log.warning(
            "ADMIN_PASSWORD is shorter than %d characters; generating one instead",
            MIN_PASSWORD_LEN,
        )
    elif legacy:
        if len(legacy) < MIN_PASSWORD_LEN:
            log.warning(
                "Carrying over your old DASHBOARD_PASSWORD, which is shorter than "
                "the %d characters now required. Change it after signing in.",
                MIN_PASSWORD_LEN,
            )
        return legacy, False

    return secrets.token_urlsafe(12), True


def _warn_unused_legacy_token() -> None:
    """Say something when DEVICE_PAIRING_TOKEN is set but is not a live device.

    The token is only read during first-run bootstrap. Re-adopting it on every
    start would mean revoking a lost recorder in the dashboard lasted only
    until the next restart, so instead we explain why it is being ignored.
    """
    token = (settings.device_pairing_token or "").strip()
    if not token or token == "change-me":
        return
    with session_scope() as s:
        if device_for_token(s, token) is not None:
            return
    log.warning(
        "DEVICE_PAIRING_TOKEN is set in .env but matches no paired device. It is "
        "only used to migrate an install that has no accounts yet — it will not "
        "re-create a token you revoked. Pair from Settings -> Devices instead."
    )


def _adopt_legacy_device(s: Session, user: User | None = None) -> None:
    """Keep an already-paired device working across the upgrade.

    The old build authorised /ingest against a single DEVICE_PAIRING_TOKEN in
    .env. Register it against the new admin so the recorder in your pocket does
    not need re-pairing.

    Called ONLY from the first-run path. Calling it on every start would undo
    a revocation on the next restart.
    """
    token = (settings.device_pairing_token or "").strip()
    if not token or token == "change-me":
        return
    if device_for_token(s, token) is not None:
        return
    owner = user or s.exec(select(User).where(User.is_admin == True)).first()  # noqa: E712
    if owner is None:
        return
    s.add(Device(
        user_id=owner.id,
        name="Paired device (from DEVICE_PAIRING_TOKEN)",
        token_hash=security.hash_device_token(token),
        token_prefix=token[:6],
    ))
    log.info("registered the DEVICE_PAIRING_TOKEN from .env against <%s>", owner.email)


def _announce_generated_password(email: str, password: str) -> None:
    """Print the generated admin password loudly, and leave a copy on disk.

    Docker swallows startup logs the moment you detach, and being locked out
    of your own server on first boot is a miserable way to start.
    """
    path = Path(settings.data_dir) / "initial-admin-password.txt"
    try:
        path.write_text(
            f"AI PocketScribe first-run admin account\n\n"
            f"  email:    {email}\n"
            f"  password: {password}\n\n"
            f"Sign in, change the password, then delete this file.\n",
            encoding="utf-8",
        )
        path.chmod(0o600)
    except OSError as e:
        log.warning("could not write %s: %s", path, e)
    log.warning(
        "\n"
        "  ==========================================================\n"
        "   FIRST RUN — an admin account was created for you:\n"
        "     email:    %s\n"
        "     password: %s\n"
        "   Also saved to %s. Sign in, change it, delete that file.\n"
        "  ==========================================================",
        email, password, path,
    )
