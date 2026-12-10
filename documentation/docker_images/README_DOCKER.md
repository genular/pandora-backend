# Pandora Docker Images Documentation

This README provides instructions for building, publishing, and running Docker images for the PANDORA project.

## Base Image Creation

The `./base_image` directory contains scripts necessary to create the parent Docker image.

### Usage

To build the base image, execute the following command:

```bash
LANG=en_US.UTF-8 sudo ./make_image.sh
```

This command pre-installs basic Genular dependencies from a Debian distribution and compiles a custom image, which is then used in Dockerfiles.

## Publishing the PANDORA Base Image

After the build is completed with `./make_image.sh`, the image will be compressed inside the `./base_image/images` directory.

### Importing the Local TAR Image

First, replace `FILE_NAME` with the actual filename:

```bash
sudo cat ./FILE_NAME.tar | sudo docker import - genular/base_image:master
```

Verify the image is properly imported:

```bash
# List all Docker images
docker image ls -a
```

#### Logging into the Docker Repository

If not already logged in:

```bash
cat ~/my_password.txt | docker login --username foo --password-stdin
```

### Pushing Your Image to an Online Repository

To push the image:

```bash
docker push genular/base_image:master
```

#### Alternatively, Upload to a CDN

For uploading to a CDN:

```bash
rclone copy ./genular.tar genular-spaces:genular/docker-parent-images
```

## Publishing Child Genular PANDORA Image

