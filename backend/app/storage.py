"""Filesystem storage: buffer upload chunks, reassemble into one audio file.

Contract (shared with firmware + tools/device_sim.py): the device records ONE
audio file per recording and uploads it as ordered byte-range chunks. Chunk 0
carries the file header (e.g. the 44-byte WAV header); every later chunk is a
raw continuation of the same file. Reassembly is therefore a verbatim
concatenation in sequence order — no per-chunk header handling — so the
reassembled file is byte-identical to what the device recorded.

Chunks are stored per-recording so an interrupted upload can resume by seq
(the device asks GET /device/uploads/{uid} and continues from `next_seq`), and
everything is filed under the owning account's id: `uid` comes from the device,
two accounts may well pick the same one, and without that prefix one user's
upload would silently overwrite another's audio.
"""
from __future__ import annotations

import logging
import re
import shutil
from pathlib import Path

from .config import settings

log = logging.getLogger("pocketscribe.storage")

_DATA = Path(settings.data_dir)
_INCOMING = _DATA / "incoming"
_AUDIO = _DATA / "audio"

_SAFE = re.compile(r"[^A-Za-z0-9_.-]")


_MAX_COMPONENT = 100


def _safe(uid: str) -> str:
    """Turn a device-supplied uid into ONE ordinary filename.

    Two distinct jobs, and missing either one breaks tenancy:

    1. Replace separators, so `../../etc/x` cannot become a path.
    2. Reject names made *only* of dots. `.` and `..` are not filenames at
       all — they name a directory and its parent — so `incoming/u2/..`
       resolves to `incoming/`, which every account shares. A device sending
       `recording_uid=..` would then read back another account's chunks.
    """
    cleaned = _SAFE.sub("_", uid)[:_MAX_COMPONENT]
    if not cleaned:
        return "unknown"
    if set(cleaned) <= {"."}:
        # Prefixed, not discarded: "_.." is an ordinary name, and two
        # different degenerate uids stay distinct from each other.
        return "_" + cleaned
    return cleaned


def user_audio_dir(user_id: int) -> Path:
    return _AUDIO / f"u{int(user_id)}"


def _under(root: Path, path: Path) -> Path:
    """Assert `path` really is inside `root` before anything is written there.

    _safe() should already make this impossible. It is checked anyway because
    the cost is one resolve() and the failure mode is one account reading
    another's audio.
    """
    resolved = path.resolve()
    if not resolved.is_relative_to(root.resolve()):
        raise ValueError(f"refusing to use {resolved}: outside {root}")
    return resolved


def _chunk_dir_path(user_id: int, uid: str) -> Path:
    """Where this recording's parts live. Creates nothing — read-only callers
    (and anything reachable by GET) must not leave directories behind."""
    root = _INCOMING / f"u{int(user_id)}"
    return _under(root, root / _safe(uid))


def chunk_dir(user_id: int, uid: str) -> Path:
    (_INCOMING / f"u{int(user_id)}").mkdir(parents=True, exist_ok=True)
    d = _chunk_dir_path(user_id, uid)
    d.mkdir(parents=True, exist_ok=True)
    return d


def save_chunk(user_id: int, uid: str, seq: int, data: bytes) -> None:
    (chunk_dir(user_id, uid) / f"{int(seq):06d}.part").write_bytes(data)


def has_chunk(user_id: int, uid: str, seq: int) -> bool:
    return (_chunk_dir_path(user_id, uid) / f"{int(seq):06d}.part").exists()


def reset_chunks(user_id: int, uid: str) -> None:
    """Drop every buffered part for this recording.

    Called when seq 0 arrives, because that always means "start this file from
    the beginning". Without it, a re-upload at a different chunk size would
    leave the longer tail of the *previous* attempt behind, and assemble()
    would happily concatenate those stale parts onto the end of the new file.
    """
    d = _chunk_dir_path(user_id, uid)
    if not d.exists():
        return
    _unlink_parts(d)


def discard_chunks(user_id: int, uid: str, *, strict: bool = False) -> bool:
    """Drop a buffered upload and the directory holding it.

    Distinct from reset_chunks(), which is the upload path's own "start this
    file from the beginning" and deliberately leaves the directory in place for
    the chunks about to arrive. Nothing more is coming here: this is the app's
    connection check taking back the one chunk it sent to prove /ingest works
    (MA-27), and an empty directory left behind on every run is the small leak
    that check would otherwise be.

    Returns whether there was anything to drop, so a caller can tell "cleaned
    up" from "there was nothing there" rather than guessing.
    """
    d = _chunk_dir_path(user_id, uid)
    if not d.exists():
        return False
    had = any(d.glob("*.part"))
    _unlink_parts(d, strict=strict)
    try:
        d.rmdir()
    except OSError as e:
        # Something is still in there, or still holding it open. The parts are
        # gone either way, which is the part that matters.
        log.warning("could not remove %s: %s", d, e)
    return had


def _unlink_parts(d: Path, *, strict: bool = False) -> None:
    """Delete this recording's buffered parts, tolerating one being busy.

    `missing_ok=True` covers only FileNotFoundError. The live draft transcript
    reads these same files from a background thread, and on Windows unlinking a
    file another thread has open raises PermissionError — which, escaping from
    the final chunk's request, would 500 the upload *after* the row was
    committed and *before* the pipeline was enqueued, stranding the recording
    in `received`. A stranded part is untidy; a stranded recording is a lost
    one, so the read is never allowed to break the write.
    """
    for p in d.glob("*.part"):
        try:
            p.unlink(missing_ok=True)
        except OSError as e:
            if strict:
                raise
            log.warning("could not remove %s yet: %s", p, e)


