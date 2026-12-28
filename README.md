# Aeris: install with Docker

The image-only Aeris portal installation kit; site hosts run the separate
[Aeris Worker](https://github.com/mirror-and-mountain/aeris-worker).
The portal image and packages must be published before download-based setup.

## Quick start

With Bash, OpenSSL, Docker and Compose v2:

```sh
./setup.sh
./start.sh
```

Startup waits for the database and portal healthchecks, then starts the queue,
bundle builder and scheduler and checks that their containers are running.
Those background services deliberately have no HTTP healthcheck.

Follow [Install Aeris](https://github.com/mirror-and-mountain/aeris-docs/blob/main/deployment/install.md) and
[Update Aeris](https://github.com/mirror-and-mountain/aeris-docs/blob/main/deployment/update.md), or start at the
[documentation index](https://github.com/mirror-and-mountain/aeris-docs). The prospective repository
`https://github.com/mirror-and-mountain/aeris-docs` is not yet published.

## Private HTTPS for automatic worker provisioning

Follow [Set up automatic worker provisioning](https://github.com/mirror-and-mountain/aeris-docs/blob/main/deployment/worker-auto-provisioning.md#step-7a--set-up-private-https-for-worker-bootstrap)
to run `scripts/install-private-https.sh` on Ubuntu. The opt-in setup uses
Certbot with a zone-scoped Cloudflare DNS token, binds the bundle listener to
the Aeris server's private address, and reloads it when the certificate
renews. It does not modify the main Compose stack or the Cloudflare tunnel.

## Site analytics (optional)

Answer `true` to **Enable site analytics?** in `./setup.sh` to run self-hosted
[Umami](https://umami.is) with its own PostgreSQL database (Compose profile
`analytics`). Aeris creates the Umami websites, teams and users; customers and
operators open a site's dashboard from the portal and never see an Umami login.

Analytics needs its own public HTTPS hostname, for example
`https://analytics.example.com`, because visitors' browsers load the tracker
from it and the dashboard keeps its session in that origin's storage. With a
Cloudflare tunnel, add a second public hostname to the same tunnel:

| Public hostname | Service |
| --- | --- |
| `portal.example.com` | your existing portal route |
| `analytics.example.com` | `http://localhost:8090` (`AERIS_ANALYTICS_PORT`) |

Prefer a sibling of the portal hostname: Cloudflare's Universal SSL covers one
subdomain level, so `analytics.portal.example.com` needs an advanced
certificate. A path such as `/analytics` on the portal hostname is not
supported; Umami fixes its base path at build time and would share browser
storage with the portal.

The `analytics-proxy` service publishes Umami on that port. It serves the
`/aeris/sign-in` handoff page, forwards one-time codes to the portal, sends
expired sessions back to the portal, and refuses Umami routes Aeris manages:
password login, password and API-key changes, two-factor setup, administration,
and creating, deleting, resetting or transferring websites, teams and users.
Tracking (`/script.js`, `/api/send`) and dashboard reads pass through.

`setup.sh` generates the Umami database password, app secret and the
administrator password the portal rotates in on first use; it never prints
them. Disabling analytics later keeps its data volume; `./stop.sh` also stops
any analytics containers still running.

## Test

```sh
python3 -m unittest discover -s tests -v
```

The script tests stub Docker runtime commands; they do not start containers.
