# Build from the REPO ROOT, not from backend/:
#   docker build -f backend/Dockerfile .
# The image serves the dashboard as well as the API, and the dashboard lives
# outside backend/ — building from backend/ produced an image with a working
# API and no web UI at all.
FROM python:3.12-slim

# Off = a ~200 MB image with cloud/mock transcription.
# On  = adds faster-whisper for TRANSCRIBE_ENGINE=local (see docs/LOCAL_WHISPER.md).
ARG WITH_LOCAL_STT=0

ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PIP_NO_CACHE_DIR=1 \
    DATA_DIR=/data \
    WHISPER_DOWNLOAD_ROOT=/models \
    HF_HOME=/models

WORKDIR /srv

COPY backend/requirements.txt backend/requirements-local.txt ./
RUN pip install --no-cache-dir -r requirements.txt \
 && if [ "$WITH_LOCAL_STT" = "1" ]; then \
        pip install --no-cache-dir -r requirements-local.txt; \
    fi

COPY backend/app ./app
COPY dashboard /dashboard

# Run as a normal user. /data and /models are created here so that Docker
# propagates this ownership when it initialises the named volumes; a *bind*
# mount keeps the host's ownership instead, so chown those to uid 10001 on the
# host first (deploy/install.sh does this for you).
RUN useradd --system --uid 10001 --create-home --home-dir /home/pocketscribe pocketscribe \
 && mkdir -p /data /models \
 && chown -R pocketscribe:pocketscribe /data /models /srv
USER pocketscribe

EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
  CMD python -c "import urllib.request,sys; sys.exit(0 if urllib.request.urlopen('http://127.0.0.1:8080/health', timeout=4).status==200 else 1)"

# Which peers may set X-Forwarded-For. Private ranges only, which covers the
# Docker bridge that Caddy/cloudflared sit on.
#
# NOT "*": port 8080 is published, so with "*" anyone on the internet could
# reach uvicorn directly, invent an X-Forwarded-For, and be seen as a brand new
# client on every request — which hands them an unlimited number of login
# attempts past the rate limiter. A public source address is now untrusted, so
# its header is ignored and its real IP is what gets throttled.
ENV FORWARDED_ALLOW_IPS="127.0.0.1,::1,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16"

# ONE worker, deliberately. The processing queue is in-process (FastAPI
# BackgroundTasks) and the database is SQLite; a second worker would give you a
# second queue that cannot see the first, plus write contention.
# --proxy-headers makes request.client.host the real client rather than the
# reverse proxy, which is what the login rate-limiter throttles on.
CMD ["sh", "-c", "exec uvicorn app.main:app \
     --host 0.0.0.0 --port 8080 --workers 1 \
     --proxy-headers --forwarded-allow-ips \"$FORWARDED_ALLOW_IPS\""]