Auto-build is configured on [Docker Hub](https://hub.docker.com/?namespace=genular). A new `genular/pandora:latest` container will be built automatically upon detecting changes in the pandora-backend github repository.

To build manually:

### Adjusting Configuration Variables

Generate a configuration JSON template:

```bash
cd pandora-backend/server/backend && composer generate-docker-config
```

This creates a new file: `documentation/docker_images/configuration.json`. Modify this file as needed and save it as `./configuration.example.json`.

### Building the Docker Image

Build the image (remove `--network=host` if unnecessary):

```bash
docker build --no-cache --network=host --tag "genular/pandora:latest" --file ./Dockerfile .
```

Run the image to verify it works:

```bash
docker run --rm --detach --name genular_latest --tty --interactive \
  --env IS_DOCKER='true' \
  --env TZ=Europe/London \
  --oom-kill-disable \
  --volume genular_frontend_latest:/var/www/genular/pandora \
  --volume genular_backend_latest:/var/www/genular/pandora-backend \
  --volume genular_data_latest:/mnt/usrdata \
  --publish 3010:3010 \
  --publish 3011:3011 \
  --publish 3012:3012 \
  --publish 3013:3013 genular/pandora:latest
```

#### Publishing the New Image

Push the new image to Docker Hub:

```bash
docker push genular/pandora:latest
```

## Running the PANDORA Container

Prepare the environment and pull the [genular/pandora](https://cloud.docker.com/u/genular/repository/docker/genular/pandora) image from Docker Hub. Run a container with mounted volumes and port mapping:

```bash
docker run --rm --detach --name genular_latest_custom --tty --interactive \
  --env IS_DOCKER='true' \
  --env TZ=Europe/London \
  --env SERVER_FRONTEND_URL="http://localhost:4010" \
  --env SERVER_BACKEND_URL="http://localhost:4011" \
  --env SERVER_HOMEPAGE_URL="http://localhost:4010" \
  --env SERVER_ANALYSIS_URL="http://localhost:4012" \
  --env SERVER_PLOTS_URL="http://localhost:4013" \
  --oom-kill-disable  \
  --volume genular_frontend_latest:/var/www/genular/pandora \
  --volume genular_backend_latest:/var/www/genular/pandora-backend \
  --volume genular_data_latest:/mnt/usrdata \
  --publish 4010:4010 \
  --publish 4011:4011 \
  --publish 4012:4012 \
  --publish 4013:4013 genular/pandora:latest
```

After starting the container, access PANDORA at `http://localhost:3010` to create your account.

### Security & Runtime Environment Variables

No extra environment variables are required for standalone `http://localhost:3010` or direct LAN installations. On first setup, `ComposerScripts::updateConfiguration` automatically generates cryptographically random hex values for `default.salt`, `default.secret`, and `default.security.app_key` when empty or placeholder, creates the private runtime scratch subdirectories with mode `2770` (`genular:www-data`), and restricts `config.yml` to mode `0640`.

- `PANDORA_APP_KEY`: Mandatory 32-byte symmetric key (`base64:...` or 64-character hex) for AES-256-GCM at-rest encryption (`enc:v1:...`) of stored per-user API keys (`users_details.llm_api_key`). Auto-generated into `config.yml` when omitted; generate an explicit one with:
  `echo "base64:$(openssl rand -base64 32)"`
  Keep the same value across container recreations when reusing a persistent MySQL volume so previously encrypted keys remain readable.
- `PANDORA_TRUSTED_PROXIES`: Comma-separated list of reverse-proxy IP addresses or CIDR ranges allowed to supply forwarded client IP headers (`X-Forwarded-For`, `X-Real-IP`, and `CF-Connecting-IP` when enabled). Defaults strictly to loopback (`127.0.0.1,::1`). Set this only when terminating traffic through a proxy on another host or Docker bridge network, for example:
  `--env PANDORA_TRUSTED_PROXIES="127.0.0.1,::1,172.18.0.0/16"`
- `PANDORA_TRUST_CLOUDFLARE_HEADERS`: Boolean (`true`/`false`, default `false`). Enable only when the container is deployed behind Cloudflare Tunnel or a Cloudflare reverse proxy.
- `PANDORA_RUNTIME_PATH`: Optional private scratch/runtime directory outside `/tmp` (mode `2770`). Defaults to `/mnt/usrdata/runtime` when `/mnt/usrdata` is mounted, or `/mnt/runtime` otherwise.
- `PANDORA_AGY_API_URL` / `PANDORA_AGY_API_SOCKET` / `PANDORA_AGY_API_BIN` / `PANDORA_AGY_API_KEY` / `PANDORA_AGY_API_ACCESS` (also accepting `AGY_API_*` fallbacks, or `default.security.agy_api_*` in `config.yml`): Optional server-only integration with a host `agy-api` daemon for the embedded AI Assistant and ROC `describe_ai`. In standalone Docker containers where the binary is absent and neither URL nor socket is configured, the local `agy-api` option stays hidden automatically and users configure their own external OpenAI-compatible HTTPS API key. To bridge a host daemon from a container, pass `--env PANDORA_AGY_API_URL="http://host.docker.internal:8787"` (with an appropriate `--add-host` / network route and optional `PANDORA_AGY_API_KEY`) or mount its Unix socket via `PANDORA_AGY_API_SOCKET`. Set `PANDORA_AGY_API_ACCESS` to `all` (default), `admin` (Global Admins only), or `disabled`.
- `MYSQL_ROOT_PASSWORD` / `MYSQL_APP_PASSWORD` (base-image build time only): Optional overrides when running `base_image/make_image.sh` / `base_image/debootstrap`. When unset, `debootstrap` generates random 48-character hex passwords, writes `/root/.my.cnf` with mode `0600`, restricts both `root` and `genular` accounts to `localhost`, and binds MariaDB to `127.0.0.1`.
- **Automatic Idempotent Schema Migrations:** Fresh installs load `documentation/installation/schema.sql` directly. On container startup (including upgrades reusing an existing `/mnt/usrdata/mysql` volume), `prepare_docker_storage.sh` automatically waits for MariaDB readiness and applies every `*.sql` script in `documentation/installation/migrations/` idempotently before starting PM2 workers. No extra R/Bioconductor, PHP, or Node packages are required beyond the base image (train-only Empirical-Bayes ComBat and OLS covariate residualization run in pure base R).

## Helper Commands

- SSH into a running container:
  `docker exec -it genular /bin/bash`
- List all running containers:
  `docker ps`
- Stop a container:
  `docker stop genular`
- Delete a specific image:
  `docker rmi IMAGE_ID`
- Prune all images:
  `docker system prune -a`
- Delete a Docker volume:
  `docker volume rm genular_data`


# chroot
```bash
# Navigate to your debootstrap directory
cd ./documentation/docker_images/base_image/images/genular

sudo mount --bind /dev dev/
sudo mount --bind /dev/pts dev/pts/
sudo mount -t proc /proc proc/
sudo mount -t sysfs /sys sys/
sudo mount -t tmpfs tmpfs tmp/

sudo chroot .

## TO EXIT
exit

cd ..

# Unmount the filesystems
sudo umount -l ./genular/tmp/
sudo umount -l ./genular/sys/
sudo umount -l ./genular/proc/
sudo umount -l ./genular/dev/pts/
sudo umount -l ./genular/dev/

```
