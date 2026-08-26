# Local transcription on your home server

Running Whisper on your own machine means no API key, no per-minute bill, and
no recording of your voice ever leaving the house. The cost is time: a CPU
transcribes slower than a hosted GPU. Since processing is a background job —
you speak, the device syncs, the note appears a few minutes later — that
trade is usually the right one.

## Yes, a model fits in 16 GB with no GPU

Comfortably. The thing that makes it work is **faster-whisper**, which runs
Whisper through CTranslate2 instead of PyTorch. Two consequences:

- **int8 quantisation.** Weights are stored as 8-bit integers rather than
  32-bit floats, which cuts memory to roughly a quarter with a quality loss
  that is hard to hear.
- **No PyTorch.** You skip a ~2 GB dependency that exists mostly to train
  models you are not training.

Whisper is not a large language model. Even the largest checkpoint is 1.5 B
parameters — an order of magnitude below the 7–8 B models that make people
worry about RAM. Your 16 GB is not the constraint; your core count is what
sets the speed.

## Which model to pick

Measured on a 6-core desktop CPU with int8, no GPU. "Speed" is **× real time**
— 2× means a 10-minute recording takes 5 minutes to transcribe.

| `WHISPER_MODEL` | Params | RAM (int8) | Speed | German quality | Verdict |
|---|---|---|---|---|---|
| `tiny` | 39 M | ~0.2 GB | ~10× | poor | Only to prove the pipeline runs |
| `base` | 74 M | ~0.3 GB | ~7× | weak | Still drops words in German |
| `small` | 244 M | ~0.6 GB | ~4× | usable | Good fallback if turbo is too slow |
| `medium` | 769 M | ~1.5 GB | ~1.5× | good | Superseded — turbo is better *and* faster, once its source is trustworthy |
| `large-v3-turbo` | 809 M | ~1.6 GB | ~2.5× | very good | Fast, but see the repo-id warning below |
| **`large-v3`** | **1550 M** | **~3.1 GB** | **~0.8×** | **best** | **Start here** |

**Use `large-v3` for now, pinned to `Systran/faster-whisper-large-v3`.**
`large-v3-turbo` would normally be the pick — it's `large-v3` with the decoder
cut from 32 layers to 4, keeping almost all the accuracy at roughly 3× the
speed. But `faster-whisper`'s *built-in* alias for `large-v3-turbo` resolves
to a Hugging Face namespace that was abandoned and then re-claimed by an
unverified account presenting itself as Dropbox — checked 2026-07-29, when the
original `mobiuslabsgmbh` org no longer existed and requests for it redirected
to a `dropbox-dash` org created in October 2025 with `isVerified: false`.
Until a turbo checkpoint from a verified source is adopted, `large-v3` is
slower but not at the mercy of that mapping. Note this means transcription runs a little slower
than real time — fine for the background-job use case here, just don't expect
the ~2.5× speedup turbo would give you.

Whichever model you use, **always pin `WHISPER_MODEL` to a full `org/repo`
id**, never a bare size string like `large-v3-turbo` — bare strings go through
`faster-whisper`'s own hardcoded (and in the turbo case, compromised) name
table instead of hitting Hugging Face directly.

Peak memory in practice is around 2.5 GB for turbo, roughly double that for
`large-v3` — the weights plus the audio buffer and working set. The compose
file caps the container at 6 GB, which leaves headroom without letting a
runaway job swap your server.

Two things that would change the recommendation:

- **English only?** `distil-large-v3` is faster still. It does not do German,
  so with `LANGUAGES=de,en` it is not an option for you.
- **Fewer than 4 cores?** Drop to `small`. Turbo on a 2-core box runs slower
  than real time, and a backlog builds up faster than it drains.

## Turning it on

Already the default in `backend/.env.example`:

```bash
TRANSCRIBE_ENGINE=local
WHISPER_MODEL=Systran/faster-whisper-large-v3
WHISPER_COMPUTE_TYPE=int8
```

The Docker image needs to be built with the extra dependency — the default in
`docker-compose.yml` already does this:

```bash
docker compose build --build-arg WITH_LOCAL_STT=1
docker compose up -d
```

Outside Docker: `pip install -r backend/requirements-local.txt`.

The weights download on first use (~3.1 GB for `large-v3`) into the
`pocketscribe-models` volume and are reused afterwards. **The first start after
a fresh install is slow** — watch it with `docker compose logs -f backend`;
you are waiting for `whisper model 'Systran/faster-whisper-large-v3' ready`.
The model loads at startup rather than on the first recording, so the first
note of the day is not the one that pays for it.

## Tuning

| Setting | What it does |
|---|---|
| `WHISPER_THREADS` | `0` auto-detects. If transcription starves everything else on the box, set it to physical cores minus one. |
| `WHISPER_BEAM_SIZE` | `1` (greedy) is the default. `5` explores more candidates for maybe 1–2% accuracy at roughly double the time. Not worth it for voice notes. |
| `WHISPER_COMPUTE_TYPE` | `int8` is the default. `int8_float32` is slightly more accurate and slightly slower. `float32` uses 4× the RAM for no audible gain on CPU. |
| `WHISPER_VAD` | Voice-activity detection, on by default. It skips silence rather than transcribing it, which both speeds things up and stops Whisper from hallucinating text into quiet passages. |
| `LANGUAGES` | `de,en` auto-detects per recording. A single value pins the decoder — a little faster and more accurate, but it will mistranscribe the other language rather than switch. |

## Enrichment (titles, summaries, to-dos) stays separate

Transcription and enrichment are different stages with different needs. With
`TRANSCRIBE_ENGINE=local` and `LLM_ENGINE=mock` you get **real transcripts of
what you actually said** with no API key at all — the mock enricher strips
filler words, derives a title, and pulls out action items from that real text
using heuristics. Titles are plainer than a hosted model's, and meeting summaries are
just the opening sentences.

Set `LLM_ENGINE=cloud` with `CORTECS_API_KEY` when you want better titles
and real summaries. Only the transcript text is sent, never the audio — and
only for **meetings**: quick notes are always enriched on this machine.

A small local model via Ollama is also an option — no API key, and titles/
summaries/to-dos beat the mock heuristics. See
[docs/LOCAL_LLM.md](LOCAL_LLM.md) for the model choice, setup, and the RAM
trade-off of running it alongside Whisper.

## When it goes wrong

**"faster-whisper is not installed; using mock"** — the image was built
without the dependency. Rebuild with `--build-arg WITH_LOCAL_STT=1`.

**Notes come back with the canned "quarterly report to Sarah" text** — that is
the mock transcript. Check `curl localhost:8080/health`: if
`transcribe_engine` is not `local`, the setting did not reach the container.

**A recording fails with "produced no words"** — Whisper genuinely heard
nothing. Usually the microphone gain (`ES8311_MIC_GAIN` in the firmware), not
the transcriber. Play the audio back from the dashboard to confirm.

**Transcription is slower than the table suggests** — check `docker stats`
during a job. If the container is not using several cores, `WHISPER_THREADS`
is likely set too low. Also worth checking: a laptop-class CPU that thermally
throttles, or the `deploy.resources.limits.memory` ceiling forcing swap.
