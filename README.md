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

## Test

```sh
python3 -m unittest discover -s tests -v
```

The script tests stub Docker runtime commands; they do not start containers.
