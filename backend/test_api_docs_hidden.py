"""The public server must not publish interactive API docs or its schema."""
import os
import tempfile

os.environ["DATA_DIR"] = tempfile.mkdtemp(prefix="ps-docs-")
os.environ["ADMIN_EMAIL"] = "owner@example.test"
os.environ["ADMIN_PASSWORD"] = "test-pass-1234"
os.environ["TRANSCRIBE_ENGINE"] = "mock"
os.environ["LLM_ENGINE"] = "mock"

from fastapi.testclient import TestClient  # noqa: E402
from app.main import app  # noqa: E402


def main():
    client = TestClient(app)
    for path in ("/docs", "/redoc", "/openapi.json", "/docs/oauth2-redirect"):
        r = client.get(path)
        assert r.status_code == 404, (path, r.status_code)
        assert "swagger" not in r.text.lower() and '"openapi"' not in r.text, path
    assert client.get("/health").status_code == 200
    assert client.get("/").status_code == 200
    print("PASS - API docs and OpenAPI schema are not served")


if __name__ == "__main__":
    main()
