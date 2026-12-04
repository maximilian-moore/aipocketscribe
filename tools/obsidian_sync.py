#!/usr/bin/env python3
"""Sync an Obsidian vault (or any Markdown folder) into PocketScribe as read-only
knowledge context. Run it on a schedule (cron) or after editing your vault.

It walks the folder for *.md files and upserts each to POST /api/context (by
relative path), so the AI can resolve 'my GP', 'my boss', project names, etc.
and offer click-to-call from your own contacts — always with a source citation.
Zero dependencies (stdlib only).

Example:
  python obsidian_sync.py --vault ~/Obsidian/MyVault \\
      --url https://notes.itero-digital.com --token <pairing-or-api-token>
"""
import argparse
import json
import os
import urllib.error
import urllib.request


def post_doc(url, token, path, title, content):
    body = json.dumps({"path": path, "title": title, "content": content}).encode()
    req = urllib.request.Request(url + "/api/context", data=body, method="POST",
                                 headers={"Content-Type": "application/json",
                                          "X-Device-Token": token})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            return r.status == 200
    except urllib.error.HTTPError as e:
        print(f"  ! {path}: HTTP {e.code} {e.read().decode(errors='replace')[:120]}")
        return False


def main():
    ap = argparse.ArgumentParser(description="Sync a Markdown vault to PocketScribe context")
    ap.add_argument("--vault", required=True, help="path to the Obsidian vault / markdown folder")
    ap.add_argument("--url", default=os.environ.get("PS_URL", "http://localhost:8080"))
    ap.add_argument("--token", default=os.environ.get("PS_TOKEN", ""))
    ap.add_argument("--ext", default=".md", help="file extension to sync (default .md)")
    args = ap.parse_args()
    args.url = args.url.rstrip("/")

    root = os.path.abspath(os.path.expanduser(args.vault))
    n = ok = 0
    for dirpath, _dirs, files in os.walk(root):
        if os.path.basename(dirpath).startswith("."):
            continue  # skip .obsidian, .git, etc.
        for f in files:
            if not f.endswith(args.ext):
                continue
            full = os.path.join(dirpath, f)
            rel = os.path.relpath(full, root)
            try:
                content = open(full, encoding="utf-8").read()
            except (OSError, UnicodeDecodeError):
                continue
            n += 1
            title = os.path.splitext(f)[0]
            if post_doc(args.url, args.token, rel, title, content):
                ok += 1
                print(f"  ✓ {rel} ({len(content)} chars)")
    print(f"\nSynced {ok}/{n} documents to {args.url}")


if __name__ == "__main__":
    main()
