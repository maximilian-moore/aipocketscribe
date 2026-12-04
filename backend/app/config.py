"""Central configuration, loaded from environment / .env."""
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=".env", extra="ignore")

    # --- auth / accounts -----------------------------------------------------
    # Signs session cookies and hashes device tokens. Leave empty and one is
    # generated on first start and persisted in DATA_DIR/.session_secret.
    # Changing it logs everyone out and invalidates every device token.
    secret_key: str = ""
    session_days: int = 30
    # Set true once the backend is served over HTTPS (it is, if you followed
    # docs/DEPLOY_HOME_SERVER.md) so the cookie can never leak over plain http.
    cookie_secure: bool = False
    # Let anyone create an account. Off by default: this is your server, and an
    # admin can add people from Settings → Users.
    allow_registration: bool = False

    # First-run bootstrap only — an account is created from these if the
    # database has no users yet. Afterwards they are ignored: change the
    # password in the dashboard, not here.
    admin_email: str = ""
    admin_password: str = ""

    # Legacy single-user settings, still honoured by the first-run bootstrap so
    # an existing install keeps its password and its already-paired device.
    dashboard_password: str = ""
    device_pairing_token: str = ""

    # --- engines --------------------------------------------------------------
    # Default is "mock" so the whole stack runs end-to-end with NO API keys.
    # transcribe_engine: "mock" | "local" | "cloud" — "local" runs faster-whisper
    # on this machine's CPU (docs/LOCAL_WHISPER.md); "cloud" calls OpenAI.
    # llm_engine: "mock" | "local" | "cortecs" (plus the legacy spelling
    # "cloud", still honoured — see engines/llm.py) — "local" runs a small
    # model on this machine via Ollama (docs/LOCAL_LLM.md).
    #
    # Cortecs is the ONLY remote provider, by product decision: it is
    # EU-hosted and operates zero data retention, which is the bar this
    # project holds anything leaving the machine to. Anthropic and OpenRouter
    # were both removed outright rather than left configurable — a provider
    # that does not exist cannot be reached by a fallback, a stale .env or a
    # future edit. Adding one back means re-answering the privacy question,
    # which is exactly the point.
    transcribe_engine: str = "mock"
    llm_engine: str = "mock"

    # cloud keys
    openai_api_key: str = ""
    openai_transcribe_model: str = "whisper-1"

    # Cortecs: the one remote enrichment provider. EU-hosted, zero data
    # retention, and OpenAI-compatible, so it reuses the `openai` client.
    # Reached only for MEETINGS (see engines/llm.py's note_providers /
    # meeting_providers) and in practice only for meetings too long for the
    # local model — notes never leave the box at all.
    # cortecs_model must be the exact id Cortecs's Models API returns
    # (GET /v1/models); llm.warmup_remote() resolves it against that list at
    # startup so a typo surfaces in the boot log instead of on the first
    # meeting too long for the local model. cortecs_classify_model is optional
    # — blank means "use cortecs_model for both tiers", the common case.
    cortecs_api_key: str = ""
    cortecs_base_url: str = "https://api.cortecs.ai/v1"
    cortecs_model: str = "deepseek-v4-flash:latest"
    cortecs_classify_model: str = ""


    # --- local speech-to-text (faster-whisper, CPU) --------------------------
    # See docs/LOCAL_WHISPER.md for the size/quality/RAM trade-off. "small" is
    # the safe default; "large-v3-turbo" is the pick for a 16 GB box.
    whisper_model: str = "small"
    whisper_device: str = "cpu"
    whisper_compute_type: str = "int8"   # int8 quarters RAM vs float32 on CPU
    whisper_threads: int = 0             # 0 = let CTranslate2 choose
    whisper_beam_size: int = 1           # 1 = greedy; 5 is slower, marginally better
    whisper_vad: bool = True             # skip silence instead of transcribing it
    whisper_download_root: str = "/models"   # persist the weights between restarts

    # --- live draft transcript (MA-ADR-05) -----------------------------------
    # Two tiers, for two different jobs. whisper_model above is the FINAL
    # transcript and is picked for accuracy; on the deployment target it runs
    # slower than real time, so it cannot show a speaker their own words while
    # they are still talking. This model is the draft: it runs server-side over
    # the chunks uploaded so far, several times faster than real time, and its
    # output is thrown away and replaced word for word by the final pass.
    #
    # The draft is never enriched and never becomes a note or a to-do, so its
    # errors cost nothing but a moment of a wrong word on screen — which is why
    # a small model is the right trade here and a large one is not.
    #
    # Pinned to a full org/repo id, never a bare size string. That rule is not
    # stylistic: a bare name resolves through faster-whisper's own hardcoded
    # table, and docs/SECURITY_FINDINGS.md §1 records that table's
    # `large-v3-turbo` entry having been taken over by an abandoned-namespace
    # squat impersonating Dropbox. `Systran/faster-whisper-small` is the
    # multilingual small model, which this project needs (LANGUAGES=de,en) —
    # do not swap in a distil-whisper build, those are English only.
    whisper_draft_model: str = "Systran/faster-whisper-small"
    # Floor on how often the draft model may actually run, per recording. The
    # app polls every 3 s (MA-ADR-06); without this the server would re-run
    # transcription 20 times a minute. Each run decodes only the audio that
    # arrived since the last one (app/draft.py), so this also bounds how much
    # work one run does, and with it the CPU the draft tier can take from the
    # final pass.
    draft_interval_s: int = 15
    # OFF by default, and slated for removal — see docs/PROJECT_STATUS.md,
    # "The live draft transcript is deprecated (2026-09-07)".
    #
    # Two reasons, and neither is about RAM. The draft is produced by a
    # *different, smaller* model than the final transcript, so the words on
    # screen while someone is still speaking can disagree with the words they
    # are given once the recording finishes — a wrong answer shown
    # confidently is worse for the user than no answer at all. And it buys
    # nothing downstream: the draft is discarded on completion and
    # pipeline.py re-transcribes the whole file from scratch, so it is
    # additional work, not a head start on the final pass.
    #
    # Off switches the endpoint to always-empty rather than removing it, so
    # the recording screen keeps working either way.
    draft_enabled: bool = False

    # --- local LLM (Ollama, CPU) ----------------------------------------------
    # gemma4:e4b is the recommended and only supported model — see
    # docs/LOCAL_LLM.md and deploy/pull-model.sh. Measured CPU-only on a
    # 1-hour meeting (eval/, 2026-08-23): 6/6 topics, 9/9 decisions, 11/14
    # to-dos, zero wrong owners, zero fabrications. The alternatives tested
    # were not acceptable: gemma4:e2b invented decisions (promoted "consider
    # X" / "explore Y" into decisions[]) and reversed a to-do's owner;
    # qwen2.5:7b fabricated an action item with a deadline that appears
    # nowhere in the transcript. Any Ollama tag still works via OLLAMA_MODEL,
    # but nothing else is recommended or documented.
    ollama_url: str = "http://localhost:11434"
    ollama_model: str = "gemma4:e4b"
    # CPU-only, plus a possible cold model load. Sized for a full meeting
    # transcript in one call (grammar-constrained JSON, see engines/llm.py).
    #
    # Raised 1200 -> 3600 on 2026-08-23. The old value was set from a
    # ~14 min measurement, but the eval then measured gemma4:e4b taking
    # **1411 s (23.5 min)** CPU-only on a 43k-char / 1-hour transcript on an
    # i7-11370H — i.e. the previous default would have killed a routine
    # enrichment. The deployment target (i5-9500T) is slower again, so on a
    # 1-hour meeting expect 35-47 min there; a longer meeting or a bigger
    # model needs more still. A generous ceiling costs nothing when the call
    # succeeds — it only bounds how long a genuinely hung request hangs — so
    # this is deliberately well clear of the measurement rather than just
    # above it.
    ollama_timeout_s: int = 3600
    # Ollama's own default is 0.8, which is far too hot for extraction: at that
    # setting the eval measured local models inventing due dates and owners and
    # rounding figures away. 0.1-0.2 is the working range for this workload.
    llm_temperature: float = 0.2
    # Ceiling for the num_ctx engines/llm.py asks Ollama for. gemma4:e4b
    # natively supports 128k tokens, so the model is not what binds here —
    # the KV cache is. num_ctx is allocated up front, and on the CPU-only
    # deployment target (i5-9500T) a 128k window is neither affordable in RAM
    # nor survivable in wall clock: the eval already measured 1411 s for a
    # 43k-char transcript at 32768. 32768 is the largest window this stack has
    # actually been measured at, so it stays the ceiling until a bigger one is
    # measured rather than assumed.
    ollama_num_ctx_max: int = 32768

    # --- behaviour -----------------------------------------------------------
    languages: str = "de,en"
    data_dir: str = "/data"
    keep_audio: bool = True
    max_meeting_minutes: int = 120

    # Long transcripts are split into overlapping chunks and processed
    # map-reduce style instead of one giant prompt — a safety net for
    # transcripts near the model's real context ceiling, not the default
    # path: with grammar-constrained decoding (engines/llm.py), a single
    # ~97,600-char / ~90-minute meeting transcript measured reliable at
    # num_ctx=32768 (~13.9 min, valid JSON, no hallucinated dates) — faster
    # and higher-quality than chunking the same transcript (~5.6 min on a
    # quarter-length sample, extrapolating well past chunked's total). Kept
    # comfortably under the model's ~32k-token / ~130k-char ceiling so an
    # outlier transcript still falls through to chunking instead of being
    # silently truncated. Char-based, not token-based: no tokenizer
    # dependency, and the approximation is good enough here.
    enrich_chunk_threshold_chars: int = 95_000   # below this: one LLM call
    enrich_chunk_chars: int = 6000
    enrich_chunk_overlap_chars: int = 400

    # The longest meeting transcript the LOCAL model is allowed to summarise.
    # Above this, engines/enrich.py skips the local model rather than sending
    # it a prompt it cannot hold: a meeting is summarised in ONE call (topics
    # do not merge across chunks — see _analyze_meeting_llm), so there is no
    # chunking fallback to catch an over-long one, and the failure mode
    # without this cap is silent, not loud — the transcript gets truncated to
    # fit ollama_num_ctx_max and the model summarises only the tail, with
    # enrich_status="ok" and nothing to show that half the meeting is missing.
    #
    # 90,000 is set from measurement, not from the model's spec. gemma4:e4b
    # advertises a 128k-token window, but ollama_num_ctx_max above caps the
    # real window at 32768. At the ~4 chars/token this workload actually
    # tokenises at, 90k chars is ~22.5k tokens, leaving room for the ~8k-token
    # JSON answer inside 32768 — and it sits just under the ~97,600-char
    # transcript the eval measured coming back reliable at that window
    # (2026-08-23: valid JSON, no hallucinated dates).
    #
    # Over the cap the meeting goes to a remote provider if one is configured,
    # and is otherwise stored un-enriched with enrich_status="too_long". The
    # transcript and audio are unaffected — only the summary is withheld.
    meeting_local_max_chars: int = 90_000

    # how many recent items the device browses
    device_list_limit: int = 20

    @property
    def language_hints(self) -> list[str]:
        return [x.strip() for x in self.languages.split(",") if x.strip()]

    @property
    def whisper_language(self) -> str | None:
        """None means auto-detect. Pinning one language is faster and a little
        more accurate, but only if you never switch — LANGUAGES=de,en stays auto."""
        hints = self.language_hints
        return hints[0] if len(hints) == 1 else None


settings = Settings()
