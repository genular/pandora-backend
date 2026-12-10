---
icon: linux
description: "Verified Debian 12 (bookworm) base image build pipeline and core runtime stack versions for PANDORA v2.1.0."
---

# Linux distribution

To eliminate host dependency drift across R statistical packages, compiled BLAS/LAPACK extensions, PHP modules, and database engines, **PANDORA v2.1.0** targets a deterministic Debian-based Linux root filesystem published as **`genular/base_image:master`**. The child application image `genular/pandora:latest` builds directly on top of this base layer.

## Verified Core Runtime Stack

The component versions below are verified against the PANDORA `v2.1.0` reference environment:

| Layer | Component | Verified version / configuration | Role |
| :--- | :--- | :--- | :--- |
| **Platform** | PANDORA | `v2.1.0` | Biomedical discovery, SIMON AutoML, explainability & external validation |
| **Operating system** | Debian GNU/Linux | `12 (bookworm)` | Custom `debootstrap` root filesystem (`genular/base_image:master`) |
| **Web server / proxy** | Nginx | `1.22.1` | Serves static frontend (`3010`) and proxies backend (`3011`), analysis (`3012`), and plots (`3013`) with `server_tokens off` and `128M` max upload body |
| **Backend API runtime** | PHP (PHP-FPM & CLI) | `8.2.36` | Slim REST API, Composer scripts, streaming Data Intake Doctor, OpenAPI 3.0.3 builder, AI Assistant orchestrator |
| **Statistical & ML engine** | R | `4.5.3 (2026-03-11)` | Plumber API servers and asynchronous `cron/main.R` training runner (`163 / 243` ML packages installed on the reference instance: `Cls 129`, `Reg 94`, `Surv 4` across `coxnet_lasso`, `coxnet_elastic`, `coxnet_ridge`, `coxph`) |
| **Database** | MariaDB | `10.11.19` | Relational persistence bound strictly to `127.0.0.1:3306` |
| **R process manager** | PM2 | `5.3.0` | Manages the 6-worker R Plumber pool: `2` `pandora-analysis` (`127.0.0.1:8181–8182`) + `4` `pandora-plots` (`127.0.0.1:8184–8187`) |
| **Container supervisor** | `supervisord` | Foreground (`nodaemon=true`) | Coordinates `prepare_storage`, `mariadb`, `php-fpm`, `nginx`, `pm2`, and `cron` |
| **Frontend build toolchain** | Node.js / Webpack / Vue | Node `v14.21.2`, Webpack `4`, Vue `2.6.12` (Yarn) | Compiles `genular/pandora` SPA into static assets at `/var/www/genular/pandora/compiled/web` |

{% hint style="info" %}
**Zero extra base-image packages required for v2.1.0 analytics:** Train-only Empirical-Bayes ComBat, batch mean-centering, OLS covariate residualization (`cron/functions/batchAdjust.R`), and pure-R KNN SMOTE are implemented directly in base R without adding Bioconductor, PHP, or Node package dependencies.
{% endhint %}

## Base Image Build Process (`make_image.sh`)

Maintainers build `genular/base_image:master` using the scripts under `pandora-backend/documentation/docker_images/base_image/`:

1. **`make_image.sh` orchestration:** Invokes `./debootstrap` against Debian `stable` (`bookworm` on the verified v2.1.0 build) into `./images/genular`, registers a Bash `EXIT` trap so bind-mounted virtual filesystems (`dev`, `dev/pts`, `proc`, `sys`) are always unmounted safely even if a build exits early, and packages the resulting root filesystem as `./images/genular_<YYYY_MM_DD>.tar` using `tar --numeric-owner`.
2. **System repository and dependency provisioning (`debootstrap`):**
   * Configures Debian main/contrib/non-free + security and updates repositories, PHP 8.2 APT repository (`packages.sury.org`), Yarn repository, R toolchain and native math/graphics libraries, MariaDB server/client, Nginx, PM2, `supervisord`, and Python 3.
   * Creates the `genular` service user and prepares `/var/www/genular`.
   * Installs hardened Nginx site configs (`/etc/nginx/sites-available/default` and `/etc/nginx/sites-available/genular.conf`), MariaDB configuration pinned to `bind-address = 127.0.0.1`, and the cron fragment `/etc/cron.d/genular` (owned `root:root`, mode `0644`).
   * Removes legacy diagnostic probes (e.g., `/var/www/html/genular-info.php`).
3. **Database credential generation:** Unless overridden at **base-image build time** with `MYSQL_ROOT_PASSWORD` and `MYSQL_APP_PASSWORD`, `debootstrap` generates independent random 48-character hex passwords via `openssl rand -hex 24`, restricts both `root` and `genular` accounts to `localhost`, and writes `/root/.my.cnf` and `/root/.my-app.cnf` with mode `0600`.
4. **Hardened runtime defaults:** On container start, `entrypoint.sh` provisions `/etc/php/8.2/fpm/conf.d/99-pandora.ini` (`display_errors = Off`, `expose_php = Off`, `cgi.fix_pathinfo = 0`, `post_max_size = 128M`, `upload_max_filesize = 128M`, `session.cookie_httponly = 1`, `session.cookie_samesite = Lax`, `session.use_strict_mode = 1`, session directory `/var/lib/php/sessions` at mode `1733`).

### Rebuilding and Importing Locally (Maintainers)

Run from `pandora-backend/documentation/docker_images/base_image/` on a Debian/Ubuntu build host with `sudo` access:

```bash
# Build the compressed Debian root filesystem tarball
LANG=en_US.UTF-8 sudo ./make_image.sh

# Import the generated tarball as the local Docker base image
sudo cat ./images/genular_YYYY_MM_DD.tar | sudo docker import - genular/base_image:master

# Verify import
docker image ls genular/base_image
```

*(Pass an optional GitHub PAT as the first argument to `./make_image.sh` only if your fork requires access to private repositories during image build; clear or disable shell history if passing secrets via CLI arguments.)*

To build the child release image `genular/pandora:latest` from `pandora-backend/documentation/docker_images/`:

```bash
docker build --no-cache --tag "genular/pandora:latest" --file ./Dockerfile .
```

## Related Pages

* [Source code & architecture](source-code.md) — Two-repository layout, `supervisord` services, 6-worker PM2 R pool, migrations, and development setup.
* [Installation](../getting-started/quickstart/installation/README.md) — Running the prebuilt `genular/pandora:latest` container.
* [What's new in v2.1.0](changelog-v2-1.md) — Summary of v2.1.0 platform changes.
