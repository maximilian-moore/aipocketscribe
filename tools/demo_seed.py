#!/usr/bin/env python3
"""Fill an empty PocketScribe data directory with a fictional demo account.

Used for README screenshots and other public images. Everything it writes is
made up: a repair-café open day, its volunteers, and a few personal to-dos.
Nothing comes from a real account.

The mock engines cannot summarise a meeting (PRD R1a: meetings are enriched by
an LLM or not at all), so this script writes the finished notes straight into
the database through the backend's own models instead of uploading audio.
Each recording gets a quiet WAV file of its stated length so the players
have something to play.

    DATA_DIR=/tmp/ps-demo PYTHONPATH=backend python3 tools/demo_seed.py
    DATA_DIR=/tmp/ps-demo TRANSCRIBE_ENGINE=mock LLM_ENGINE=mock \\
        PYTHONPATH=backend uvicorn app.main:app --port 8080

Sign in as demo@example.com with the password printed at the end (or the one
you pass with --password). The script refuses to touch a data directory that
already has a database, so it cannot mix demo rows into real data.
"""
from __future__ import annotations

import argparse
import json
import math
import os
import secrets
import struct
import sys
import wave
from datetime import date, datetime, time, timedelta, timezone
from pathlib import Path

DEMO_EMAIL = "demo@example.com"

# Category name -> colour key (db.CATEGORY_COLORS).
CATEGORIES = [("Private", "sage"), ("Work", "terracotta"), ("Open day", "ochre")]


def _days(n: int) -> date:
    return date.today() - timedelta(days=n)


def _at(day: date, hh: int, mm: int) -> datetime:
    """Local wall-clock time on `day`, stored as UTC like the real pipeline."""
    return datetime.combine(day, time(hh, mm)).astimezone().astimezone(timezone.utc)


def _next_weekday(weekday: int) -> str:
    """ISO date of the next given weekday (Mon=0), at least one day ahead."""
    d = date.today() + timedelta(days=1)
    while d.weekday() != weekday:
        d += timedelta(days=1)
    return d.isoformat()


MEETINGS = [
    {
        "uid": "demo-meeting-open-day",
        "when": (0, 10, 0),
        "duration_s": 34 * 60 + 12,
        "title": "Repair café open day: final planning",
        "tags": ["open-day", "volunteers"],
        "topics": [
            {
                "headline": "Venue and timing",
                "discussion": "Ana confirmed the community hall for Saturday from 10:00 "
                "to 15:00. There are enough tables for six repair stations, and the "
                "kitchen can serve coffee.",
                "decisions": ["Doors open on Saturday at 10:00."],
            },
            {
                "headline": "Signage and sign-up",
                "discussion": "Ben showed the draft signage cards. The group wants a QR "
                "code on each card that links to the volunteer sign-up form.",
                "decisions": ["Print 40 signage cards with the sign-up QR code."],
            },
            {
                "headline": "Volunteers",
                "discussion": "Chloe has eight volunteers confirmed. The electronics "
                "table still needs two more people who can solder.",
                "decisions": [],
            },
        ],
        "open": [
            "Who brings the soldering kit?",
            "Do we need a second extension reel for the electronics table?",
        ],
        "todos": [
            "Ben prints the signage cards before Thursday.",
            "Chloe finds two more volunteers for the electronics table.",
            "Ana books the van for Friday afternoon.",
        ],
        "transcript": "Ana: Okay, let's start. The hall is confirmed for Saturday, ten "
        "till three. Ben: Great. I brought the draft signage cards. Chloe: Can we put "
        "a QR code on them for the sign-up form? Ana: Yes, let's do that. Forty cards "
        "should be enough. Chloe: We have eight volunteers so far, but the electronics "
        "table needs two more people who can solder. Ben: I'll print the cards before "
        "Thursday. Ana: And I'll book the van for Friday afternoon.",
    },
    {
        "uid": "demo-meeting-newsletter",
        "when": (1, 16, 30),
        "duration_s": 21 * 60 + 40,
        "title": "Newsletter sync: December issue",
        "tags": ["newsletter"],
        "topics": [
            {
                "headline": "Lead story",
                "discussion": "The open day leads the December issue, with a short "
                "interview with two volunteers.",
                "decisions": ["The open day is the lead story."],
            },
            {
                "headline": "Photos",
                "discussion": "Photos need consent forms from everyone pictured.",
                "decisions": ["Only use photos with a signed consent form."],
            },
        ],
        "open": ["Do we print copies, or send it by email only?"],
        "todos": ["Dana drafts the volunteer interview questions."],
        "transcript": "Dana: The open day should lead the December issue. Ben: Agreed, "
        "and an interview with two volunteers would be nice. Dana: I'll draft the "
        "questions. Ben: For photos we need consent forms from everyone in them.",
    },
]

