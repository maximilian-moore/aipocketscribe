"""Local LLM (Ollama) provider test, without a real Ollama server.

Run: python test_llm_local.py

openai/httpx are real dependencies (see requirements.txt) but neither is
installed in every dev environment and neither should need a live server to
exercise the code that's ours to get wrong:

  * providers_in_order() puts "local" first and falls through to whatever
    cloud key is configured, but only when LLM_ENGINE=local — an explicit
    cloud choice never gets a silent local attempt in front of it;
  * complete() actually tries the next provider on failure, and only raises
    once every candidate has failed;
  * _complete_ollama() builds the request (base_url, model, timeout) from
    settings, not hardcoded;
  * a total failure still lets enrich.enrich() fall back to the mock path;
  * warmup_local() never raises, regardless of what it finds.
"""
import logging
import os
import sys
import tempfile
import types

os.environ["DATA_DIR"] = tempfile.mkdtemp(prefix="ps-llm-local-")
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))


def check(cond, msg):
    print(("PASS" if cond else "FAIL"), "-", msg)
    assert cond, msg


# --- a stand-in for openai.OpenAI --------------------------------------------
class FakeResponse:
    def __init__(self, text):
        self.choices = [types.SimpleNamespace(message=types.SimpleNamespace(content=text))]


class FakeCompletions:
    def __init__(self, client):
        self.client = client

    def create(self, **kwargs):
        self.client.calls.append(kwargs)
        for marker in FakeOpenAI.fail_markers:
            if marker in self.client.base_url:
                raise RuntimeError(f"boom: {self.client.base_url}")
        return FakeResponse(FakeOpenAI.responses.get(self.client.base_url, FakeOpenAI.default_text))


class FakeChat:
    def __init__(self, client):
        self.completions = FakeCompletions(client)


class FakeOpenAI:
    instances: list = []
    fail_markers: set = set()          # base_url substrings that should raise
    responses: dict = {}                # base_url -> canned text
    default_text = '{"title":"t"}'

    def __init__(self, api_key=None, base_url=None, timeout=None, **kw):
        self.api_key = api_key
        self.base_url = base_url
        self.timeout = timeout
        self.calls: list = []
        self.chat = FakeChat(self)
        FakeOpenAI.instances.append(self)


fake_openai = types.ModuleType("openai")
fake_openai.OpenAI = FakeOpenAI
sys.modules["openai"] = fake_openai


# --- a stand-in for httpx (warmup_local's /api/tags check, and
# _complete_ollama's /api/chat call — native httpx, not the openai client,
# because only the native endpoint honours `format`/`options.num_ctx`) -------
class FakeHttpxResponse:
    def __init__(self, json_data):
        self._json = json_data

    def raise_for_status(self):
        pass

    def json(self):
        return self._json


class FakeHttpx:
    next_response = None    # FakeHttpxResponse | None
    raise_error: str | None = None
    calls: list = []
    get_calls: list = []
    post_fail_markers: set = set()   # url substrings that should raise
    post_responses: dict = {}        # url -> canned text
    post_calls: list = []
    post_default_text = '{"title":"t"}'

    @staticmethod
    def get(url, timeout=None, headers=None):
        FakeHttpx.calls.append((url, timeout))
        FakeHttpx.get_calls.append({"url": url, "timeout": timeout, "headers": headers or {}})
        if FakeHttpx.raise_error:
            raise RuntimeError(FakeHttpx.raise_error)
        return FakeHttpx.next_response

    @staticmethod
    def post(url, json=None, timeout=None):
        FakeHttpx.post_calls.append({"url": url, "json": json, "timeout": timeout})
        for marker in FakeHttpx.post_fail_markers:
            if marker in url:
                raise RuntimeError(f"boom: {url}")
        text = FakeHttpx.post_responses.get(url, FakeHttpx.post_default_text)
        return FakeHttpxResponse({"message": {"content": text}})


fake_httpx = types.ModuleType("httpx")
fake_httpx.get = FakeHttpx.get
fake_httpx.post = FakeHttpx.post
sys.modules["httpx"] = fake_httpx


from app.config import settings          # noqa: E402
from app.engines import llm, enrich      # noqa: E402


