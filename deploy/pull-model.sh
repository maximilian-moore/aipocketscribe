#!/usr/bin/env bash
# Pull the recommended local model. Idempotent: Ollama skips layers it
# already has, so re-running this after an interrupted download resumes it.
#
#   ./deploy/pull-model.sh                  # into the compose `ollama` service
#   OLLAMA_HOST=http://host:11434 ./deploy/pull-model.sh   # into a native Ollama
#
# gemma4:e4b is a ~9.6 GB download — set OLLAMA_MODEL to override it, but see
# docs/LOCAL_LLM.md before doing so: it is the only model this project tests
# and recommends.
#
# Model files MUST end up on local disk. With no GPU, Ollama logs "disabling
# mmap for llama-server load by default reason=cpu" and reads the whole model
# into RAM on every cold load. Measured 2026-08-23: from a bind mount to an
# external/Windows drive that load took over 63 MINUTES and then FAILED with
# "timed out waiting for llama-server to start"; from a native Docker volume
# the same load took 12.9 SECONDS. Never point the model store at a network
# share, an external drive, or a bind-mounted host path.
set -euo pipefail

MODEL="${OLLAMA_MODEL:-gemma4:e4b}"

if [ -n "${OLLAMA_HOST:-}" ]; then
  echo "Pulling $MODEL from native Ollama at $OLLAMA_HOST ..."
  ollama pull "$MODEL"
else
  echo "Pulling $MODEL into the compose ollama service ..."
  docker compose --profile ollama up -d ollama
  docker compose exec -T ollama ollama pull "$MODEL"
fi

echo "Done. Set LLM_ENGINE=local and OLLAMA_MODEL=$MODEL in backend/.env"
