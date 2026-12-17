"""BL-013 to-do categories: seeding, cap, tenancy, filters, classification, backfill.

Run: python test_bl013_categories.py
"""
import io
import json
import os
import tempfile
import threading
import time
import wave
from pathlib import Path

os.environ.setdefault("DATA_DIR", tempfile.mkdtemp(prefix="ps-bl013-"))
os.environ.setdefault("ADMIN_EMAIL", "alice@example.com")
os.environ.setdefault("ADMIN_PASSWORD", "alice-pass-1234")
os.environ.setdefault("TRANSCRIBE_ENGINE", "mock")
os.environ.setdefault("LLM_ENGINE", "mock")
os.environ.pop("DEVICE_PAIRING_TOKEN", None)

from fastapi.testclient import TestClient  # noqa: E402
from app.main import app  # noqa: E402
from app.engines import enrich  # noqa: E402

ALICE = {"email": "alice@example.com", "password": "alice-pass-1234"}
BOB = {"email": "bob@example.com", "password": "bob-pass-1234"}


def make_wav(seconds=1, rate=16000):
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(b"\x00\x00" * rate * seconds)
    return buf.getvalue()


def check(cond, msg):
    print(("PASS" if cond else "FAIL"), "-", msg)
    assert cond, msg


def upload(client, token, uid, text):
    return client.post(
        "/ingest",
        headers={"x-device-token": token},
        data={
            "device_id": "d", "recording_uid": uid, "mode": "quicknote",
            "seq": 0, "final": "true", "audio_ext": "wav", "duration_s": 1,
            "mock_transcript": text,
        },
        files={"chunk": ("c0.wav", make_wav(), "audio/wav")},
    )


def names(client):
    return [row["name"] for row in client.get("/api/todo-categories").json()]


def by_name(client):
    return {row["name"]: row for row in client.get("/api/todo-categories").json()}


def cat_names(todo):
    return [c["name"] for c in todo["categories"]]


def test_bl013_t01(alice):
    first = alice.get("/api/todo-categories")
    check(first.status_code == 200, "BL-013-T01 first GET succeeds")
    rows = first.json()
    check(
        [r["name"] for r in rows] == ["Private", "Work"]
        and rows[0]["color_key"] == "sage"
        and rows[1]["color_key"] == "terracotta",
        "BL-013-T01 first GET seeds Private (sage) and Work (terracotta) once",
    )
    again = alice.get("/api/todo-categories").json()
    check(
        [r["id"] for r in again] == [r["id"] for r in rows],
        "BL-013-T01 a second GET does not insert another Private or Work",
    )
    work_id = rows[1]["id"]
    check(alice.delete(f"/api/todo-categories/{work_id}").status_code == 200,
          "BL-013-T01 deleting Work is allowed while Private remains")
    after = names(alice)
    check(after == ["Private"],
          "BL-013-T01 deleting a default does not re-seed it on the next GET")


