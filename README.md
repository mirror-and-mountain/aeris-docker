# Aeris: install with Docker

Run the prebuilt Aeris portal with Docker Compose. No PHP, Composer, Node or Go
is needed on the portal host. Install the separate Aeris worker on the hosts
that run your sites.

The application and its single ServerSideUp FPM-Apache image are maintained in
`mirror-and-mountain/aeris`. This repository is only the installation kit; it
does not contain application code or another Dockerfile.

> Initial release: the image and Composer packages must be published before
> these download-based instructions work. Scaffolding this repository does
> not publish an image.

## Install

1. Install Docker with the Compose plugin, clone/download this repository, and
   copy `.env.example` to `.env`. Keep `.env` private.
2. Set `AERIS_IMAGE` to a published, pinned version such as
   `ghcr.io/mirror-and-mountain/aeris:1.0.0`. Public images need no registry login.
3. Generate an application key and two **different** database passwords:

   ```sh
   docker run --rm --entrypoint php ghcr.io/mirror-and-mountain/aeris:1.0.0 \
     -r 'echo "base64:".base64_encode(random_bytes(32)).PHP_EOL;'
   ```

   Set that output as `APP_KEY`. To generate each database password:

   ```sh
   docker run --rm --entrypoint php ghcr.io/mirror-and-mountain/aeris:1.0.0 \
     -r 'echo bin2hex(random_bytes(32)).PHP_EOL;'
   ```

4. Choose one profile (use the same flags for subsequent commands):

   ```sh
   # Local feature set: no organizations/users by default, local sites enabled.
   docker compose -f compose.yaml -f compose.local.yaml pull
   docker compose -f compose.yaml -f compose.local.yaml up -d database
   docker compose -f compose.yaml -f compose.local.yaml run --rm portal php artisan migrate --force
   docker compose -f compose.yaml -f compose.local.yaml up -d
   docker compose -f compose.yaml -f compose.local.yaml exec portal php artisan aeris:portal-user
   ```

   For hosting, replace `compose.local.yaml` with `compose.hosting.yaml`.
   Infrastructure is identical: portal, queue, scheduler and MariaDB.
   Only feature flags differ; `.env` may override them, and saved portal
   settings take precedence over feature defaults.

5. Open `https://localhost:8443/management`, accept the local self-signed
   certificate, sign in, and enroll MFA. `AERIS_NAME` defaults to **Aeris**.
   A saved name in portal settings overrides that initial default.

The worker-credentials bind directory is read-only inside all application
containers at `/run/aeris/worker-credentials`. Put only worker pairing files
there; exclude private keys from Git and restrict permissions while ensuring
the container user (UID 33) can read them. Do not mount the Docker socket into
the portal.

## Hosting and tunnels

Set `APP_URL` to the canonical HTTPS origin, for example
`https://portal.example.com`. Both profiles enforce HTTPS and secure cookies,
including on localhost; “local” describes features, not weaker authentication.
Keep `APP_DEBUG=false`.

The default published ports bind only to `127.0.0.1`. Run cloudflared or another
TLS reverse proxy on the host. A tunnel can connect to
`http://127.0.0.1:8080`; set `AERIS_TRUSTED_PROXIES` to its actual observed
container-side peer IP or a deliberately scoped CIDR so forwarded HTTPS is
trusted. Never trust every proxy. Alternatively connect to the HTTPS origin
on port 8443 (configure its certificate appropriately).

For direct access, configure your TLS certificate/reverse proxy and deliberately
change the bind address/ports. The image's automatically generated certificate
is for local use, not public trust. MariaDB has no published host port.

## Workers

Follow `mirror-and-mountain/aeris-worker` installation and TLS-pairing instructions.
Native workers require Go and Docker. Workers may run on this host or elsewhere.
In Aeris, add the worker URL, bearer token and CA/client-certificate paths under
**Workers**. A local native worker can be reached from Docker through
`host.docker.internal`; its certificate must cover that hostname and its listener
must be reachable from the Docker network. Do not expose a plaintext remote API.

## Upgrade

Back up first, review release notes, and set `AERIS_IMAGE` to the new pinned
version. Using the hosting profile as an example:

```sh
docker compose -f compose.yaml -f compose.hosting.yaml pull
docker compose -f compose.yaml -f compose.hosting.yaml exec portal php artisan down
docker compose -f compose.yaml -f compose.hosting.yaml stop queue scheduler
docker compose -f compose.yaml -f compose.hosting.yaml run --rm portal php artisan migrate --force
docker compose -f compose.yaml -f compose.hosting.yaml up -d
docker compose -f compose.yaml -f compose.hosting.yaml exec portal php artisan up
```

Do not roll an image back across incompatible migrations without restoring its
matching database backup. This is a new schema, not an in-place migration from
the old portal.

## Backups

Preserve `.env` (especially `APP_KEY`), the MariaDB database, the storage volume
and external worker credentials together. Losing the application key makes
encrypted worker tokens and SSH private keys unreadable.

For a consistent snapshot, enter maintenance mode and stop queue/scheduler
before dumping the database and archiving storage. For example:

```sh
umask 077
docker compose -f compose.yaml -f compose.hosting.yaml exec -T database sh -c \
  'export MYSQL_PWD="$MARIADB_PASSWORD"; exec mariadb-dump --single-transaction -u"$MARIADB_USER" "$MARIADB_DATABASE"' \
  > aeris.sql
docker compose -f compose.yaml -f compose.hosting.yaml exec -T portal \
  tar -C /data -czf - storage > aeris-storage.tar.gz
```

Encrypt backups and test restoration into a separate Compose project. Restore
with the same application key and compatible image, run migrations if needed,
then restart queue/scheduler and leave maintenance mode. Never use
`docker compose down -v` on an installation you want to retain.