def chunk_progress(user_id: int, uid: str) -> tuple[int, int]:
    """How much of this recording is already buffered: (next_seq, bytes).

    Only the *contiguous* run starting at seq 0 counts. Parts sitting past a
    gap cannot be resumed onto — the device would skip the missing piece and
    the reassembled audio would be silently wrong — so the run stops at the
    first hole and everything beyond it is ignored.
    """
    d = _chunk_dir_path(user_id, uid)
    if not d.exists():
        return 0, 0
    seq, total = 0, 0
    while True:
        part = d / f"{seq:06d}.part"
        try:
            total += part.stat().st_size
        except FileNotFoundError:
            return seq, total
        seq += 1


def prefix_state(user_id: int, uid: str, *, from_seq: int = 0,
                 from_bytes: int = 0) -> tuple[list[Path], int]:
    """The contiguous run of buffered chunks: (paths in seq order, total bytes).

    Same rule as chunk_progress(): the run stops at the first gap, because a
    part sitting past a hole is not part of a playable prefix. Returns paths
    rather than contents — the live draft transcript (engines/transcribe.py)
    streams them into a temp file, and a 38-minute PCM recording is ~73 MB,
    which is not a thing to hold in memory to answer a poll.

    `from_seq`/`from_bytes` continue a run the caller has already measured, so
    a poll behind a long recording re-stats only what is new rather than the
    whole directory every three seconds. The returned list still starts at seq
    0, because that is what a reader of the audio needs. A caller passing an
    offset has to cope with the run having been reset underneath it — seq 0
    arriving again wipes the directory — and the byte total coming back
    *smaller* than what was passed in is the signal for that.

    Creates nothing: this is reachable by GET.
    """
    d = _chunk_dir_path(user_id, uid)
    if not d.exists():
        return [], 0
    parts = [d / f"{seq:06d}.part" for seq in range(from_seq)]
    total = from_bytes
    seq = from_seq
    while True:
        part = d / f"{seq:06d}.part"
        try:
            total += part.stat().st_size
        except OSError:
            # Missing, or vanished as the upload path cleaned up behind us.
            return parts, total
        parts.append(part)
        seq += 1


def has_pending_chunks(user_id: int, uid: str) -> bool:
    """Is there a buffered upload for this recording?

    Distinguishes "this account has an upload in flight under that uid" from
    "that uid means nothing here" — which is what lets the draft and progress
    endpoints 404 on another account's uid instead of reporting an empty
    upload. Creates nothing.
    """
    return _chunk_dir_path(user_id, uid).exists()


def assemble(user_id: int, uid: str, ext: str = "wav") -> Path:
    """Concatenate stored chunks verbatim in seq order; return the audio path."""
    out_dir = user_audio_dir(user_id)
    out_dir.mkdir(parents=True, exist_ok=True)
    out = _under(out_dir, out_dir / f"{_safe(uid)}.{_safe(ext)}")
    parts = sorted(chunk_dir(user_id, uid).glob("*.part"))
    with out.open("wb") as w:
        for part in parts:
            w.write(part.read_bytes())
    return out


def audio_path(user_id: int, uid: str, ext: str = "wav") -> Path:
    root = user_audio_dir(user_id)
    root.mkdir(parents=True, exist_ok=True)
    return _under(root, root / f"{_safe(uid)}.{_safe(ext)}")


def cleanup_chunks(user_id: int, uid: str) -> None:
    d = _chunk_dir_path(user_id, uid)
    if not d.exists():
        return
    _unlink_parts(d)
    try:
        d.rmdir()
    except OSError:
        pass


def delete_user_data(user_id: int) -> None:
    """Remove every audio file and pending chunk belonging to one account."""
    for d in (user_audio_dir(user_id), _INCOMING / f"u{int(user_id)}"):
        shutil.rmtree(d, ignore_errors=True)


def delete_audio(user_id: int, path: str | Path | None) -> bool:
    """Remove ONE recording's audio file. Returns whether it is now gone.

    The ownership check is the point: `path` comes out of a database row, and
    deleting a note must never be able to remove a file belonging to another
    account. A path this user does not own is refused rather than unlinked.
    """
    if not owns(user_id, path):
        log.warning("refusing to delete %s: not user #%s's audio", path, user_id)
        return False
    try:
        Path(path).unlink(missing_ok=True)
    except OSError as e:
        # The row is already gone by the time we get here, so a stranded file
        # is untidy rather than harmful — say so and carry on.
        log.warning("could not delete %s: %s", path, e)
        return False
    return True


def owns(user_id: int, path: str | Path | None) -> bool:
    """Is `path` inside this user's audio directory?

    Recording rows store an absolute path, and paths written before the
    multi-user upgrade sit directly in data/audio/. Those are legitimately the
    bootstrap admin's, so a legacy path is accepted; anything under *another*
    user's directory is not.
    """
    if not path:
        return False
    p = Path(path).resolve()
    if p.is_relative_to(user_audio_dir(user_id).resolve()):
        return True
    # legacy layout: data/audio/<uid>.wav, with no user directory in between
    return p.parent == _AUDIO.resolve()
