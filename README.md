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
   Infrastructure is identical: portal, queue, bundle builder, scheduler and MariaDB.
   Only feature flags differ; `.env` may override them, and saved portal
   settings take precedence over feature defaults. Keep `DB_QUEUE_RETRY_AFTER`
   greater than the backup job's 1050-second timeout (1200 is the default).

   The full `up -d` command starts queues and the scheduler automatically.
   Keep `queue`, `bundle-builder` and `scheduler` running: starting only
   `portal` is not enough for backups, site tasks or background checks.
   Use `docker compose -f compose.yaml -f compose.local.yaml ps` to check
   them (substitute `compose.hosting.yaml` for hosting).

5. Open `https://localhost:8443/management`, accept the local self-signed
   certificate, sign in, and enroll MFA. `AERIS_NAME` defaults to **Aeris**.
   A saved name in portal settings overrides that initial default.

Do not mount the Docker socket into the portal.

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

In **Workers**, create a bundle using a published worker version tag, the target
host platform and the worker API address reachable from the portal. Download it,
transfer it securely to the worker host, unpack it and run `./install.sh`.
The dedicated bundle-builder service builds the bundle from worker source,
requiring outbound access to GitHub and Go module dependencies. The archive contains private credentials;
restrict access and remove downloaded copies after installation.

The worker can run on this host or elsewhere. For a worker on the portal's
Docker host, `host.docker.internal` may be used if the worker listener is
reachable from the container. Remote hosts need a reachable address and firewall
rules for the worker API port. The portal manages the worker's TLS trust and
client identity; no worker certificate paths are needed in `.env`.

## Upgrade

Back up first, review release notes, and set `AERIS_IMAGE` to the new pinned
version. Using the hosting profile as an example:

```sh
docker compose -f compose.yaml -f compose.hosting.yaml pull
docker compose -f compose.yaml -f compose.hosting.yaml exec portal php artisan down
docker compose -f compose.yaml -f compose.hosting.yaml stop queue bundle-builder scheduler
docker compose -f compose.yaml -f compose.hosting.yaml run --rm portal php artisan migrate --force
docker compose -f compose.yaml -f compose.hosting.yaml up -d
docker compose -f compose.yaml -f compose.hosting.yaml exec portal php artisan up
```

Do not roll an image back across incompatible migrations without restoring its
matching database backup. This is a new schema, not an in-place migration from
the old portal.

## Backups

Preserve `.env` (especially `APP_KEY`), the MariaDB database and the storage volume
together. Losing the application key makes encrypted worker credentials and SSH
private keys unreadable.

For a consistent snapshot, enter maintenance mode and stop the queue,
bundle-builder and scheduler services before dumping the database and
archiving storage. For example:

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