def reset_settings():
    settings.llm_engine = "mock"
    settings.cortecs_api_key = ""
    settings.cortecs_model = "deepseek-v4-flash:latest"
    settings.ollama_url = "http://fake-ollama:11434"
    settings.ollama_model = "qwen2.5:1.5b"
    settings.ollama_timeout_s = 30
    FakeHttpx.post_fail_markers = set()
    FakeHttpx.post_responses = {}
    FakeHttpx.post_calls = []
    FakeHttpx.get_calls = []
    FakeHttpx.raise_error = None
    FakeOpenAI.instances = []


def test_providers_in_order():
    reset_settings()
    settings.llm_engine = "local"
    check(llm.providers_in_order() == ["local"], "local alone when no cloud key is set")

    settings.cortecs_api_key = "ck-test"
    check(llm.providers_in_order() == ["local", "cortecs"],
          "local falls through to cortecs when both are configured")

    # An explicit cloud choice does NOT get a silent local attempt in front.
    settings.llm_engine = "cortecs"
    check(llm.providers_in_order() == ["cortecs"],
          "engine=cortecs never tries local first")

    # Cortecs is the only remote there is: no second key can widen the chain.
    settings.llm_engine = "local"
    check(llm.providers_in_order() == ["local", "cortecs"],
          "the chain never grows past local + cortecs")
    reset_settings()


def test_complete_ollama_request_shape():
    reset_settings()
    settings.llm_engine = "local"
    FakeHttpx.post_responses = {"http://fake-ollama:11434/api/chat": '{"title":"hello from local"}'}

    out = llm.complete("system prompt", "user prompt", tier="cheap", max_tokens=500,
                        schema={"type": "object"})
    check(out == '{"title":"hello from local"}', "complete() returns the local model's text")

    built = FakeHttpx.post_calls[-1]
    check(built["url"] == "http://fake-ollama:11434/api/chat",
          "OLLAMA_URL reaches the native /api/chat endpoint")
    check(built["timeout"] == 30, "OLLAMA_TIMEOUT_S reaches the request")
    payload = built["json"]
    check(payload["model"] == "qwen2.5:1.5b", "OLLAMA_MODEL reaches the request")
    check(payload["options"]["num_predict"] == 500, "max_tokens is passed through as num_predict")
    check(payload["format"] == {"type": "object"}, "the schema is passed through as format")
    check(payload["messages"][0] == {"role": "system", "content": "system prompt"},
          "the system prompt is sent as the system message")
    reset_settings()


def test_complete_falls_through_local_to_cloud():
    reset_settings()
    settings.llm_engine = "local"
    settings.cortecs_api_key = "ck-test"
    FakeHttpx.post_fail_markers = {"fake-ollama"}   # local always fails
    FakeOpenAI.fail_markers = set()
    FakeOpenAI.responses = {settings.cortecs_base_url: "hello from cortecs"}

    out = llm.complete("sys", "usr")
    check(out == "hello from cortecs",
          "an unreachable local model falls through to the configured cloud key")

    # ...but only when the caller allows a remote at all. A note does not:
    # note_providers() has nothing behind local, so this must raise and let
    # the caller's heuristic take over instead of reaching Cortecs.
    raised = False
    try:
        llm.complete("sys", "usr", providers=llm.note_providers())
    except Exception:
        raised = True
    check(raised, "a note-scoped call never falls through to cortecs")
    reset_settings()


def test_complete_raises_when_everything_fails_and_enrich_falls_back_to_mock():
    reset_settings()
    settings.llm_engine = "local"
    FakeHttpx.post_fail_markers = {"fake-ollama"}

    try:
        llm.complete("sys", "usr")
        check(False, "complete() raises once every candidate provider has failed")
    except RuntimeError:
        check(True, "complete() raises once every candidate provider has failed")

    out = enrich.enrich("Um, I need to buy milk.", "quicknote", "en")
    check(any("buy milk" in t["text"] for t in out["todos"]),
          "enrich() falls all the way back to the mock heuristic when the local model is down")
    reset_settings()