QUICK_NOTES = [
    {
        "uid": "demo-note-van",
        "when": (0, 8, 12),
        "duration_s": 9,
        "title": "Van booking",
        "category": "errands",
        "tags": ["errands", "open-day"],
        "transcript": "Uhm, remind me to book the, the van for Friday.",
        "cleaned": "Book the van for Friday.",
        "todos": [("Book the van for Friday", _next_weekday(4), ["Open day"])],
    },
    {
        "uid": "demo-note-tool-shelf",
        "when": (0, 13, 40),
        "duration_s": 41,
        "title": "Idea: a tool-library shelf",
        "category": "idea",
        "tags": ["idea", "open-day"],
        "transcript": "So, idea. What if we, like, set up a shelf where people can "
        "borrow tools, uh, drills, a ladder, that kind of thing, and they sign them "
        "out on a card?",
        "cleaned": "Idea: set up a shelf where people can borrow tools such as drills "
        "and a ladder, and sign them out on a card.",
        "todos": [],
    },
    {
        "uid": "demo-note-groceries",
        "when": (1, 19, 5),
        "duration_s": 14,
        "title": "Coffee for Saturday",
        "category": "shopping",
        "tags": ["shopping"],
        "transcript": "Don't forget, uh, coffee and oat milk for the volunteers on "
        "Saturday.",
        "cleaned": "Buy coffee and oat milk for the volunteers on Saturday.",
        "todos": [("Buy coffee and oat milk for the volunteers", _next_weekday(5),
                   ["Open day", "Private"])],
    },
    {
        "uid": "demo-note-bike",
        "when": (2, 9, 30),
        "duration_s": 12,
        "title": "Bike service",
        "category": "personal",
        "tags": ["personal"],
        "transcript": "I need to call the bike shop about the, the brakes.",
        "cleaned": "Call the bike shop about the brakes.",
        "todos": [("Call the bike shop about the brakes", None, ["Private"])],
    },
]

# Standalone to-dos: (text, due_date, categories, done).
STANDALONE_TODOS = [
    ("Send thank-you cards to the volunteers", None, ["Open day"], False),
    ("Renew the library card", _next_weekday(2), ["Private"], False),
    ("Book the team retrospective room", None, ["Work"], False),
    ("Order spare fuses for the electronics table", None, ["Open day"], True),
]

# Which meeting action items also go into a category.
MEETING_TODO_CATEGORIES = {
    "Ben prints the signage cards before Thursday.": ["Open day"],
    "Chloe finds two more volunteers for the electronics table.": ["Open day"],
    "Ana books the van for Friday afternoon.": ["Open day"],
    "Dana drafts the volunteer interview questions.": ["Work"],
}


