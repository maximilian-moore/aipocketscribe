"""BL-018-T01 and BL-018-T02: recording-time sort and dashboard contract.

Run: python test_bl018_library_sorting.py
"""
import io
import os
import re
import sys
import tempfile
import wave
from datetime import datetime, timezone
from pathlib import Path

os.environ.setdefault("DATA_DIR", tempfile.mkdtemp(prefix="ps-bl018-"))
os.environ.setdefault("ADMIN_EMAIL", "owner@example.com")
os.environ.setdefault("ADMIN_PASSWORD", "owner-pass-1234")
os.environ.setdefault("TRANSCRIBE_ENGINE", "mock")
os.environ.setdefault("LLM_ENGINE", "mock")
os.environ.pop("DEVICE_PAIRING_TOKEN", None)

from fastapi.testclient import TestClient  # noqa: E402
from sqlmodel import select  # noqa: E402

from app.db import session_scope  # noqa: E402
from app.main import app  # noqa: E402
from app.models import Note, Recording  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
HTML = (ROOT / "dashboard" / "index.html").read_text(encoding="utf-8")
OWNER = {"email": "owner@example.com", "password": "owner-pass-1234"}


def check(cond, msg):
    print(("PASS" if cond else "FAIL"), "-", msg)
    return cond


def make_wav(seconds=1, rate=16000):
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(b"\x00\x00" * rate * seconds)
    return buf.getvalue()


def upload(client, token, uid, started_at):
    return client.post(
        "/ingest",
        headers={"x-device-token": token},
        data={
            "device_id": "d",
            "recording_uid": uid,
            "mode": "quicknote",
            "seq": 0,
            "final": "true",
            "audio_ext": "wav",
            "duration_s": 1,
            "mock_transcript": "Buy milk.",
            "started_at": started_at,
        },
        files={"chunk": ("c0.wav", make_wav(), "audio/wav")},
    )


def function_body(source, name):
    marker = f"function {name}("
    start = source.find(marker)
    if start < 0:
        return ""
    brace = source.find("{", start)
    depth = 0
    for i in range(brace, len(source)):
        if source[i] == "{":
            depth += 1
        elif source[i] == "}":
            depth -= 1
            if depth == 0:
                return source[brace : i + 1]
    return ""


def test_sort():
    ok = True
    client = TestClient(app)
    ok &= check(client.post("/api/login", json=OWNER).status_code == 200, "BL-018-T01 owner signs in")
    token = client.post("/api/devices", json={"name": "recorder"}).json()["token"]

    # Uploaded oldest-first so Note.created_at runs opposite to started_at.
    uploaded = [
        ("recent", "2026-12-16T15:33:00"),
        ("mid", "2026-12-15T19:40:00"),
        ("older", "2026-12-14T08:05:00"),
        ("oldest", "2026-12-13T07:00:00"),
    ]
    for uid, started in uploaded:
        ok &= check(upload(client, token, uid, started).status_code == 200, f"BL-018-T01 uploaded {uid}")

    notes = client.get("/api/notes").json()
    order = [n["uid"] for n in notes if n["uid"] in {u for u, _ in uploaded}]
    ok &= check(
        order == ["recent", "mid", "older", "oldest"],
        f"BL-018-T01 newest recording time first, got {order}",
    )
    by_uid = {n["uid"]: n for n in notes}
    ok &= check(
        "2026-12-14T08:05:00" in (by_uid["older"]["date"] or ""),
        "BL-018-T01 date keeps started_at",
    )

    for uid in ("mid", "oldest"):
        note_id = by_uid[uid]["id"]
        ok &= check(
            client.post(f"/api/notes/{note_id}/read").status_code == 200,
            f"BL-018-T01 marked {uid} read",
        )
    unread_order = [
        n["uid"]
        for n in client.get("/api/notes", params={"sort": "unread_first"}).json()
        if n["uid"] in {u for u, _ in uploaded}
    ]
    ok &= check(
        unread_order == ["recent", "older", "mid", "oldest"],
        f"BL-018-T01 unread_first keeps recording-time order inside each group, got {unread_order}",
    )

    ok &= check(upload(client, token, "orphan", "2026-11-01T12:00:00").status_code == 200, "BL-018-T01 orphan uploaded")
    fallback_at = datetime(2026, 1, 2, 3, 4, tzinfo=timezone.utc)
    with session_scope() as s:
        note = s.exec(select(Note).where(Note.uid == "orphan")).one()
        note.created_at = fallback_at
        s.add(note)
        s.delete(s.exec(select(Recording).where(Recording.uid == "orphan")).one())
    orphan = [n for n in client.get("/api/notes").json() if n["uid"] == "orphan"]
    ok &= check(len(orphan) == 1, "BL-018-T01 note without a recording is still listed")
    ok &= check(
        orphan and orphan[0]["date"].startswith("2026-01-02T03:04:00"),
        f"BL-018-T01 falls back to created_at, got {orphan[0]['date'] if orphan else None}",
    )
    ok &= check(
        orphan and "2026-11-01" not in orphan[0]["date"],
        "BL-018-T01 fallback date is not the missing recording's started_at",
    )
    return ok


