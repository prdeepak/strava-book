#!/usr/bin/env bash
# Run a command with every key in web/.env.local exported into the ENVIRONMENT,
# kv:// pointers resolved on the host (nothing written to disk).
# Usage: scripts/with-secrets.sh <cmd> [args...]
#
# Why: docker `env_file:` would pass a kv:// pointer string verbatim, and the
# container cannot reach Azure. docker-compose lists the secret keys under
# `environment:` (host value wins over env_file), so EVERY key must be exported
# here, plaintext included, or compose would pass the listed keys as null.
#
# - Plain values      -> exported as written.
# - kv:// pointers    -> resolved via ~/marvin/scripts/secret-env.py; any failure
#                        exits non-zero and the command never runs.
# - For a compose command, a pointer key the compose file being run does not
#   pass through is refused: the container would get the literal pointer.
# Override with SECRETS_ENV_FILE=<path>, SECRET_ENV_RESOLVER=<path>.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${SECRETS_ENV_FILE:-$ROOT/web/.env.local}"
RESOLVER="${SECRET_ENV_RESOLVER:-$HOME/marvin/scripts/secret-env.py}"

[ "$#" -gt 0 ] || { echo "with-secrets: no command given" >&2; exit 2; }

POINTER_KEYS=""
if [ -f "$ENV_FILE" ]; then
  # Export every KEY=value line as written (the value is never shell-evaluated).
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    line="${line#export }"
    key="${line%%=*}"
    val="${line#*=}"
    [[ "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
    if [ "${#val}" -ge 2 ]; then
      first="${val:0:1}"; last="${val: -1}"
      if [ "$first" = "$last" ] && { [ "$first" = '"' ] || [ "$first" = "'" ]; }; then
        val="${val:1:${#val}-2}"
      fi
    fi
    case "$val" in
      kv://*|keychain://*) POINTER_KEYS="$POINTER_KEYS $key" ;;
      *) export "$key=$val" ;;
    esac
  done < "$ENV_FILE"
fi

if [ -n "$POINTER_KEYS" ]; then
  # For a compose command, check the compose file ACTUALLY being run passes each
  # pointer key through (`- KEY` under environment:); otherwise the container
  # would get the literal pointer string from env_file.
  case " $* " in
    *" docker-compose "*|*" docker compose "*|"docker-compose "*|"docker compose "*)
      COMPOSE_FILE_USED="$PWD/docker-compose.yml"
      prev=""
      for a in "$@"; do
        if [ "$prev" = "-f" ] || [ "$prev" = "--file" ]; then COMPOSE_FILE_USED="$a"; fi
        prev="$a"
      done
      case "$COMPOSE_FILE_USED" in /*) ;; *) COMPOSE_FILE_USED="$PWD/$COMPOSE_FILE_USED" ;; esac
      [ -f "$COMPOSE_FILE_USED" ] || {
        echo "with-secrets: compose file not found to check pass-through: $COMPOSE_FILE_USED" >&2; exit 1; }
      for k in $POINTER_KEYS; do
        grep -qE "^[[:space:]]*-[[:space:]]*${k}[[:space:]]*\$" "$COMPOSE_FILE_USED" || {
          echo "with-secrets: $k is a pointer but $COMPOSE_FILE_USED does not pass it through under environment:; refusing to start" >&2
          exit 1; }
      done
      ;;
  esac
  if [ ! -x "$RESOLVER" ]; then
    echo "with-secrets: $ENV_FILE has pointers but resolver not found/executable: $RESOLVER" >&2
    exit 1
  fi
  OUT="$(MARVIN_SECRET_OK=1 "$RESOLVER" --env-file "$ENV_FILE" --export-shell)" || {
    echo "with-secrets: resolver failed (non-zero); refusing to start" >&2
    exit 1
  }
  [ -n "$OUT" ] || { echo "with-secrets: resolver returned nothing; refusing to start" >&2; exit 1; }
  eval "$OUT"
  unset OUT
  for k in $POINTER_KEYS; do
    v="${!k-}"
    case "$v" in
      ''|kv://*|keychain://*)
        echo "with-secrets: $k is empty or still a pointer after resolve; refusing to start" >&2
        exit 1 ;;
    esac
  done
fi

exec "$@"
