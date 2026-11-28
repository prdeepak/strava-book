#!/usr/bin/env bash
# Run a command with kv:// pointers from web/.env.local resolved into the
# ENVIRONMENT (never written to disk). Usage: scripts/with-secrets.sh <cmd> [args...]
#
# Why: web/.env.local may hold `KEY=kv://vault/NAME` pointers instead of secrets.
# docker `env_file:` and `grep ... .env.local` would pass the pointer string
# verbatim, and the container cannot reach Azure. So resolve on the HOST, export,
# and let docker-compose pass the host vars through (environment: beats env_file).
#
# - No pointers in the file          -> exec the command unchanged (plain .env.local works).
# - Pointers but no resolver / error -> FAIL LOUDLY (non-zero), command never runs.
# - Override with SECRETS_ENV_FILE=<path>, SECRET_ENV_RESOLVER=<path>.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${SECRETS_ENV_FILE:-$ROOT/web/.env.local}"
RESOLVER="${SECRET_ENV_RESOLVER:-$HOME/marvin/scripts/secret-env.py}"

[ "$#" -gt 0 ] || { echo "with-secrets: no command given" >&2; exit 2; }

# Keys whose value is a kv:// pointer (names only; values never echoed).
POINTER_KEYS=""
if [ -f "$ENV_FILE" ]; then
  POINTER_KEYS="$(sed -nE 's/^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)=["'\'']?kv:\/\/.*/\2/p' "$ENV_FILE")"
fi

if [ -n "$POINTER_KEYS" ]; then
  if [ ! -x "$RESOLVER" ]; then
    echo "with-secrets: $ENV_FILE has kv:// pointers but resolver not found/executable: $RESOLVER" >&2
    exit 1
  fi
  OUT="$(MARVIN_SECRET_OK=1 "$RESOLVER" --env-file "$ENV_FILE" --export-shell)" || {
    echo "with-secrets: resolver failed (non-zero); refusing to start" >&2
    exit 1
  }
  [ -n "$OUT" ] || { echo "with-secrets: resolver returned nothing for pointer keys; refusing to start" >&2; exit 1; }
  eval "$OUT"
  unset OUT
  for k in $POINTER_KEYS; do
    v="${!k-}"
    if [ -z "$v" ] || [ "${v#kv://}" != "$v" ]; then
      echo "with-secrets: $k is empty or still a kv:// pointer after resolve; refusing to start" >&2
      exit 1
    fi
  done
fi

exec "$@"
