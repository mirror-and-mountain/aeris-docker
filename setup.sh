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
    ask 'Feature mode (local/hosting)' "$PREVIOUS_MODE"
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

printf '\nReview feature flags. Saved portal settings can override these defaults.\n'
ORG_DEFAULT=false
LOCAL_DEFAULT=true
if [[ "$MODE" == hosting ]]; then
    ORG_DEFAULT=true
    LOCAL_DEFAULT=false
fi
feature_default() {
    if [[ "$MODE" == "$PREVIOUS_MODE" ]]; then
        setting "$1" "$2"
    else
        printf '%s' "$2"
    fi
}
ask_bool 'Organization management' "$(feature_default AERIS_ORGANIZATIONS_ENABLED "$ORG_DEFAULT")"
ORGANIZATIONS=$ANSWER
while true; do
    ask_bool 'Customer-user portal (requires organizations)' "$(feature_default AERIS_USERS_ENABLED false)"
    USERS=$ANSWER
    [[ "$USERS" == false || "$ORGANIZATIONS" == true ]] && break
    printf 'Enable organizations first, or leave customer users disabled.\n'
done
ask_bool 'Site creation outside organizations' "$(feature_default AERIS_LOCAL_SITE_CREATION_ENABLED "$LOCAL_DEFAULT")"
LOCAL_SITES=$ANSWER
ask_bool 'Self-registration and user-created organizations (requires customer users)' "$(feature_default AERIS_USER_ORGANIZATION_CREATION_ENABLED true)"
SELF_SERVICE=$ANSWER
ask_bool 'Customer site provisioning (requires customer users)' "$(feature_default AERIS_USER_SITE_PROVISIONING_ENABLED true)"
PROVISIONING=$ANSWER
ask_bool 'Local-mode onboarding API (requires customer users)' "$(feature_default AERIS_ONBOARDING_API_ENABLED false)"
ONBOARDING=$ANSWER
[[ "$ONBOARDING" == false || "$USERS" == true ]] || fail 'The onboarding API requires customer users. Rerun setup to revise the flags.'
ask_bool 'Social sign-in (requires customer users and provider configuration)' "$(feature_default AERIS_SOCIAL_LOGIN_ENABLED false)"
SOCIAL=$ANSWER
[[ "$SOCIAL" == false || "$USERS" == true ]] || fail 'Social sign-in requires customer users. Rerun setup to revise the flags.'
ask_bool 'Show worker-local site links (only when browsers can reach the worker host)' "$(feature_default AERIS_ALLOW_LOCAL_SITE_LINKS false)"
LOCAL_LINKS=$ANSWER

printf '\nMode: %s\nTitle: %s\nURL: %s\nImage: %s\n' "$MODE" "$TITLE" "$URL" "$IMAGE"
ask_bool 'Save configuration?' true
[[ "$ANSWER" == true ]] || { printf 'Setup cancelled; no configuration changed.\n'; exit 0; }

TEMP_ENV=$(mktemp "$ROOT/.env.setup.XXXXXX")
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
write_setting AERIS_ORGANIZATIONS_ENABLED "$ORGANIZATIONS"
write_setting AERIS_USERS_ENABLED "$USERS"
write_setting AERIS_LOCAL_SITE_CREATION_ENABLED "$LOCAL_SITES"
write_setting AERIS_USER_ORGANIZATION_CREATION_ENABLED "$SELF_SERVICE"
write_setting AERIS_USER_SITE_PROVISIONING_ENABLED "$PROVISIONING"
write_setting AERIS_ONBOARDING_API_ENABLED "$ONBOARDING"
write_setting AERIS_SOCIAL_LOGIN_ENABLED "$SOCIAL"
write_setting AERIS_ALLOW_LOCAL_SITE_LINKS "$LOCAL_LINKS"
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
if [[ "$ONBOARDING" == true && -z "$(setting AERIS_ONBOARDING_API_TOKEN)" ]]; then
    write_setting AERIS_ONBOARDING_API_TOKEN "$(generate_secret password)"
fi
docker compose --project-directory "$ROOT" --env-file "$TEMP_ENV" \
    -f "$ROOT/compose.yaml" -f "$ROOT/compose.$MODE.yaml" config --no-env-resolution --quiet
mv -- "$TEMP_ENV" "$ENV_FILE"
TEMP_ENV=''
chmod 600 "$ENV_FILE"
printf '\nSaved .env with private permissions. Credentials were not printed or rotated.\n'
printf 'Saved branding/feature settings in the portal take precedence over environment defaults.\n'
if [[ "$SOCIAL" == true ]]; then
    printf 'Configure and enable a social provider and its credentials in .env before using social sign-in.\n'
fi
printf 'For a proxy/tunnel, review AERIS_TRUSTED_PROXIES in .env before public access.\n'
ask_bool 'Start now?' true
if [[ "$ANSWER" == true ]]; then
    exec "$ROOT/start.sh"
fi
printf 'Start later with ./start.sh; stop with ./stop.sh.\n'