def test_bl013_t02(alice, bob):
    # Private was left in place by T01; Work is gone. Put Work back so the
    # cap tests start from the two defaults, then exercise the third slot.
    restored = alice.post("/api/todo-categories", json={"name": "Work", "color_key": "terracotta"})
    check(restored.status_code == 200 and names(alice) == ["Private", "Work"],
          "BL-013-T02 Work can be added back by hand after it was deleted")

    check(alice.post("/api/todo-categories", json={"name": "work"}).status_code == 400,
          "BL-013-T02 a case-insensitive duplicate name is rejected with 400")
    check(
        alice.post("/api/todo-categories", json={"name": "work"}).json()["detail"]
        == "Category name already exists",
        "BL-013-T02 the duplicate error says the name already exists",
    )
    check(alice.post("/api/todo-categories", json={"name": "   "}).status_code == 400,
          "BL-013-T02 a blank name is rejected with 400")
    check(alice.post("/api/todo-categories", json={"name": "x" * 25}).status_code == 400,
          "BL-013-T02 a name longer than 24 characters is rejected with 400")
    check(alice.post("/api/todo-categories", json={"name": "x" * 24, "color_key": "ochre"}).status_code == 200,
          "BL-013-T02 a 24-character name is accepted as the third category")
    fourth = alice.post("/api/todo-categories", json={"name": "Health", "color_key": "slate"})
    check(fourth.status_code == 200, "BL-013-T02 a fourth category is allowed")
    check(alice.delete(f"/api/todo-categories/{fourth.json()['id']}").status_code == 200,
          "BL-013-T02 the extra category is removed so later tests still see three")
    check(names(alice) == ["Private", "Work", "x" * 24],
          "BL-013-T02 Alice is back to the two defaults and the long name")

    # Fill Bob to one free slot, then race two creates for it. BEGIN IMMEDIATE
    # must let exactly one through.
    for label in ("Family", "Health"):
        added = bob.post("/api/todo-categories", json={"name": label, "color_key": "slate"})
        check(added.status_code == 200, f"BL-013-T02 Bob can add {label} before the last slot")
    codes = []

    def add(label):
        client = TestClient(app)
        client.cookies.update(bob.cookies)
        response = client.post(
            "/api/todo-categories",
            json={"name": label, "color_key": "ochre"},
        )
        codes.append(response.status_code)

    threads = [threading.Thread(target=add, args=(label,)) for label in ("Errands", "Travel")]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join(timeout=15)
    check(not any(thread.is_alive() for thread in threads),
          "BL-013-T02 concurrent creates finished")
    check(sorted(codes) == [200, 400],
          "BL-013-T02 concurrent requests for the last slot: one succeeds and one is 400")
    check(len(bob.get("/api/todo-categories").json()) == 5,
          "BL-013-T02 the user still has exactly 5 categories after the race")


def test_bl013_t03(alice):
    cats = by_name(alice)
    private_id = cats["Private"]["id"]
    renamed = alice.patch(f"/api/todo-categories/{private_id}", json={"name": "Personal"})
    check(renamed.status_code == 200 and renamed.json()["name"] == "Personal",
          "BL-013-T03 PATCH renames a category")

    made = alice.post("/api/todos", json={
        "text": "Renew the passport",
        "category_ids": [private_id],
    })
    check(made.status_code == 200, "BL-013-T03 a to-do can be tagged at create")
    check(cat_names(made.json()) == ["Personal"],
          "BL-013-T03 POST /api/todos returns categories")
    listed = alice.get("/api/todos?status=all").json()
    row = next(t for t in listed if t["id"] == made.json()["id"])
    check(cat_names(row) == ["Personal"],
          "BL-013-T03 the new name shows on GET /api/todos immediately")

    kept = alice.patch(f"/api/todos/{row['id']}", json={"text": "Renew the passport soon"})
    check(kept.status_code == 200 and cat_names(kept.json()) == ["Personal"],
          "BL-013-T03 PATCH with category_ids omitted keeps the links and returns categories")
    cleared = alice.patch(f"/api/todos/{row['id']}", json={"category_ids": []})
    check(cleared.status_code == 200 and cleared.json()["categories"] == [],
          "BL-013-T03 PATCH category_ids [] clears the links")
    alice.patch(f"/api/todos/{row['id']}", json={"category_ids": [private_id]})
    nulled = alice.patch(f"/api/todos/{row['id']}", json={"category_ids": None})
    check(nulled.status_code == 200 and nulled.json()["categories"] == [],
          "BL-013-T03 PATCH category_ids null clears the links")

    catalog = by_name(alice)
    long_id = catalog["x" * 24]["id"]
    work_id = catalog["Work"]["id"]
    before = len(alice.get("/api/todos?status=all").json())
    removed = alice.delete(f"/api/todo-categories/{long_id}")
    check(removed.status_code == 200, "BL-013-T03 DELETE removes a custom category")
    check(alice.delete(f"/api/todo-categories/{work_id}").status_code == 200,
          "BL-013-T03 DELETE also removes a default category")
    check(len(alice.get("/api/todos?status=all").json()) == before,
          "BL-013-T03 deleting a category does not delete to-dos")
    # One category left (Personal). Deleting it must fail, and the row stays.
    last = alice.delete(f"/api/todo-categories/{private_id}")
    check(last.status_code == 400, "BL-013-T03 deleting the last category is rejected with 400")
    check(names(alice) == ["Personal"], "BL-013-T03 the last category is still there")


