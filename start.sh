#!/usr/bin/env bash

set -Eeuo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/scripts/common.sh"

[[ $# -le 1 ]] || fail 'Usage: ./start.sh [local|hosting]'
require_compose
require_settings
select_mode "${1-}"
for key in APP_KEY DB_PASSWORD MARIADB_ROOT_PASSWORD ANALYTICS_DB_PASSWORD ANALYTICS_APP_SECRET AERIS_ANALYTICS_PASSWORD; do
    [[ -n "$(setting "$key")" ]] || fail "$key is missing. Run ./setup.sh first."
done
! analytics_enabled || [[ -n "$(setting AERIS_ANALYTICS_PUBLIC_URL)" ]] \
    || fail 'AERIS_ANALYTICS_PUBLIC_URL is missing. Run ./setup.sh first.'
compose config --quiet
docker info >/dev/null || fail 'Docker is not running or is not accessible.'
trap 'printf "Start failed. No volumes were removed; inspect the Compose logs before retrying.\n" >&2' ERR
printf 'Starting Aeris (%s)...\n' "$MODE"
compose up -d --wait database
compose run --rm portal php artisan migrate --force
compose up -d --wait portal
! analytics_enabled || compose up -d --wait analytics-proxy
compose up -d queue bundle-builder scheduler
for service in queue bundle-builder scheduler; do
    container=$(compose ps --all --quiet "$service")
    [[ -n "$container" ]] || fail "$service container was not created; inspect the Compose logs."
    state=$(docker inspect --format '{{.State.Status}}' "$container")
    [[ "$state" == running ]] || fail "$service is $state; inspect the Compose logs."
done
printf '\nAeris is running at %s/login\n' "$(setting APP_URL https://localhost:8443)"
! analytics_enabled || printf 'Analytics is served on port %s for %s\n' \
    "$(setting AERIS_ANALYTICS_PORT 8090)" "$(setting AERIS_ANALYTICS_PUBLIC_URL)"
printf 'For a new installation, create your management account:\n'
printf '  docker compose --project-directory "%s" --env-file "%s" -f "%s/compose.yaml" -f "%s/compose.%s.yaml" exec portal php artisan aeris:user\n' "$ROOT" "$ENV_FILE" "$ROOT" "$ROOT" "$MODE"