def test_dashboard():
    ok = True
    drawer = re.search(r"#drawer\{[^}]*\}", HTML)
    drawer_css = drawer.group(0) if drawer else ""
    ok &= check(
        "display:flex" in drawer_css
        and "flex-direction:column" in drawer_css
        and "overflow:hidden" in drawer_css,
        "BL-018-T02 #drawer is a flex column with overflow hidden",
    )
    body_css = re.search(r"#drawerBody\{[^}]*\}", HTML)
    ok &= check(
        body_css is not None and "overflow-y:auto" in body_css.group(0) and "min-height:0" in body_css.group(0),
        "BL-018-T02 #drawerBody scrolls",
    )
    close_css = re.search(r"#closeDrawer\{[^}]*\}", HTML)
    ok &= check(
        close_css is not None and "min-width:36px" in close_css.group(0) and "min-height:36px" in close_css.group(0),
        "BL-018-T02 close target is at least 36px",
    )

    closer = function_body(HTML, "closeDrawer")
    ok &= check(
        "editDirtyCheck" in closer and "psConfirm" in closer and "Discard unsaved changes?" in closer,
        "BL-018-T02 closeDrawer asks before discarding edits",
    )

    for name in ("showNote", "editNote"):
        body = function_body(HTML, name)
        ok &= check("id=\"drawerHead\"" in body and "id=\"drawerBody\"" in body, f"BL-018-T02 {name} has head and body")
        ok &= check(
            'id="closeDrawer"' in body and 'aria-label="Close note"' in body and ">×<" in body,
            f"BL-018-T02 {name} has the top-right close button",
        )
        ok &= check(
            "addEventListener('click', closeDrawer)" in body or "addEventListener('click',closeDrawer)" in body,
            f"BL-018-T02 {name} wires #closeDrawer to closeDrawer()",
        )
        actions = re.findall(r'class="drawer-actions">(.*?)</div>', body, re.S)
        ok &= check(
            bool(actions) and all("closeDrawer" not in block and ">Close<" not in block for block in actions),
            f"BL-018-T02 {name} drawer actions have no bottom Close",
        )

    card = function_body(HTML, "cardHtml")
    ok &= check("fmtTime(n.date)" in card and 'class="len mono"' in card, "BL-018-T02 cards show fmtTime")
    ok &= check("fmtDur" not in card, "BL-018-T02 cards do not show duration")

    label = function_body(HTML, "dayClusterLabel")
    ok &= check(
        "'Today, '" in label and "'Yesterday, '" in label and "'Undated'" in label,
        "BL-018-T02 day labels include Today, Yesterday, and Undated",
    )
    ok &= check("getFullYear()" not in label.split("return")[-1], "BL-018-T02 older day labels have no year")
    clusters = function_body(HTML, "clusterLibraryNotes")
    ok &= check(
        "unreadFirst" in clusters and "'Unread'" in clusters,
        "BL-018-T02 unreadFirst leads with an Unread section",
    )
    rendered = function_body(HTML, "renderLibCards")
    ok &= check(
        "clusterLibraryNotes(notes, lib.unreadFirst)" in rendered,
        "BL-018-T02 the library render uses the unread flag",
    )
    clock = function_body(HTML, "fmtTime")
    ok &= check("padStart(2,'0')" in clock and "return ''" in clock, "BL-018-T02 fmtTime is HH:MM or empty")
    return ok


def main():
    ok = test_sort() and test_dashboard()
    if not ok:
        sys.exit(1)
    print("\nBL-018 SORT AND DASHBOARD CHECKS PASSED")


if __name__ == "__main__":
    main()
