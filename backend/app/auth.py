"""FastAPI auth dependencies.

Two doors into this backend, and they authorise the same way — by resolving a
credential to the *account* that owns the data:

  * the device presents `X-Device-Token` (a pairing token) on /ingest and
    /device/*, which resolves to a Device row and through it to a user;
  * a browser presents a signed session cookie on /api/*, which resolves to a
    user directly.

Both dependencies return a detached `User`/`Device`, and every handler filters
its queries on that account's id. Nothing here may return a user for a
credential it could not verify.
"""
from __future__ import annotations

import time
from collections import defaultdict, deque

from fastapi import Depends, Header, HTTPException, Request, Response

from .config import settings
from .db import session_scope
from .models import Device, User, now
from . import security, users

COOKIE_NAME = "ps_session"


# --- session cookie ----------------------------------------------------------
def set_session_cookie(response: Response, user: User) -> None:
    response.set_cookie(
        COOKIE_NAME,
        security.issue_session(user.id, user.token_version),
        httponly=True,               # JS can't read it, so XSS can't steal it
        samesite="lax",              # blocks cross-site POST/PATCH — our writes
        secure=settings.cookie_secure,
        max_age=settings.session_days * 86400,
        path="/",
    )


def clear_session_cookie(response: Response) -> None:
    response.delete_cookie(COOKIE_NAME, path="/")


# --- dependencies ------------------------------------------------------------
def current_user(request: Request) -> User:
    """The signed-in account, or 401. Belongs on every /api/* handler."""
    user = optional_user(request)
    if user is None:
        raise HTTPException(status_code=401, detail="login required")
    return user


def optional_user(request: Request) -> User | None:
    # 1. API key auth (MCP / AI Agent)
    api_key = None
    auth_header = request.headers.get("Authorization")
    if auth_header and auth_header.startswith("Bearer "):
        api_key = auth_header[7:].strip()
    elif "X-API-Key" in request.headers:
        api_key = request.headers["X-API-Key"].strip()

    if api_key:
        with session_scope() as s:
            user = users.user_for_api_key(s, api_key)
            if user is not None:
                s.expunge(user)
                return user

    # 2. Session cookie auth (Browser dashboard)
    claim = security.read_session(request.cookies.get(COOKIE_NAME))
    if claim is None:
        return None
    user_id, token_version = claim
    with session_scope() as s:
        user = s.get(User, user_id)
        if user is None or not user.is_active or user.token_version != token_version:
            return None
        s.expunge(user)
        return user


def current_admin(user: User = Depends(current_user)) -> User:
    if not user.is_admin:
        raise HTTPException(status_code=403, detail="admins only")
    return user


def current_device(x_device_token: str | None = Header(default=None)) -> Device:
    """The paired device behind an `X-Device-Token`, or 401.

    Also stamps last_seen_at, which is what makes "when did my recorder last
    reach the server" answerable from the dashboard.
    """
    with session_scope() as s:
        device = users.device_for_token(s, (x_device_token or "").strip())
        if device is None:
            raise HTTPException(status_code=401, detail="bad pairing token")
        owner = s.get(User, device.user_id)
        if owner is None or not owner.is_active:
            raise HTTPException(status_code=401, detail="device owner is disabled")
        device.last_seen_at = now()
        s.add(device)
        s.flush()
        s.expunge(device)
        return device


# --- login throttling --------------------------------------------------------
# A password login on an internet-facing box needs a brake. In-memory is the
# right size for one container: it forgets on restart, which is fine, and it
# costs nothing.
_ATTEMPTS: dict[str, deque[float]] = defaultdict(deque)
_WINDOW_S = 300
_MAX_ATTEMPTS = 10
_MAX_TRACKED = 10_000     # ceiling on the table itself, see _prune()


def check_login_rate(key: str) -> None:
    """Raise 429 if `key` (the client IP) has failed too often lately."""
    cutoff = time.time() - _WINDOW_S
    bucket = _ATTEMPTS[key]
    while bucket and bucket[0] < cutoff:
        bucket.popleft()
    if not bucket:
        del _ATTEMPTS[key]     # don't leave an entry behind for every caller
    if len(bucket) >= _MAX_ATTEMPTS:
        raise HTTPException(
            status_code=429, detail="too many sign-in attempts — wait a few minutes"
        )


def record_login_failure(key: str) -> None:
    """Count one failed attempt against `key`.

    Also used for account creation: an open-registration server would otherwise
    let one client mint accounts as fast as it can POST.
    """
    _prune()
    _ATTEMPTS[key].append(time.time())


def _prune() -> None:
    """Drop expired buckets so a spray of addresses cannot grow this forever.

    Only walks the table when it is already large, so the common case stays
    O(1). If it is still oversized afterwards the oldest entries go — losing
    rate-limit state fails open for a few requests, which beats unbounded
    memory on an internet-facing service.
    """
    if len(_ATTEMPTS) < _MAX_TRACKED:
        return
    cutoff = time.time() - _WINDOW_S
    for k in [k for k, v in _ATTEMPTS.items() if not v or v[-1] < cutoff]:
        _ATTEMPTS.pop(k, None)
    while len(_ATTEMPTS) >= _MAX_TRACKED:
        _ATTEMPTS.pop(next(iter(_ATTEMPTS)), None)


def clear_login_failures(key: str) -> None:
    _ATTEMPTS.pop(key, None)


def client_key(request: Request) -> str:
    """Identify the caller for throttling.

    Behind the reverse proxy from docs/DEPLOY_HOME_SERVER.md, uvicorn runs with
    --proxy-headers, so request.client.host is already the real client address
    rather than the proxy's.
    """
    return request.client.host if request.client else "unknown"