def test_warmup_local_never_raises():
    reset_settings()

    # engine != local -> no-op, no network call at all.
    FakeHttpx.calls = []
    llm.warmup_local()
    check(FakeHttpx.calls == [], "warmup_local is a no-op unless LLM_ENGINE=local")

    settings.llm_engine = "local"

    # Unreachable host: must log, not raise.
    FakeHttpx.raise_error = "connection refused"
    logged = []
    handler = logging.Handler()
    handler.emit = lambda record: logged.append(record.getMessage())
    llm.log.addHandler(handler)
    try:
        llm.warmup_local()
    except Exception as e:
        check(False, f"warmup_local must never raise (raised {e!r})")
    finally:
        llm.log.removeHandler(handler)
    check(any("not reachable" in m for m in logged), "an unreachable Ollama logs a warning")

    # Reachable, but the configured model isn't pulled.
    FakeHttpx.raise_error = None
    FakeHttpx.next_response = FakeHttpxResponse({"models": [{"name": "llama3.1:8b"}]})
    logged.clear()
    llm.log.addHandler(handler)
    try:
        llm.warmup_local()
    finally:
        llm.log.removeHandler(handler)
    check(any("is not pulled" in m for m in logged), "a missing model logs a warning, not a crash")

    # Reachable and pulled: no warning.
    FakeHttpx.next_response = FakeHttpxResponse({"models": [{"name": "qwen2.5:1.5b"}]})
    logged.clear()
    llm.log.addHandler(handler)
    llm.warmup_local()
    llm.log.removeHandler(handler)
    check(not any("WARNING" in m or "not" in m for m in logged), "a pulled model logs no warning")
    reset_settings()


def test_remote_call_carries_no_provider_specific_extras():
    """Cortecs documents that OpenAI-compatible does not mean every OpenAI or
    third-party field works, and says to drop undocumented ones. This used to
    send OpenRouter's X-Title attribution header, which meant nothing to
    Cortecs once OpenRouter was removed."""
    reset_settings()
    settings.llm_engine = "cortecs"
    settings.cortecs_api_key = "ck-test"
    FakeOpenAI.fail_markers = set()
    FakeOpenAI.responses = {settings.cortecs_base_url: "hi"}

    llm.complete("sys", "usr")
    call = FakeOpenAI.instances[-1].calls[-1]
    check("extra_headers" not in call, "no provider-specific headers are sent")
    check(set(call) == {"model", "messages", "max_tokens"},
          f"only documented chat-completions fields are sent (got {sorted(call)})")
    check(FakeOpenAI.instances[-1].api_key == "ck-test",
          "the Cortecs key is handed to the client as its bearer token")
    reset_settings()


def test_warmup_remote_checks_the_model_id_against_the_models_api():
    """Cortecs requires the exact ID its Models API returns. A typo would
    otherwise stay hidden until the first meeting too long for the local
    model — the worst possible moment to discover it."""
    reset_settings()
    settings.cortecs_api_key = "ck-test"
    settings.cortecs_model = "deepseek-v4-flash:latest"
    FakeHttpx.next_response = FakeHttpxResponse(
        {"data": [{"id": "deepseek-v4-flash:latest"}, {"id": "other-model"}]})

    llm.warmup_remote()
    got = FakeHttpx.get_calls[-1]
    check(got["url"] == "https://api.cortecs.ai/v1/models",
          f"the Models API is queried at /v1/models (got {got['url']})")
    check(got["headers"].get("Authorization") == "Bearer ck-test",
          "the key is sent as a Bearer token")

    # A model ID that isn't in the list must warn, not pass silently.
    settings.cortecs_model = "typo-model"
    FakeHttpx.get_calls = []
    logs = []
    handler = logging.Handler()
    handler.emit = lambda r: logs.append(r.getMessage())
    llm.log.addHandler(handler)
    try:
        llm.warmup_remote()
    finally:
        llm.log.removeHandler(handler)
    check(any("typo-model" in m and "not in Cortecs" in m for m in logs),
          f"an unknown model ID is warned about (logs: {logs})")
    reset_settings()


def test_warmup_remote_never_raises():
    reset_settings()
    settings.cortecs_api_key = "ck-test"
    FakeHttpx.raise_error = "connection refused"
    llm.warmup_remote()          # must not raise
    check(True, "warmup_remote survives an unreachable provider")

    # Not configured at all -> no request is even attempted.
    reset_settings()
    FakeHttpx.get_calls = []
    llm.warmup_remote()
    check(FakeHttpx.get_calls == [], "warmup_remote is a no-op with no remote configured")
    reset_settings()


if __name__ == "__main__":
    test_providers_in_order()
    test_complete_ollama_request_shape()
    test_complete_falls_through_local_to_cloud()
    test_complete_raises_when_everything_fails_and_enrich_falls_back_to_mock()
    test_warmup_local_never_raises()
    test_remote_call_carries_no_provider_specific_extras()
    test_warmup_remote_checks_the_model_id_against_the_models_api()
    test_warmup_remote_never_raises()
    print("\nALL LOCAL LLM CHECKS PASSED")