def test_bl013_t04(alice, bob):
    alice_cats = alice.get("/api/todo-categories").json()
    alice_id = alice_cats[0]["id"]
    bob_ids = {row["id"] for row in bob.get("/api/todo-categories").json()}
    check(alice_id not in bob_ids, "BL-013-T04 Bob's list does not contain Alice's category")

    check(bob.patch(f"/api/todo-categories/{alice_id}", json={"name": "Stolen"}).status_code == 404,
          "BL-013-T04 Bob cannot rename Alice's category (404)")
    check(bob.delete(f"/api/todo-categories/{alice_id}").status_code == 404,
          "BL-013-T04 Bob cannot delete Alice's category (404)")
    check(names(alice) == ["Personal"], "BL-013-T04 Alice's category survived Bob's attempts")

    own = bob.post("/api/todos", json={"text": "Bob's task", "category_ids": []}).json()
    attached = bob.post("/api/todos", json={"text": "Nope", "category_ids": [alice_id]})
    check(attached.status_code == 400, "BL-013-T04 Bob cannot attach Alice's category on POST (400)")
    patched = bob.patch(f"/api/todos/{own['id']}", json={"category_ids": [alice_id]})
    check(patched.status_code == 400, "BL-013-T04 Bob cannot attach Alice's category on PATCH (400)")
    check(bob.get("/api/todos?status=all").json()[0]["categories"] == [],
          "BL-013-T04 the rejected attach did not tag Bob's to-do")


def test_bl013_t05(alice):
    # Personal is the only category. Add Work and Family so a to-do can wear two.
    work = alice.post("/api/todo-categories", json={"name": "Work", "color_key": "terracotta"}).json()
    family = alice.post("/api/todo-categories", json={"name": "Family", "color_key": "ochre"}).json()
    personal = by_name(alice)["Personal"]
    both = alice.post("/api/todos", json={
        "text": "Book the Berlin trip",
        "category_ids": [personal["id"], work["id"]],
    }).json()
    triple = alice.post("/api/todos", json={
        "text": "Pack the bag",
        "category_ids": [personal["id"], work["id"], family["id"]],
    }).json()
    plain = alice.post("/api/todos", json={"text": "Buy milk", "category_ids": []}).json()
    done = alice.post("/api/todos", json={
        "text": "Send the deck",
        "category_ids": [work["id"]],
    }).json()
    alice.patch(f"/api/todos/{done['id']}", json={"done": True})

    def texts(query):
        return {row["text"] for row in alice.get("/api/todos?" + query).json()}

    check(texts(f"status=open&category_id={work['id']}") == {"Book the Berlin trip", "Pack the bag"},
          "BL-013-T05 category filter keeps to-dos tagged with 2 or 3 categories")
    check(texts(f"status=done&category_id={work['id']}") == {"Send the deck"},
          "BL-013-T05 category filter combines with status=done")
    check(texts(f"status=all&category_id={personal['id']}") == {"Book the Berlin trip", "Pack the bag"},
          "BL-013-T05 status=all still honours the category")
    check("Buy milk" in texts("status=open&category_id=unassigned"),
          "BL-013-T05 category_id=unassigned returns to-dos with no category")
    check("Book the Berlin trip" not in texts("status=all&category_id=unassigned"),
          "BL-013-T05 a tagged to-do is not unassigned")
    check(alice.get("/api/todos?category_id=nope").status_code == 400,
          "BL-013-T05 a category_id that is neither an id nor unassigned is 400")
    check(cat_names(both) == ["Personal", "Work"], "BL-013-T05 two tags come back in position order")
    check(len(triple["categories"]) == 3, "BL-013-T05 three tags are stored")
    check(plain["categories"] == [], "BL-013-T05 an explicit empty list stores no tags")


