# Contributing

Thanks for taking a look. This is a small self-hosted project — issues,
questions and pull requests are all welcome.

By submitting a contribution, you confirm that you wrote it or have the right
to submit it. You license it under the [AGPL-3.0](LICENSE), the same terms as
the rest of the project, and you also allow the maintainer to distribute it
under other terms, for example in app stores. If you can't agree to this,
please open an issue instead of a pull request.

## Getting set up

```bash
git clone https://github.com/maximilian-moore/aipocketscribe.git
cd aipocketscribe
python -m venv .venv && . .venv/bin/activate
pip install -r backend/requirements.txt
```

You do **not** need the hardware, an API key, or a GPU to work on the backend or
the dashboard. The engines default to `mock`, and `tools/device_sim.py` speaks
the same HTTP contract as the real firmware.

## Running the tests

This is exactly what CI runs:

```bash
cd backend
for t in test_*.py; do TRANSCRIBE_ENGINE=mock LLM_ENGINE=mock python "$t"; done
```

Every test file is a standalone script that builds its own temporary `DATA_DIR`,
so they can be run individually and in any order. There is no pytest, no
fixtures file, and no shared state between them. A new test should follow the
same shape.

The whole suite is **keyless** by design. If a change makes a test need an API
key, that is a signal the change is wrong, not that the test needs a key.

## Two things that are easy to get wrong

### Tenancy

Every user-owned row carries a `user_id`, and that column is the security
boundary. No handler may query `Recording`, `Note`, `Todo` or `Device` without
filtering on it.

A device-supplied `uid` is only unique *within* an account, which is why its
unique index is composite — never look one up without the owning account
alongside it. `backend/test_multiuser.py` exists to catch exactly this class of
mistake; if you touch a query, run it.

### The device is offline-first

The radio comes up only on an explicit user action or the guarded idle
auto-sync. Anything the screen shows with the radio off has to survive a deep
sleep — which is a chip reset — so it lives in NVS or on the microSD card,
never in a global.

## Changing the firmware

**Read [`docs/FIRMWARE_FOR_AGENTS.md`](docs/FIRMWARE_FOR_AGENTS.md) first.** CI
does not build the firmware, so a firmware change is unverified unless you run
the loop that file describes: compile for the real target, render the screens on
the host, and exercise the HTTP contract against a running backend. It also
lists the board's hard constraints — no PSRAM, deep sleep wipes RAM, every
e-paper refresh blocks the loop.

If you cannot flash a board, say so in the pull request. An unflashed firmware
change is still worth reviewing; it just should not be described as tested.

## Pull requests

- Keep changes focused. One concern per PR.
- Run the test suite before pushing.
- Explain *why* in the description — the diff already shows the what.
- If you changed behaviour a self-hoster would notice, update the relevant file
  in `docs/`.
