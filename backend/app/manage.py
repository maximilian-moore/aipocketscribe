"""Admin CLI — the way back in when nobody can log in.

  docker compose exec backend python -m app.manage list-users
  docker compose exec backend python -m app.manage create-user you@example.com --admin
  docker compose exec backend python -m app.manage reset-password you@example.com
  docker compose exec backend python -m app.manage pair-device you@example.com --name "e-paper"

Passwords are prompted for (never echoed) unless --password is given; typing a
password as an argument leaves it in your shell history, so it is opt-in.
"""
from __future__ import annotations

import argparse
import getpass
import secrets
import sys

from sqlmodel import select

from .db import init_db, session_scope
from .models import Note, User
from . import users


def _ask_password(given: str | None, generate: bool) -> str:
    if generate:
        pw = secrets.token_urlsafe(12)
        print(f"generated password: {pw}")
        return pw
    if given:
        return given
    pw = getpass.getpass("password: ")
    if pw != getpass.getpass("repeat:   "):
        sys.exit("passwords did not match")
    return pw


def cmd_list_users(args) -> None:
    with session_scope() as s:
        rows = s.exec(select(User).order_by(User.created_at)).all()
        if not rows:
            print("no accounts yet")
            return
        print(f"{'id':>3}  {'email':<32} {'role':<7} {'state':<9} notes")
        for u in rows:
            n = len(s.exec(select(Note).where(Note.user_id == u.id)).all())
            print(f"{u.id:>3}  {u.email:<32} {'admin' if u.is_admin else 'user':<7} "
                  f"{'active' if u.is_active else 'disabled':<9} {n}")


def cmd_create_user(args) -> None:
    password = _ask_password(args.password, args.generate_password)
    with session_scope() as s:
        try:
            user = users.create_user(s, args.email, password, is_admin=args.admin)
        except users.UserError as e:
            sys.exit(f"error: {e}")
        print(f"created #{user.id} <{user.email}>{' (admin)' if user.is_admin else ''}")


def cmd_reset_password(args) -> None:
    password = _ask_password(args.password, args.generate_password)
    with session_scope() as s:
        user = s.exec(select(User).where(User.email == users.normalise_email(args.email))).first()
        if user is None:
            sys.exit(f"no account for {args.email}")
        try:
            users.set_password(s, user, password)
        except users.UserError as e:
            sys.exit(f"error: {e}")
        print(f"password changed for <{user.email}> (all their sessions were signed out)")


def cmd_pair_device(args) -> None:
    with session_scope() as s:
        user = s.exec(select(User).where(User.email == users.normalise_email(args.email))).first()
        if user is None:
            sys.exit(f"no account for {args.email}")
        device, token = users.create_device(s, user, args.name)
        print(f"device #{device.id} '{device.name}' paired to <{user.email}>")
        print(f"\n  pairing token: {token}\n")
        print("Enter it in the device's captive portal. It is not stored in "
              "plaintext, so this is the only time it is shown.")


def cmd_set_admin(args) -> None:
    with session_scope() as s:
        user = s.exec(select(User).where(User.email == users.normalise_email(args.email))).first()
        if user is None:
            sys.exit(f"no account for {args.email}")
        if not args.on and user.is_admin and users.count_admins(s) <= 1:
            sys.exit("that is the last admin — promote someone else first")
        user.is_admin = args.on
        s.add(user)
        print(f"<{user.email}> is now {'an admin' if args.on else 'a normal user'}")


def main() -> None:
    p = argparse.ArgumentParser(prog="app.manage", description="AI PocketScribe admin CLI")
    sub = p.add_subparsers(dest="cmd", required=True)

    sub.add_parser("list-users", help="list every account").set_defaults(func=cmd_list_users)

    c = sub.add_parser("create-user", help="create an account")
    c.add_argument("email")
    c.add_argument("--admin", action="store_true", help="give it user-management rights")
    c.add_argument("--password", help="avoid: ends up in your shell history")
    c.add_argument("--generate-password", action="store_true")
    c.set_defaults(func=cmd_create_user)

    r = sub.add_parser("reset-password", help="set a new password for an account")
    r.add_argument("email")
    r.add_argument("--password")
    r.add_argument("--generate-password", action="store_true")
    r.set_defaults(func=cmd_reset_password)

    d = sub.add_parser("pair-device", help="mint a pairing token for an account")
    d.add_argument("email")
    d.add_argument("--name", default="AI PocketScribe")
    d.set_defaults(func=cmd_pair_device)

    a = sub.add_parser("set-admin", help="grant or revoke admin rights")
    a.add_argument("email")
    a.add_argument("--off", dest="on", action="store_false", default=True)
    a.set_defaults(func=cmd_set_admin)

    args = p.parse_args()
    init_db()
    args.func(args)


if __name__ == "__main__":
    main()
