"""The v5 meeting shape: topics[], global open[], plain-string todos[].

Guards the shape decisions the eval paid for: no date arithmetic, no asserted
topic count, no per-topic open[] (which stole real to-dos), and no format
contract on to-do strings (removing it took owner capture from 9/17 to 21/21).
"""
import os
import sys
from pathlib import Path

os.environ.setdefault("DATA_DIR", str(Path(__file__).parent / ".tmp_meeting_schema"))
sys.path.insert(0, str(Path(__file__).parent))

from app.engines import enrich


def test_schema_keys():
    props = enrich._MEETING_SCHEMA["properties"]
    assert set(props) == {"title", "tags", "topics", "todos", "open"}
    topic = props["topics"]["items"]["properties"]
    assert set(topic) == {"headline", "discussion", "decisions"}
    assert props["todos"]["items"]["type"] == "string", "v5 todos are plain strings"
    assert props["open"]["items"]["type"] == "string"
    assert "numbers" not in props, "numbers[] was dropped in v5"
    assert "category" not in props, "category was dropped in v5"


def test_open_is_global_not_per_topic():
    # Nested per-topic this got ~24 slots instead of one and filled several
    # with real action items, costing 3 to-dos including two firm ones.
    assert "open" not in enrich._MEETING_SCHEMA["properties"]["topics"]["items"]["properties"]
    assert "open" in enrich._MEETING_SCHEMA["properties"]


def test_prompt_forbids_date_arithmetic_and_topic_counts():
    p = enrich._meeting_system_prompt("en")
    low = p.lower()
    assert "arithmetic" in low, "must forbid resolving spoken deadlines"
    assert "do not aim for any particular number" in low, "must not assert a topic count"
    assert "at most 4 sentences" in low, "discussion length cap must be stated"
    assert "explicitly refused to commit" in low, "dateless commitments are still to-dos"


def test_normalise_meeting_coerces_and_defaults():
    out = enrich._normalise_meeting({
        "title": "  Ops Review  ",
        "tags": "peak, hiring",
        "topics": [
            {"headline": "Peak", "discussion": "d", "decisions": ["Approve"]},
            {"headline": "", "discussion": "x", "decisions": []},       # dropped: no headline
            {"headline": "Lease", "discussion": "y"},                   # decisions defaults to []
        ],
        "todos": ["Marcus to sign the rate card before Friday", "", 7],
        "open": ["Shuttle parked", None],
    }, "raw transcript")
    assert out["title"] == "Ops Review"
    assert out["tags"] == ["peak", "hiring"]
    assert [t["headline"] for t in out["topics"]] == ["Peak", "Lease"]
    assert out["topics"][1]["decisions"] == []
    assert out["todos"] == ["Marcus to sign the rate card before Friday"]
    assert out["open"] == ["Shuttle parked"]


def test_normalise_meeting_missing_everything():
    out = enrich._normalise_meeting({}, "raw transcript")
    assert out["title"] == "Untitled meeting"
    assert out["topics"] == [] and out["todos"] == [] and out["open"] == []


def test_normalise_meeting_ignores_non_dict_topics():
    out = enrich._normalise_meeting({"topics": ["not a dict", None, 3]}, "t")
    assert out["topics"] == []


if __name__ == "__main__":
    test_schema_keys()
    test_open_is_global_not_per_topic()
    test_prompt_forbids_date_arithmetic_and_topic_counts()
    test_normalise_meeting_coerces_and_defaults()
    test_normalise_meeting_missing_everything()
    test_normalise_meeting_ignores_non_dict_topics()
    print("ok test_enrich_meeting_schema")
