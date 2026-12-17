"""Provider-agnostic LLM text engine (the analysis "brain").

Supports a local model via Ollama and exactly one remote — Cortecs, which is
EU-hosted and operates zero data retention — chosen by settings.llm_engine.
Callers pass a system + user prompt and a tier ("cheap" for
classification/extraction, "strong" for drafting/summaries) and get back plain
text. If no provider is usable, `available()` is False and callers fall back to
their built-in mock heuristics — so the stack always runs.

Cortecs is the only remote provider by product decision, not by accident of
what has been wired up. Anthropic and OpenRouter both used to be here and were
removed outright rather than de-preferred: a provider that does not exist
cannot be reached by a fallback, a config typo, a stale .env or a future edit.
Privacy is a property this codebase enforces structurally, so adding a remote
back is a deliberate act that has to answer for where the transcript goes.

Which providers a given piece of text may reach is NOT a property of this
module's global chain — it is chosen per call site, via `note_providers()` and
`meeting_providers()`. See their docstrings for why.
"""
from __future__ import annotations

import logging

from ..config import settings

log = logging.getLogger("pocketscribe.llm")


# Every provider that leaves this machine. Anything not listed here is local.
# A tuple of one, deliberately: the plural shape keeps the routing code honest
# about the local/remote boundary without implying a menu to choose from.
REMOTE_PROVIDERS = ("cortecs",)


def remote_providers() -> list[str]:
    """The configured remote provider, or nothing.

    A key alone is not enough — Cortecs needs a model ID too, and a half
    configuration should read as "no remote" rather than fail at the first
    meeting long enough to need one.
    """
    if settings.cortecs_api_key and settings.cortecs_model:
        return ["cortecs"]
    return []


def providers_in_order() -> list[str]:
    """Every provider this deployment could use, in preference order. Empty
    list -> mock.

    "local" (Ollama) is the only engine that gets a same-call fallback behind
    it: it's the one most likely to be temporarily unreachable (a process on
    the same machine, not a hosted API). A configured remote engine is trusted
    on its own — no local attempt gets inserted in front of an explicit choice.

    This is the deployment's *capability*, not a permission. Do not pass it to
    complete() for user content; pass note_providers() or meeting_providers().
    """
    engine = settings.llm_engine
    remotes = remote_providers()
    # "cloud" is this repo's long-standing spelling for "use a hosted API" and
    # is what .env.example documented; keep it working alongside the explicit
    # names. It used to resolve to Anthropic, which no longer exists here.
    if engine == "cloud":
        return remotes
    if engine == "local":
        return ["local"] + remotes
    if engine in REMOTE_PROVIDERS:
        return [engine] if engine in remotes else []
    # allow a configured remote as an implicit default (e.g. LLM_ENGINE unset)
    return remotes


def note_providers() -> list[str]:
    """Providers a NOTE may be sent to: the local model, or nothing at all.

    A quick note is a few sentences about the user's own day. It is never
    worth shipping to a third-party API, and PRD R1 says so outright.

    This function, not a gate at the top of the caller, is the enforcement
    point — and that distinction is the whole reason it exists. Checking
    `local_available()` before calling complete() only decides whether to
    *start* down the LLM path; complete() then walks its entire chain, so a
    local Ollama hiccup on a box that also holds a remote key used to hand the
    note straight to that remote. Passing this list in makes the boundary the
    call itself: there is no second candidate to fall through to.
    """
    return ["local"] if "local" in providers_in_order() else []


def meeting_providers() -> list[str]:
    """Providers a MEETING may be sent to: the local model first, then a
    configured remote.

    A meeting is the one workload where a remote is acceptable — it is long
    enough that the summary is the product, and above
    settings.meeting_local_max_chars a remote is the *only* option, because
    the transcript no longer fits the local model's measured window (see
    engines/enrich.py).
    """
    return providers_in_order()


def effective_provider() -> str:
    """Which LLM provider is tried first right now ("" = none -> mock)."""
    order = providers_in_order()
    return order[0] if order else ""


def available() -> bool:
    return effective_provider() != ""


def remote_available() -> bool:
    """True iff a remote provider is configured — i.e. a meeting too long for
    the local model still has somewhere to go."""
    return bool(remote_providers())


def local_available() -> bool:
    """True iff a local (Ollama) model is in the provider chain.

    Distinct from available() on purpose: a deployment holding only an API key
    is `available()` but NOT `local_available()`. Short notes route on this
    narrower predicate because they are not worth shipping to a third-party
    API, while meetings route on available() and accept either.
    """
    return "local" in providers_in_order()


