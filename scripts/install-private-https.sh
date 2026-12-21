#!/usr/bin/env bash

source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"

mode=${1-}
hostname=${2-}
address=${3-}
subnet=${4-}
email=${5-}
port=${6-8080}

case "$mode" in
    proxy) [[ $# == 5 || $# == 6 ]] && [[ -n "$subnet" && -n "$email" ]] || fail 'Usage: install-private-https.sh proxy HOST PRIVATE_IP WORKER_CIDR ACME_EMAIL [HTTP_PORT]' ;;
    dns) [[ $# == 3 ]] || fail 'Usage: install-private-https.sh dns HOST PRIVATE_IP' ;;
    *) fail 'Choose proxy on the Aeris host or dns on the worker DNS gateway.' ;;
esac

python3 - "$hostname" "$address" "$subnet" "$port" <<'PY'
import ipaddress
import re
import sys

hostname, address, subnet, port = sys.argv[1:]
label = r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?"
if len(hostname) > 253 or not re.fullmatch(rf"(?:{label}\.)+{label}", hostname):
    sys.exit("Error: use a lowercase DNS hostname without a scheme, port or path.")
private = [ipaddress.IPv4Network(cidr) for cidr in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")]
try:
    listener = ipaddress.IPv4Address(address)
    if not any(listener in network for network in private):
        raise ValueError("the Aeris listener must be on a private IPv4 address.")
    if subnet:
        if not re.fullmatch(r"[0-9.]+/(?:[0-9]|[12][0-9]|3[0-2])", subnet):
            raise ValueError("specify the worker subnet in CIDR notation.")
        workers = ipaddress.IPv4Network(subnet)
        if not any(workers.subnet_of(network) for network in private):
            raise ValueError("the worker subnet must be a private IPv4 CIDR.")
    if not re.fullmatch(r"[0-9]{1,5}", port) or not 1 <= int(port) <= 65535:
        raise ValueError("the loopback HTTP port must be between 1 and 65535.")
except ValueError as error:
    sys.exit(f"Error: {error}")
PY

[[ $EUID == 0 ]] || fail 'Run this installer as root on the target Ubuntu host.'

if [[ "$mode" == dns ]]; then
    config=/etc/dnsmasq.d/aeris-private-https.conf
    command -v dnsmasq >/dev/null || fail 'Install the worker DNS resolver before adding the Aeris override.'
    systemctl is-active --quiet dnsmasq || fail 'Start dnsmasq before adding the Aeris override.'

    temp=$(mktemp)
    trap 'rm -f -- "$temp"' EXIT
    printf 'local=/%s/\nhost-record=%s,%s\n' "$hostname" "$hostname" "$address" > "$temp"
    dnsmasq --test --conf-file="$temp"
    if [[ -e "$config" ]]; then
        cmp -s "$temp" "$config" || fail "Review the existing override in $config before replacing it."
        dnsmasq --test
        systemctl restart dnsmasq
    else
        install -m 0644 "$temp" "$config"
        if ! dnsmasq --test || ! systemctl restart dnsmasq; then
            rm -- "$config"
            systemctl restart dnsmasq || fail 'The DNS override was removed but dnsmasq could not be restarted.'
            fail 'The DNS override could not be activated and was removed.'
        fi
    fi
    printf 'Worker DNS now resolves %s to %s.\n' "$hostname" "$address"
    exit 0
fi

require_compose
command -v certbot >/dev/null || fail 'Install certbot and python3-certbot-dns-cloudflare first.'
[[ -n $(ip -o -4 address show to "$address/32") ]] || fail "$address is not assigned to this host."

credentials=/root/.secrets/certbot/cloudflare.ini
[[ -f "$credentials" && $(stat -Lc '%u:%a' "$credentials") =~ ^0:(400|600)$ ]] \
    || fail "Create $credentials owned by root with mode 0600 before requesting a certificate."
certbot certonly --non-interactive --agree-tos --email "$email" --keep-until-expiring \
    --dns-cloudflare --dns-cloudflare-credentials "$credentials" \
    --cert-name aeris-private-https -d "$hostname"

config=/etc/aeris-private-https
install -d -m 0755 "$config"
install -m 0644 "$ROOT/private-https/compose.yaml" "$ROOT/private-https/private-https.conf.template" "$config/"
printf '%s\n' "AERIS_PRIVATE_HTTPS_HOST=$hostname" "AERIS_PRIVATE_HTTPS_ADDRESS=$address" \
    "AERIS_PRIVATE_HTTPS_SUBNET=$subnet" "AERIS_PRIVATE_HTTPS_UPSTREAM_PORT=$port" > "$config/.env"
(
    cd -- "$config"
    docker compose -p aeris-private-https up -d --force-recreate --wait --wait-timeout 60
)

install -D -m 0755 "$ROOT/private-https/reload-certificate" /etc/letsencrypt/renewal-hooks/deploy/aeris-private-https
systemctl enable --now certbot.timer
printf 'Private HTTPS is listening on %s:443 for %s. Verify it from a worker before changing DNS.\n' "$address" "$hostname"
