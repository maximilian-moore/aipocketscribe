"""BL-017-T01: dashboard branding, unread checkbox, and in-app confirm.

Run: python test_bl017_dashboard.py
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
HTML = (ROOT / "dashboard" / "index.html").read_text(encoding="utf-8")


def check(cond, msg):
    print(("PASS" if cond else "FAIL"), "-", msg)
    return cond


def main():
    ok = True
    unread = re.search(r"#fUnread\{[^}]*accent-color:\s*var\(--accent\)", HTML)
    ok &= check(unread is not None, "BL-017-T01 #fUnread uses accent-color var(--accent)")
    ok &= check(
        "#FF5A1F" in HTML,
        "BL-017-T01 dashboard names the #FF5A1F active orange",
    )
    badge = re.search(r"\.mic-badge\{[^}]*background:#FF5A1F", HTML)
    ok &= check(badge is not None, "BL-017-T01 .mic-badge background is #FF5A1F")
    ok &= check(
        'stroke="#14110D"' in HTML,
        "BL-017-T01 mic logo stroke is #14110D ink",
    )
    ok &= check(
        'id="psConfirmModal"' in HTML and "async function psConfirm" in HTML,
        "BL-017-T01 defines #psConfirmModal and async function psConfirm",
    )
    native = re.findall(r"(?:^|[^\w$])confirm\s*\(", HTML)
    ok &= check(not native, f"BL-017-T01 zero native confirm( calls, found {native}")
    if not ok:
        sys.exit(1)


if __name__ == "__main__":
    main()
