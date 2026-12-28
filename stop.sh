#!/usr/bin/env bash

set -euo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/scripts/common.sh"

[[ $# -le 1 ]] || fail 'Usage: ./stop.sh [local|hosting]'
require_compose
require_settings
select_mode "${1-}"
printf 'Stopping Aeris (%s), keeping containers and data...\n' "$MODE"
# Include analytics so disabling it later still stops containers started earlier.
compose --profile analytics stop
printf 'Aeris stopped. Start again with ./start.sh.\n'