def test_bl013_t06(alice):
    cats = by_name(alice)
    calls = {"n": 0}

    def fake_batch(texts, note_context, categories, *, timeout_s=10.0, llm_fn=None):
        calls["n"] += 1
        wanted = []
        for text in texts:
            low = text.lower()
            if "client" in low or "deck" in low:
                wanted.append([cats["Work"]["id"]])
            elif "passport" in low:
                wanted.append([cats["Personal"]["id"], cats["Family"]["id"]])
            else:
                wanted.append([])
        return wanted

    original = enrich.classify_todos_batch
    enrich.classify_todos_batch = fake_batch
    try:
        calls["n"] = 0
        skipped = alice.post("/api/todos", json={"text": "Skip me", "category_ids": []})
        check(skipped.status_code == 200 and skipped.json()["categories"] == [] and calls["n"] == 0,
              "BL-013-T06 POST category_ids [] skips auto-tagging")
        skipped_null = alice.post("/api/todos", json={"text": "Skip null", "category_ids": None})
        check(skipped_null.json()["categories"] == [] and calls["n"] == 0,
              "BL-013-T06 POST category_ids null skips auto-tagging")

        auto = alice.post("/api/todos", json={"text": "Email the client"})
        check(calls["n"] == 1 and cat_names(auto.json()) == ["Work"],
              "BL-013-T06 POST with category_ids omitted stores the classifier's ids")

        # The function itself: valid names, a hallucination, and case folding.
        mapped = original(
            ["one", "two"],
            None,
            [cats["Personal"], cats["Work"], cats["Family"]],
            llm_fn=lambda system, user: json.dumps({
                "assignments": [
                    ["Personal", "Nope", "Work", "Family"],
                    ["work"],
                ],
            }),
        )
        check(
            mapped == [
                [cats["Personal"]["id"], cats["Work"]["id"], cats["Family"]["id"]],
                [cats["Work"]["id"]],
            ],
            "BL-013-T06 valid names map to ids, hallucinations are dropped, work matches Work",
        )
        check(
            original(["x"], None, [cats["Work"]], llm_fn=lambda system, user: "not json") == [[]],
            "BL-013-T06 a response that is not JSON falls back to []",
        )
        t0 = time.monotonic()
        timed_out = original(
            ["x"], None, [cats["Work"]], timeout_s=0.15,
            llm_fn=lambda system, user: time.sleep(1.5) or '{"assignments":[["Work"]]}',
        )
        elapsed = time.monotonic() - t0
        check(
            timed_out == [[]] and elapsed < 0.6,
            f"BL-013-T06 a call that exceeds timeout_s returns [[]] promptly ({elapsed:.2f}s)",
        )
        chunk_sizes = []
        def _count_chunk(system, user):
            n = sum(1 for ln in user.splitlines() if ln and ln[0].isdigit() and ". " in ln)
            chunk_sizes.append(n)
            return json.dumps({"assignments": [["Work"] for _ in range(n)]})
        chunked = original(
            [f"task {i}" for i in range(45)], None, [cats["Work"]], llm_fn=_count_chunk,
        )
        check(
            len(chunked) == 45 and chunk_sizes == [20, 20, 5] and all(r == [cats["Work"]["id"]] for r in chunked),
            f"BL-013-T06 large batches split into chunks of 20 (got {chunk_sizes})",
        )
        abort_calls = {"n": 0}
        def _slow_chunk(system, user):
            abort_calls["n"] += 1
            time.sleep(1.5)
            return '{"assignments":[]}'
        t1 = time.monotonic()
        aborted = original(
            [f"slow {i}" for i in range(45)], None, [cats["Work"]],
            timeout_s=0.15, llm_fn=_slow_chunk,
        )
        abort_elapsed = time.monotonic() - t1
        check(
            len(aborted) == 45 and all(r == [] for r in aborted)
            and abort_calls["n"] == 1 and abort_elapsed < 0.6,
            f"BL-013-T06 timeout aborts remaining chunks after 1st chunk (calls={abort_calls['n']}, {abort_elapsed:.2f}s)",
        )
        check(
            original(["x"], None, [cats["Work"]]) == [[]],
            "BL-013-T06 LLM_ENGINE=mock with no llm_fn falls back to []",
        )

        token = alice.post("/api/devices", json={"name": "recorder"}).json()["token"]
        calls["n"] = 0
        check(upload(
            alice, token, "rec-bl013",
            "I need to email the client about the contract.",
        ).status_code == 200, "BL-013-T06 a note upload is processed")
        note_todos = [
            t for t in alice.get("/api/todos?status=all").json()
            if t["note_id"] is not None and "client" in t["text"].lower()
        ]
        check(len(note_todos) == 1 and cat_names(note_todos[0]) == ["Work"],
              "BL-013-T06 batched enrichment writes the classifier's category onto the new to-do")

        standalone = alice.post("/api/todos", json={
            "text": "A standalone task",
            "category_ids": [cats["Family"]["id"]],
        }).json()
        note_id = note_todos[0]["note_id"]

        def retag(texts, note_context, categories, *, timeout_s=10.0, llm_fn=None):
            return [[cats["Personal"]["id"]] for _ in texts]

        enrich.classify_todos_batch = retag
        check(alice.post(f"/api/notes/{note_id}/reprocess").status_code == 200,
              "BL-013-T06 reprocessing the note runs")
        after = alice.get("/api/todos?status=all").json()
        replaced = [t for t in after if t["note_id"] is not None and "client" in t["text"].lower()]
        stood = next(t for t in after if t["id"] == standalone["id"])
        check(len(replaced) == 1 and cat_names(replaced[0]) == ["Personal"],
              "BL-013-T06 reprocessing re-classifies the replaced note-linked to-do")
        check(cat_names(stood) == ["Family"] and stood["note_id"] is None,
              "BL-013-T06 reprocessing leaves a standalone to-do and its tags untouched")
    finally:
        enrich.classify_todos_batch = original


