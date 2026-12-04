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

## Custom application images

If you created a customized portal with
`composer create-project mirror-and-mountain/aeris`, push that project,
including its bundled `.github/workflows/image.yaml` and resolved
`composer.lock`, to your own GitHub repository with Actions enabled. Pushing
a version tag such as `v1.0.0` builds and publishes the application image to
that repository's GHCR package:

```dotenv
AERIS_IMAGE=ghcr.io/your-org/your-portal:1.0.0
```

Use your lowercase GitHub owner/repository and the published version. Select
this image during `./setup.sh` or change `AERIS_IMAGE` in this kit's `.env`;
the upstream default image does not include your application customizations.
For an existing installation, follow the upgrade procedure below.

Publishing uses the application repository's automatic `GITHUB_TOKEN`; its
repository/organization policies must allow package publishing. New GHCR
packages are private by default. Make yours public, or run
`docker login ghcr.io` on the deployment host with an account/token authorized
to pull it (`read:packages` for a classic personal access token). No GitHub
credentials belong in this kit's `.env`.

## Install

### Guided setup

With Bash, Docker and a recent Compose v2 plugin installed, run:

```sh
./setup.sh
```

The guide selects `local` or `hosting` features, the site title, HTTPS URL,
image, bind address/ports and feature flags, then offers **Start now?**.
It saves the profile as `AERIS_COMPOSE_MODE` in a private `.env` file.
OpenSSL is required to generate missing application/database credentials.
Existing credentials and unrelated environment settings are preserved on reruns;
changing mode resets the feature defaults for review. The scripts never execute
`.env` as shell code.

```sh
./start.sh
./stop.sh
```

These work from any directory and use the saved mode; an optional `local` or
`hosting` argument overrides it for that invocation. Start waits for MariaDB,
runs migrations, and starts the full stack (including both queues and the
scheduler), waiting for health checks. Images are pulled automatically if
missing; upgrades still require the maintenance procedure below. Stop retains
containers and volumes; it never deletes site/database data.

On the first start, follow the printed command to create a management account.
Saved portal branding and feature settings take precedence over `.env` defaults.
Social provider credentials and proxy trust still need manual configuration
when applicable. For hosting, configure the canonical HTTPS origin and a TLS
proxy/tunnel as described below.

Script tests use Python 3 and Compose configuration parsing, with all Docker
runtime commands stubbed so no containers are started or stopped:

```sh
python3 -m unittest discover -s tests -v
```

### Manual setup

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
   Hosting enables organization management but disables the customer-user portal
   and local site creation by default. To enable customer accounts, set
   `AERIS_USERS_ENABLED=true` in `.env` (organizations must also be enabled).
   Self-registration and user-created organizations are controlled separately by
   `AERIS_USER_ORGANIZATION_CREATION_ENABLED` when the customer-user portal is enabled.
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
