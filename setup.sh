#!/usr/bin/env bash

set -euo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/scripts/common.sh"

[[ $# -eq 0 ]] || fail 'Usage: ./setup.sh'
require_compose
load_settings
umask 077
TEMP_ENV=''
trap 'if [[ -n "$TEMP_ENV" ]]; then rm -f -- "$TEMP_ENV" "$TEMP_ENV.next"; fi' EXIT

ask() {
    local label=$1 default=$2
    printf '%s [%s]: ' "$label" "$default" >&2
    IFS= read -r ANSWER || fail 'Input ended; setup cancelled without saving.'
    ANSWER=${ANSWER:-$default}
    [[ "$ANSWER" != *$'\r'* ]] || fail 'Values cannot contain carriage returns.'
}

ask_bool() {
    local label=$1 default=$2
    while true; do
        ask "$label (true/false)" "$default"
        case "$ANSWER" in
            true|yes|y|Y) ANSWER=true; return ;;
            false|no|n|N) ANSWER=false; return ;;
            *) printf 'Enter true or false.\n' >&2 ;;
        esac
    done
}

ask_port() {
    local label=$1 default=$2
    while true; do
        ask "$label" "$default"
        if [[ "$ANSWER" =~ ^[0-9]{1,5}$ ]] && (( 10#$ANSWER >= 1 && 10#$ANSWER <= 65535 )); then
            return
        fi
        printf 'Enter a port between 1 and 65535.\n' >&2
    done
}

write_setting() {
    local key=$1 value=$2
    value=${value//\\/\\\\}
    value=${value//\"/\\\"}
    value=${value//\$/\$\$}
    AERIS_WRITE_KEY="$key" AERIS_WRITE_VALUE="\"$value\"" awk '
        BEGIN { key = ENVIRON["AERIS_WRITE_KEY"]; value = ENVIRON["AERIS_WRITE_VALUE"]; found = 0 }
        index($0, key "=") == 1 {
            if (!found) print key "=" value
            found = 1
            next
        }
        { print }
        END { if (!found) print key "=" value }
    ' "$TEMP_ENV" > "$TEMP_ENV.next"
    mv -- "$TEMP_ENV.next" "$TEMP_ENV"
}

generate_secret() {
    command -v openssl >/dev/null 2>&1 || fail 'OpenSSL is required to generate missing credentials. Install it and rerun setup.'
    case "$1" in
        key) printf 'base64:'; openssl rand -base64 32 ;;
        password) openssl rand -hex 32 ;;
    esac
}

printf 'Aeris guided setup\nExisting credentials and unrelated settings will be preserved.\n\n'
PREVIOUS_MODE=$(setting AERIS_COMPOSE_MODE hosting)
while true; do
    ask 'Compose mode (local/hosting)' "$PREVIOUS_MODE"
    case "$ANSWER" in
        local|hosting) MODE=$ANSWER; break ;;
        *) printf 'Choose local or hosting. Both use HTTPS and management authentication.\n' ;;
    esac
done

ask 'Site title' "$(setting AERIS_NAME "$(setting APP_NAME Aeris)")"
TITLE=$ANSWER
while true; do
    ask 'Canonical HTTPS URL (no path)' "$(setting APP_URL https://localhost:8443)"
    if [[ "$ANSWER" =~ ^https://(\[[0-9a-fA-F:]+\]|[a-zA-Z0-9.-]+)(:[0-9]{1,5})?/?$ ]]; then
        URL=${ANSWER%/}
        break
    fi
    printf 'Enter an HTTPS origin, for example https://portal.example.com.\n'
done
ask 'Published, pinned Aeris image' "$(setting AERIS_IMAGE ghcr.io/mirror-and-mountain/aeris:1.0.0)"
IMAGE=$ANSWER
printf '\nPorts bind to this host only by default. Hosted access needs a TLS proxy/tunnel.\n'
ask 'Port bind address' "$(setting AERIS_BIND_ADDRESS 127.0.0.1)"
BIND=$ANSWER
ask_port 'HTTP port' "$(setting AERIS_HTTP_PORT 8080)"
HTTP_PORT=$ANSWER
while true; do
    ask_port 'HTTPS port' "$(setting AERIS_HTTPS_PORT 8443)"
    HTTPS_PORT=$ANSWER
    [[ $((10#$HTTP_PORT)) -ne $((10#$HTTPS_PORT)) ]] && break
    printf 'HTTP and HTTPS ports must be different.\n'
done

printf '\nSite analytics runs Umami behind its own public HTTPS hostname, for example\n'
printf 'https://analytics.example.com routed by the same tunnel/proxy to the analytics port.\n'
ask_bool 'Enable site analytics?' "$(setting AERIS_ANALYTICS_ENABLED false)"
ANALYTICS=$ANSWER
ANALYTICS_URL=$(setting AERIS_ANALYTICS_PUBLIC_URL)
ANALYTICS_PORT=$(setting AERIS_ANALYTICS_PORT 8090)
if [[ "$ANALYTICS" == true ]]; then
    while true; do
        ask 'Public analytics HTTPS URL (hostname only)' "$ANALYTICS_URL"
        ANSWER=${ANSWER%/}
        if [[ "$ANSWER" =~ ^https://[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?(\.[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?)+$ ]] \
            && [[ ! "$ANSWER" =~ ^https://[0-9.]+$ ]] \
            && [[ "$(printf '%s' "$ANSWER" | tr '[:upper:]' '[:lower:]')" != "$(printf '%s' "$URL" | tr '[:upper:]' '[:lower:]')" ]]; then
            ANALYTICS_URL=$ANSWER
            break
        fi
        printf 'Enter an HTTPS hostname without a port or path, different from the portal URL.\n'
    done
    while true; do
        ask_port 'Analytics port' "$ANALYTICS_PORT"
        ANALYTICS_PORT=$ANSWER
        [[ $((10#$ANALYTICS_PORT)) -ne $((10#$HTTP_PORT)) && $((10#$ANALYTICS_PORT)) -ne $((10#$HTTPS_PORT)) ]] && break
        printf 'The analytics port must differ from the HTTP and HTTPS ports.\n'
    done
fi

printf '\nMode: %s\nTitle: %s\nURL: %s\nImage: %s\n' "$MODE" "$TITLE" "$URL" "$IMAGE"
[[ "$ANALYTICS" != true ]] || printf 'Analytics: %s (port %s)\n' "$ANALYTICS_URL" "$ANALYTICS_PORT"
ask_bool 'Save configuration?' true
[[ "$ANSWER" == true ]] || { printf 'Setup cancelled; no configuration changed.\n'; exit 0; }

while :; do
    TEMP_ENV="$ROOT/.env.setup.$$.${RANDOM}${RANDOM}"
    (set -o noclobber; : > "$TEMP_ENV") 2>/dev/null && break
done
if [[ -f "$ENV_FILE" ]]; then
    cat "$ENV_FILE" > "$TEMP_ENV"
else
    cat "$ROOT/.env.example" > "$TEMP_ENV"
fi
write_setting AERIS_COMPOSE_MODE "$MODE"
write_setting APP_NAME "$TITLE"
write_setting AERIS_NAME "$TITLE"
write_setting APP_URL "$URL"
write_setting AERIS_IMAGE "$IMAGE"
write_setting AERIS_BIND_ADDRESS "$BIND"
write_setting AERIS_HTTP_PORT "$HTTP_PORT"
write_setting AERIS_HTTPS_PORT "$HTTPS_PORT"
KEY=$(setting APP_KEY)
DB_PASSWORD=$(setting DB_PASSWORD)
ROOT_PASSWORD=$(setting MARIADB_ROOT_PASSWORD)
[[ -n "$KEY" ]] || KEY=$(generate_secret key)
[[ -n "$DB_PASSWORD" ]] || DB_PASSWORD=$(generate_secret password)
[[ -n "$ROOT_PASSWORD" ]] || ROOT_PASSWORD=$(generate_secret password)
[[ "$DB_PASSWORD" != "$ROOT_PASSWORD" ]] || fail 'The existing database and root passwords must be different. Review .env; no changes were saved.'
write_setting APP_KEY "$KEY"
write_setting DB_PASSWORD "$DB_PASSWORD"
write_setting MARIADB_ROOT_PASSWORD "$ROOT_PASSWORD"
write_setting AERIS_ANALYTICS_ENABLED "$ANALYTICS"
write_setting AERIS_ANALYTICS_PUBLIC_URL "$ANALYTICS_URL"
write_setting AERIS_ANALYTICS_PORT "$ANALYTICS_PORT"
if [[ "$ANALYTICS" == true ]]; then
    write_setting AERIS_ANALYTICS_URL http://analytics:3000
else
    write_setting AERIS_ANALYTICS_URL ''
fi
# Analytics secrets are always present so Compose can interpolate the optional services.
for key in ANALYTICS_DB_PASSWORD ANALYTICS_APP_SECRET AERIS_ANALYTICS_PASSWORD; do
    value=$(setting "$key")
    [[ -n "$value" ]] || value=$(generate_secret password)
    write_setting "$key" "$value"
done
AERIS_COMPOSE_ENV_FILE="$TEMP_ENV" docker compose --project-directory "$ROOT" --env-file "$TEMP_ENV" \
    -f "$ROOT/compose.yaml" -f "$ROOT/compose.$MODE.yaml" --profile analytics config --no-env-resolution --quiet
mv -- "$TEMP_ENV" "$ENV_FILE"
TEMP_ENV=''
chmod 600 "$ENV_FILE"
printf '\nSaved .env with private permissions. Credentials were not printed or rotated.\n'
printf 'Saved branding/feature settings in the portal take precedence over environment defaults.\n'
printf 'For a proxy/tunnel, review AERIS_TRUSTED_PROXIES in .env before public access.\n'
ask_bool 'Start now?' true
if [[ "$ANSWER" == true ]]; then
    exec "$ROOT/start.sh"
fi
printf 'Start later with ./start.sh; stop with ./stop.sh.\n'