def test_backfill(alice):
    calls = {"n": 0}
    cats = by_name(alice)

    def fake_batch(texts, note_context, categories, *, timeout_s=10.0, llm_fn=None):
        calls["n"] += 1
        return [[cats["Work"]["id"]] for _ in texts]

    original = enrich.classify_todos_batch
    enrich.classify_todos_batch = fake_batch
    try:
        bare = alice.post("/api/todos", json={"text": "Untagged on purpose", "category_ids": []}).json()
        tagged = alice.post("/api/todos", json={
            "text": "Already tagged",
            "category_ids": [cats["Family"]["id"]],
        }).json()
        calls["n"] = 0
        first = alice.post("/api/todos/backfill-categories")
        check(first.status_code == 200 and first.json()["ok"] is True,
              "BL-013 backfill returns ok")
        check(first.json()["tagged"] >= 1, "BL-013 backfill tags at least the untagged to-do")
        rows = {t["id"]: t for t in alice.get("/api/todos?status=all").json()}
        check(cat_names(rows[bare["id"]]) == ["Work"],
              "BL-013 backfill classifies an untagged to-do")
        check(cat_names(rows[tagged["id"]]) == ["Family"],
              "BL-013 backfill does not retag a to-do that already has a category")
        calls["n"] = 0
        second = alice.post("/api/todos/backfill-categories")
        check(second.status_code == 200 and second.json()["tagged"] == 0,
              "BL-013 backfill is idempotent: a second call tags nothing new")
        check(cat_names(rows[tagged["id"]]) == ["Family"],
              "BL-013 backfill still has not touched the manual tag")

        # Concurrent backfill for the same user is rejected with 409.
        entered = threading.Event()
        release = threading.Event()
        def blocking_batch(texts, note_context, categories, *, timeout_s=10.0, llm_fn=None):
            entered.set()
            release.wait(timeout=3.0)
            return [[cats["Work"]["id"]] for _ in texts]

        alice.post("/api/todos", json={"text": "Concurrent untagged", "category_ids": []})
        enrich.classify_todos_batch = blocking_batch
        results = {}
        def run_first():
            results["first"] = alice.post("/api/todos/backfill-categories").status_code
        t = threading.Thread(target=run_first)
        t.start()
        check(entered.wait(timeout=2.0), "BL-013 first backfill entered classifier")
        conflict = alice.post("/api/todos/backfill-categories")
        release.set()
        t.join(timeout=3.0)
        check(
            conflict.status_code == 409 and results.get("first") == 200,
            f"BL-013 concurrent backfill returns 409 (got {conflict.status_code}, first={results.get('first')})",
        )

        # Backfill caps each run at 50 untagged to-dos.
        seen_counts = []
        def cap_batch(texts, note_context, categories, *, timeout_s=10.0, llm_fn=None):
            seen_counts.append(len(texts))
            return [[cats["Work"]["id"]] for _ in texts]
        enrich.classify_todos_batch = cap_batch
        for i in range(55):
            alice.post("/api/todos", json={"text": f"Bulk untagged {i}", "category_ids": []})
        cap_first = alice.post("/api/todos/backfill-categories")
        cap_second = alice.post("/api/todos/backfill-categories")
        check(
            cap_first.status_code == 200 and cap_first.json()["tagged"] == 50
            and cap_second.status_code == 200 and cap_second.json()["tagged"] == 5
            and seen_counts == [50, 5],
            f"BL-013 backfill caps each run at 50 items (seen={seen_counts})",
        )
    finally:
        enrich.classify_todos_batch = original