def _model_for(tier: str, provider: str) -> str:
    if provider == "cortecs":
        # One model covers both tiers unless a cheap one is set explicitly —
        # Cortecs deployments usually front a single model.
        if tier == "cheap" and settings.cortecs_classify_model:
            return settings.cortecs_classify_model
        return settings.cortecs_model
    if provider == "local":
        return settings.ollama_model
    raise RuntimeError(f"unknown provider {provider!r}")


def complete(system: str, user: str, *, tier: str = "cheap", max_tokens: int = 2000,
             schema: dict | None = None, providers: list[str] | None = None,
             timeout_s: float | None = None) -> str:
    """Return the model's text response. Raises if every candidate provider
    fails (or none is configured) — the caller's own fallback (e.g.
    engines/enrich.py's mock heuristics) takes it from there.

    `providers` restricts which providers this particular call may use, and is
    how the note path guarantees it never leaves the box. Callers passing user
    content MUST pass note_providers() or meeting_providers(); the default
    (every configured provider) exists for internal/diagnostic use only.

    `schema` is a JSON Schema for the expected response object. Ollama enforces
    it with grammar-constrained decoding — the model structurally cannot emit
    invalid JSON or a value outside an `enum`, unlike asking nicely in the
    prompt. Only the local provider honours it today; remote providers ignore
    it and rely on the prompt's own formatting instructions."""
    order = providers_in_order() if providers is None else list(providers)
    if not order:
        raise RuntimeError("no LLM provider configured")
    last_exc: Exception | None = None
    for provider in order:
        try:
            return _dispatch(provider, system, user, tier, max_tokens, schema, timeout_s)
        except Exception as e:
            log.warning("LLM provider %s failed (%s); trying next", provider, e)
            last_exc = e
    assert last_exc is not None
    raise last_exc


def _dispatch(provider: str, system: str, user: str, tier: str, max_tokens: int,
              schema: dict | None, timeout_s: float | None = None) -> str:
    if provider == "local":
        effective_timeout = settings.ollama_timeout_s if timeout_s is None else timeout_s
        return _complete_ollama(system, user, settings.ollama_url, settings.ollama_model,
                                 effective_timeout, max_tokens, schema)
    if provider == "cortecs":
        return _complete_openai_compatible(
            system, user, _model_for(tier, "cortecs"), max_tokens,
            api_key=settings.cortecs_api_key, base_url=settings.cortecs_base_url)
    raise RuntimeError(f"unknown provider {provider!r}")


def _num_ctx_for(prompt_chars: int, max_tokens: int) -> int:
    """Size the context window to the actual prompt instead of relying on
    Ollama's small built-in default (historically 2048-4096 regardless of
    what the model itself supports). ~3 chars/token is a deliberately
    conservative estimate (real text is usually 4+); 512-token buffer for the
    chat template and system prompt. Capped at settings.ollama_num_ctx_max.

    The cap is not the model's limit — gemma4:e4b advertises 128k tokens — it
    is the largest window this stack has been measured at, and the KV cache
    for it is allocated up front on a CPU-only box. See config.py.

    NOT model-aware: a smaller model set via OLLAMA_MODEL (gemma2:2b natively
    supports only 8192) can still be asked for more than it can use. Nothing
    here queries Ollama's /api/show for the configured model's real
    context_length yet.

    Returning the cap when the estimate exceeds it is a *silent* truncation as
    far as the model is concerned, so it gets logged. Callers handling user
    content should not rely on that log: engines/enrich.py keeps a meeting
    below settings.meeting_local_max_chars so this branch is not reached with
    a transcript in the first place."""
    ceiling = settings.ollama_num_ctx_max
    needed = prompt_chars // 3 + max_tokens + 512
    for size in (4096, 8192, 16384, 32768):
        if size > ceiling:
            break
        if needed <= size:
            return size
    if needed > ceiling:
        log.warning(
            "prompt needs ~%d context tokens but num_ctx is capped at %d; the "
            "model will only see the tail of it", needed, ceiling)
    return ceiling


def _complete_ollama(system: str, user: str, url: str, model: str, timeout_s: int,
                      max_tokens: int, schema: dict | None = None) -> str:
    """Native /api/chat, not the OpenAI-compatible /v1 shim: only the native
    endpoint honours `format` (grammar-constrained JSON) and `options.num_ctx`
    the way tested — the OpenAI-compat layer silently drops both, so a
    schema passed through it does nothing."""
    import httpx

    payload: dict = {
        "model": model,
        "messages": [{"role": "system", "content": system}, {"role": "user", "content": user}],
        "stream": False,
        "options": {
            "num_ctx": _num_ctx_for(len(system) + len(user), max_tokens),
            "num_predict": max_tokens,
            "temperature": settings.llm_temperature,
        },
    }
    if schema is not None:
        payload["format"] = schema
    r = httpx.post(f"{url.rstrip('/')}/api/chat", json=payload, timeout=timeout_s)
    r.raise_for_status()
    return (r.json().get("message", {}).get("content") or "").strip()


