#!/usr/bin/env bash

set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
ENV_FILE="$ROOT/.env"

fail() {
    printf 'Error: %s\n' "$*" >&2
    exit 1
}

require_compose() {
    command -v docker >/dev/null 2>&1 || fail 'Install Docker with the Compose plugin first.'
    docker compose version >/dev/null || fail 'The Docker Compose plugin is required.'
}

load_settings() {
    SETTINGS=''
    if [[ -f "$ENV_FILE" ]]; then
        # Let Compose parse dotenv quoting and interpolation; never execute .env.
        SETTINGS=$(docker compose --project-directory "$ROOT" --env-file "$ENV_FILE" -f - config --environment <<'YAML'
services:
  settings:
    image: scratch
YAML
        ) || fail 'Could not read the environment file.'
    fi
}

setting() {
    local key=$1 fallback=${2-} line
    while IFS= read -r line; do
        if [[ "$line" == "$key="* ]]; then
            printf '%s' "${line#*=}"
            return
        fi
    done <<< "$SETTINGS"
    printf '%s' "$fallback"
}

select_mode() {
    MODE=${1:-$(setting AERIS_COMPOSE_MODE hosting)}
    case "$MODE" in
        local|hosting) ;;
        *) fail 'Mode must be local or hosting.' ;;
    esac
}

compose() {
    local profiles=()
    ! analytics_enabled || profiles=(--profile analytics)
    docker compose --project-directory "$ROOT" --env-file "$ENV_FILE" \
        -f "$ROOT/compose.yaml" -f "$ROOT/compose.$MODE.yaml" ${profiles[@]+"${profiles[@]}"} "$@"
}

analytics_enabled() {
    [[ "$(setting AERIS_ANALYTICS_ENABLED false)" == true ]]
}

require_settings() {
    [[ -f "$ENV_FILE" ]] || fail 'No .env file found. Run ./setup.sh first.'
    load_settings
}