def test_bl015_t07(alice):
    cara_login = {"email": "cara@example.com", "password": "cara-pass-1234"}
    check(
        alice.post("/api/admin/users", json={**cara_login, "is_admin": False}).status_code == 200,
        "BL-015-T07 cara exists",
    )
    cara = TestClient(app)
    check(cara.post("/api/login", json=cara_login).status_code == 200, "BL-015-T07 cara signs in")
    check(len(cara.get("/api/todo-categories").json()) == 2,
          "BL-015-T07 a new user starts from the two defaults")
    for name, color in (("Family", "ochre"), ("Health", "slate"), ("Errands", "plum")):
        made = cara.post("/api/todo-categories", json={"name": name, "color_key": color})
        check(made.status_code == 200, f"BL-015-T07 {name} is allowed")
    rows = cara.get("/api/todo-categories").json()
    check(len(rows) == 5, "BL-015-T07 five categories exist")
    sixth = cara.post("/api/todo-categories", json={"name": "Sixth", "color_key": "sage"})
    check(
        sixth.status_code == 400 and sixth.json()["detail"] == "Maximum of 5 categories allowed",
        "BL-015-T07 a sixth category is rejected with 400",
    )
    check(len(cara.get("/api/todo-categories").json()) == 5,
          "BL-015-T07 the rejected create did not add a row")
    ids = [row["id"] for row in rows]
    tagged = cara.post("/api/todos", json={"text": "Wear all five", "category_ids": ids})
    check(
        tagged.status_code == 200 and len(tagged.json()["categories"]) == 5,
        "BL-015-T07 a to-do can carry five categories",
    )
    too_many = ids + [999999]
    created = cara.post("/api/todos", json={"text": "Too many", "category_ids": too_many})
    check(
        created.status_code == 400
        and created.json()["detail"] == "A to-do can have at most 5 categories",
        "BL-015-T07 assigning six categories on POST is 400",
    )
    patched = cara.patch(
        f"/api/todos/{tagged.json()['id']}",
        json={"category_ids": too_many},
    )
    check(
        patched.status_code == 400
        and patched.json()["detail"] == "A to-do can have at most 5 categories",
        "BL-015-T07 assigning six categories on PATCH is 400",
    )
    still = next(t for t in cara.get("/api/todos?status=all").json() if t["id"] == tagged.json()["id"])
    check(len(still["categories"]) == 5, "BL-015-T07 the rejected PATCH left the five links")