def _complete_openai_compatible(system: str, user: str, model: str, max_tokens: int,
                                *, api_key: str, base_url: str) -> str:
    """Cortecs's /v1/chat/completions, reached with the stock `openai` client —
    it needs nothing but a different key and base URL, and the SDK already
    sends the key as the Bearer token Cortecs expects. Kept parameterised
    rather than reading settings directly: it keeps this function testable
    without patching global config.

    Chat Completions specifically, not Cortecs's Responses or Anthropic
    Messages endpoints. Cortecs documents Chat Completions as the fallback for
    clients that only speak that format, which is exactly this one — the
    `openai` client is already a dependency for Whisper, so using it here
    costs no new SDK and no request-shape translation.

    Only fields Cortecs documents are sent. "OpenAI-compatible" is not the
    same as "every OpenAI field works", so this deliberately carries no
    provider-specific extras — an earlier version sent OpenRouter's `X-Title`
    attribution header, which meant nothing here once OpenRouter was removed.
    """
    from openai import OpenAI  # lazy import; OpenAI-compatible client

    client = OpenAI(api_key=api_key, base_url=base_url)
    resp = client.chat.completions.create(
        model=model,
        max_tokens=max_tokens,
        messages=[{"role": "system", "content": system},
                  {"role": "user", "content": user}],
    )
    return (resp.choices[0].message.content or "").strip()


def warmup_local() -> None:
    """Best-effort diagnostic, called once at startup (mirrors
    engines/transcribe.py's warmup_local()). If llm_engine=local, checks that
    Ollama is reachable and the configured model has actually been pulled,
    and logs a warning if not — never raises, never blocks startup. The real
    fallback happens per-call in complete(); this just makes a silent
    misconfiguration visible in the logs before the first note needs it."""
    if settings.llm_engine != "local":
        return
    try:
        import httpx

        r = httpx.get(f"{settings.ollama_url.rstrip('/')}/api/tags", timeout=5)
        r.raise_for_status()
        names = {m.get("name") for m in r.json().get("models", [])}
        if settings.ollama_model not in names:
            log.warning(
                "LLM_ENGINE=local but model %r is not pulled on %s (have: %s). "
                "Run `ollama pull %s`, or see docs/LOCAL_LLM.md.",
                settings.ollama_model, settings.ollama_url, sorted(n for n in names if n),
                settings.ollama_model,
            )
        else:
            log.info("local LLM ready: %r on %s", settings.ollama_model, settings.ollama_url)
    except Exception as e:
        log.warning(
            "LLM_ENGINE=local but Ollama is not reachable at %s (%s). "
            "Enrichment will fall back to cloud/mock until it is. See docs/LOCAL_LLM.md.",
            settings.ollama_url, e,
        )


def warmup_remote() -> None:
    """Best-effort diagnostic for the remote provider, called once at startup
    alongside warmup_local(). Never raises, never blocks startup.

    Cortecs requires the *exact* model ID its Models API returns, and a wrong
    one is a particularly bad failure to discover late: the remote is only
    reached for a meeting too long for the local model, so a typo would sit
    unnoticed until the one recording that most needed summarising — a long
    meeting, already minutes into processing — failed. This resolves the ID
    against GET /v1/models at boot instead.

    A configured-but-unreachable provider is only a warning: meetings short
    enough for the local model are unaffected, and the per-call chain in
    complete() still does the real handling.
    """
    if not remote_providers():
        return
    try:
        import httpx

        r = httpx.get(
            f"{settings.cortecs_base_url.rstrip('/')}/models",
            headers={"Authorization": f"Bearer {settings.cortecs_api_key}"},
            timeout=10,
        )
        r.raise_for_status()
        ids = {m.get("id") for m in (r.json().get("data") or [])}
        if settings.cortecs_model in ids:
            log.info("Cortecs ready: %r", settings.cortecs_model)
        elif ids:
            log.warning(
                "CORTECS_MODEL %r is not in Cortecs's model list. Long meetings "
                "will fail to summarise. Use an exact ID from %s/models (have "
                "%d, e.g. %s).",
                settings.cortecs_model, settings.cortecs_base_url.rstrip("/"),
                len(ids), sorted(i for i in ids if i)[:5],
            )
        else:
            # A 200 with no models is not something to guess about.
            log.warning("Cortecs returned no models; cannot verify CORTECS_MODEL %r",
                        settings.cortecs_model)
    except Exception as e:
        log.warning(
            "Cortecs is configured but %s/models could not be reached (%s). "
            "Meetings too long for the local model will not be summarised "
            "until it is.", settings.cortecs_base_url.rstrip("/"), e,
        )