def _write_wav(path: Path, seconds: int) -> None:
    """A soft two-tone chime, then silence for the rest of the recording.

    The file is as long as the recording claims to be, so the player's length
    matches the card. 8 kHz mono keeps a half-hour meeting near 30 MB.
    """
    rate = 8000
    frames = bytearray()
    for i in range(int(rate * 1.5)):
        t = i / rate
        amp = 1800 * math.exp(-3 * t)
        sample = amp * (math.sin(2 * math.pi * 660 * t) + 0.5 * math.sin(2 * math.pi * 990 * t))
        frames += struct.pack("<h", int(sample))
    path.parent.mkdir(parents=True, exist_ok=True)
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(bytes(frames))
        w.writeframes(bytes(2 * max(0, rate * seconds - len(frames) // 2)))


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--password", help="demo account password (default: generated)")
    args = ap.parse_args()

    data_dir = os.environ.get("DATA_DIR")
    if not data_dir:
        print("error: set DATA_DIR to an empty directory for the demo", file=sys.stderr)
        return 2
    data = Path(data_dir)
    if (data / "pocketscribe.db").exists():
        print(f"error: {data} already has a database; use an empty directory",
              file=sys.stderr)
        return 2
    data.mkdir(parents=True, exist_ok=True)
    os.environ.setdefault("TRANSCRIBE_ENGINE", "mock")
    os.environ.setdefault("LLM_ENGINE", "mock")

    # Import after DATA_DIR is set: settings are read at import time.
    from sqlmodel import select

    from app import storage
    from app.db import init_db, session_scope
    from app.models import (Mode, Note, Recording, SyncStatus, Todo, TodoCategory,
                            TodoCategoryLink, User)
    from app.users import create_user

    password = args.password or "demo-" + secrets.token_urlsafe(9)
    init_db()

    with session_scope() as s:
        user = create_user(s, DEMO_EMAIL, password, is_admin=True, display_name="Demo")
        user.categories_initialized = True
        s.add(user)
        s.flush()
        uid_ = user.id
        cats = {}
        for pos, (name, color) in enumerate(CATEGORIES):
            c = TodoCategory(user_id=uid_, name=name, color_key=color, position=pos)
            s.add(c)
            s.flush()
            cats[name] = c.id

        def link(todo: Todo, names: list[str]) -> None:
            for n in names:
                s.add(TodoCategoryLink(todo_id=todo.id, category_id=cats[n], user_id=uid_))

        def recording(spec: dict, mode: Mode) -> Recording:
            ago, hh, mm = spec["when"]
            started = _at(_days(ago), hh, mm)
            audio = storage.audio_path(uid_, spec["uid"])
            _write_wav(audio, spec["duration_s"])
            rec = Recording(
                user_id=uid_, uid=spec["uid"], device_id="demo-phone", mode=mode,
                started_at=started, created_at=started,
                processed_at=started + timedelta(seconds=spec["duration_s"] + 40),
                duration_s=spec["duration_s"], audio_path=str(audio),
                language="en", status=SyncStatus.done, note_rev=1,
            )
            s.add(rec)
            s.flush()
            return rec

        for m in MEETINGS:
            rec = recording(m, Mode.meeting)
            note = Note(
                user_id=uid_, recording_id=rec.id, uid=rec.uid, title=m["title"],
                category="meeting", raw_transcript=m["transcript"],
                tags=",".join(m["tags"]), topics_json=json.dumps(m["topics"]),
                open_json=json.dumps(m["open"]), enrich_status="ok",
                created_at=rec.processed_at, updated_at=rec.processed_at,
            )
            s.add(note)
            s.flush()
            for text in m["todos"]:
                t = Todo(user_id=uid_, note_id=note.id, text=text,
                         created_at=rec.processed_at, updated_at=rec.processed_at)
                s.add(t)
                s.flush()
                link(t, MEETING_TODO_CATEGORIES.get(text, []))

        for q in QUICK_NOTES:
            rec = recording(q, Mode.quicknote)
            note = Note(
                user_id=uid_, recording_id=rec.id, uid=rec.uid, title=q["title"],
                category=q["category"], cleaned_text=q["cleaned"],
                raw_transcript=q["transcript"], tags=",".join(q["tags"]),
                enrich_status="ok", created_at=rec.processed_at,
                updated_at=rec.processed_at,
            )
            s.add(note)
            s.flush()
            for text, due, names in q["todos"]:
                t = Todo(user_id=uid_, note_id=note.id, text=text, due_date=due,
                         due_from_transcript=due is not None,
                         created_at=rec.processed_at, updated_at=rec.processed_at)
                s.add(t)
                s.flush()
                link(t, names)

        for text, due, names, done in STANDALONE_TODOS:
            t = Todo(user_id=uid_, text=text, due_date=due,
                     status="done" if done else "open")
            s.add(t)
            s.flush()
            link(t, names)

        notes = len(s.exec(select(Note).where(Note.user_id == uid_)).all())
        todos = len(s.exec(select(Todo).where(Todo.user_id == uid_)).all())
        assert s.exec(select(User)).all()[0].email == DEMO_EMAIL

    print(f"Demo account ready in {data}: {notes} notes, {todos} to-dos.")
    print(f"  email:    {DEMO_EMAIL}")
    if args.password:
        print("  password: (the one you passed with --password)")
    else:
        print(f"  password: {password}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