def test_bl015_t08(alice):
    from app.db import CATEGORY_CAP, CATEGORY_COLORS, CategoryError, _check_color

    check(CATEGORY_CAP == 5 and "plum" in CATEGORY_COLORS, "BL-015-T08 the cap is 5 and plum is a color")
    check(_check_color("plum") == "plum", "BL-015-T08 _check_color accepts plum")
    rejected = False
    try:
        _check_color("crimson")
    except CategoryError:
        rejected = True
    check(rejected, "BL-015-T08 _check_color rejects an unknown color")

    dana_login = {"email": "dana@example.com", "password": "dana-pass-1234"}
    check(
        alice.post("/api/admin/users", json={**dana_login, "is_admin": False}).status_code == 200,
        "BL-015-T08 dana exists",
    )
    dana = TestClient(app)
    check(dana.post("/api/login", json=dana_login).status_code == 200, "BL-015-T08 dana signs in")
    made = dana.post("/api/todo-categories", json={"name": "Garden", "color_key": "plum"})
    check(
        made.status_code == 200 and made.json()["color_key"] == "plum",
        "BL-015-T08 POST /api/todo-categories accepts plum",
    )
    bad = dana.post("/api/todo-categories", json={"name": "Nope", "color_key": "crimson"})
    check(bad.status_code == 400, "BL-015-T08 an unknown color key is 400")

    captured = {}

    def grab(system, user):
        captured["system"] = system
        return '{"assignments":[[]]}'

    enrich.classify_todos_batch(["one"], None, [{"id": 1, "name": "Private"}], llm_fn=grab)
    check(
        "0 to 5 category names" in captured.get("system", ""),
        "BL-015-T08 the classifier prompt says 0 to 5 category names",
    )


def test_bl016_t08():
    html = Path(__file__).resolve().parents[1].joinpath("dashboard", "index.html").read_text()
    _, _, after_pickers = html.partition("function bindCategoryPickers")
    pickers, _, after_row = after_pickers.partition("function todoRowHtml")
    row, _, _ = after_row.partition("function openDueEditor")
    full_tag = (
        'class="tag-add" data-pick-cats="${t.id}" data-ids="${catIds}">+ tag</button>'
    )
    updated_tag = (
        'class="tag-add" data-pick-cats="${todoId}" '
        'data-ids="${savedIds}">+ tag</button>'
    )
    check(
        full_tag in row,
        "BL-016-T08 todoRowHtml keeps the full + tag button beside category pills",
    )
    check(
        "length ? ''" not in row,
        "BL-016-T08 todoRowHtml does not hide + tag once a to-do is tagged",
    )
    check(
        updated_tag in pickers,
        "BL-016-T08 bindCategoryPickers keeps + tag after an in-place category update",
    )


def test_bl015_t12():
    html = Path(__file__).resolve().parents[1].joinpath("dashboard", "index.html").read_text()
    check("categories.length} / 5" in html, "BL-015-T12 the dashboard count is N / 5")
    check("categories.length < 5" in html, "BL-015-T12 the dashboard add guard is under 5")
    check("Maximum of 5 categories reached" in html, "BL-015-T12 the dashboard cap copy is 5")
    check("'plum'" in html or "plum:" in html, "BL-015-T12 the dashboard lists plum")
    check("/ 3" not in html and "Maximum of 3" not in html,
          "BL-015-T12 the dashboard has no leftover cap of 3")


def main():
    alice = TestClient(app)
    check(alice.post("/api/login", json=ALICE).status_code == 200, "alice signs in")
    check(alice.post("/api/admin/users", json={**BOB, "is_admin": False}).status_code == 200,
          "alice creates bob")
    bob = TestClient(app)
    check(bob.post("/api/login", json=BOB).status_code == 200, "bob signs in")

    test_bl013_t01(alice)
    test_bl013_t02(alice, bob)
    test_bl013_t03(alice)
    test_bl013_t04(alice, bob)
    test_bl013_t05(alice)
    test_bl013_t06(alice)
    test_backfill(alice)
    test_bl015_t07(alice)
    test_bl015_t08(alice)
    test_bl015_t12()
    test_bl016_t08()
    print("ALL PASS")


if __name__ == "__main__":
    main()
