# vim:set ft=dockerfile:
# escape=\

FROM "genular/base_image:master"

LABEL maintainer="LogIN- <atomic.research.lab@gmail.com>"

# Set a working directory
WORKDIR /tmp

# If you have custom configuration variables you can pass it like this:
# just add "composer post-install /tmp/configuration.json" as a last in RUN command
COPY ./configuration.example.json /tmp/configuration.json

## This script will check for any custom mount-points and its managed by supervisor
## It will also start mysql and pm2 supervisor tasks
COPY ./prepare_docker_storage.sh /tmp/prepare_docker_storage.sh
RUN chmod +x /tmp/prepare_docker_storage.sh

COPY ["./supervisord.conf", "/etc/supervisor/conf.d/supervisord.conf"] 

COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

COPY ./configure_runtime_pool.sh /usr/local/bin/configure_runtime_pool.sh
RUN chmod 0755 /usr/local/bin/configure_runtime_pool.sh

# Set default environment variables for URLs
ENV SERVER_FRONTEND_URL="http://localhost:3010" SERVER_HOMEPAGE_URL="http://localhost:3010" \
    SERVER_BACKEND_URL="http://localhost:3011" SERVER_ANALYSIS_URL="http://localhost:3012" \
    SERVER_PLOTS_URL="http://localhost:3013"

# Prepare private data and runtime directories shared via genular:www-data (setgid 2770)
RUN mkdir -p /mnt/data /mnt/usrdata \
        /mnt/runtime/downloads \
        /mnt/runtime/plots_cache \
        /mnt/runtime/php_cache \
        /mnt/runtime/php_sessions \
        /mnt/runtime/uploads \
        /mnt/runtime/locks \
        /mnt/runtime/locks/cancel \
        /mnt/runtime/extract \
        /mnt/runtime/tmp \
    && chown -R genular:www-data /mnt/data /mnt/usrdata /mnt/runtime \
    && chmod 2771 /mnt/usrdata \
    && chmod 2770 /mnt/data /mnt/runtime \
        /mnt/runtime/downloads \
        /mnt/runtime/plots_cache \
        /mnt/runtime/php_cache \
        /mnt/runtime/php_sessions \
        /mnt/runtime/uploads \
        /mnt/runtime/locks \
        /mnt/runtime/locks/cancel \
        /mnt/runtime/extract \
        /mnt/runtime/tmp

USER genular

# Build and configure PANDORA
RUN cd /var/www/genular/pandora \
    && git checkout . && git fetch && git checkout master && git pull origin master \
    && yarn install --check-files --ignore-engines \
    && yarn run webpack:web:prod \
	    --isDemoServer=false \
	    --server_frontend=${SERVER_FRONTEND_URL} \
	    --server_backend=${SERVER_BACKEND_URL} \
	    --server_homepage=${SERVER_HOMEPAGE_URL} \
    && mkdir -p /var/www/genular/pandora/compiled/web \
    && printf '%s|%s|%s\n' "${SERVER_FRONTEND_URL}" "${SERVER_BACKEND_URL}" "${SERVER_HOMEPAGE_URL}" > /var/www/genular/pandora/compiled/web/.pandora_build_urls \
    && cd /var/www/genular/pandora-backend/server/backend/ \
    && git checkout . && git fetch && git checkout master && git pull origin master \
    && /usr/bin/php8.2 /usr/local/bin/composer install --no-dev --ignore-platform-reqs

# Switch back to root for config parity, vhost rendering, hardening, and missing R speed packages
USER root

RUN if [ -f /var/www/genular/pandora-backend/config.yml ]; then \
        chown genular:www-data /var/www/genular/pandora-backend/config.yml \
        && chmod 0640 /var/www/genular/pandora-backend/config.yml; \
    fi \
    && if [ -d /var/www/genular/pandora-backend/server/backend/public/downloads ]; then \
        find /var/www/genular/pandora-backend/server/backend/public/downloads -mindepth 1 ! -name 'index.html' -delete; \
    fi \
    && rm -f /var/www/html/genular-info.php /var/www/genular/pandora-backend/Rplots.pdf \
    && mkdir -p /var/lib/php/sessions \
    && chown -hR root:www-data /var/lib/php \
    && chmod 0755 /var/lib/php \
    && chmod 1733 /var/lib/php/sessions \
    && CFG_ROOT="/var/www/genular/pandora-backend/documentation/docker_images/base_image/configs" \
    && if [ -f "${CFG_ROOT}/etc/nginx/nginx.conf" ]; then \
        cp "${CFG_ROOT}/etc/nginx/nginx.conf" /etc/nginx/nginx.conf \
        && chown root:root /etc/nginx/nginx.conf \
        && chmod 0644 /etc/nginx/nginx.conf; \
    fi \
    && if [ -f "${CFG_ROOT}/etc/nginx/conf.d/pandora-upstreams.conf" ]; then \
        mkdir -p /etc/nginx/conf.d \
        && cp "${CFG_ROOT}/etc/nginx/conf.d/pandora-upstreams.conf" /etc/nginx/conf.d/pandora-upstreams.conf \
        && chown root:root /etc/nginx/conf.d/pandora-upstreams.conf \
        && chmod 0644 /etc/nginx/conf.d/pandora-upstreams.conf; \
    fi \
    && if [ -f "${CFG_ROOT}/etc/php/8.2/fpm/php.ini" ]; then \
        mkdir -p /etc/php/8.2/fpm \
        && cp "${CFG_ROOT}/etc/php/8.2/fpm/php.ini" /etc/php/8.2/fpm/php.ini \
        && chown root:root /etc/php/8.2/fpm/php.ini \
        && chmod 0644 /etc/php/8.2/fpm/php.ini; \
    fi \
    && if [ -f "${CFG_ROOT}/etc/php/8.2/pool.d/www.conf" ]; then \
        mkdir -p /etc/php/8.2/fpm/pool.d \
        && cp "${CFG_ROOT}/etc/php/8.2/pool.d/www.conf" /etc/php/8.2/fpm/pool.d/www.conf \
        && chown root:root /etc/php/8.2/fpm/pool.d/www.conf \
        && chmod 0644 /etc/php/8.2/fpm/pool.d/www.conf; \
    fi \
    && if [ -f "${CFG_ROOT}/etc/mysql/mariadb.conf.d/50-server.cnf" ]; then \
        mkdir -p /etc/mysql/mariadb.conf.d \
        && cp "${CFG_ROOT}/etc/mysql/mariadb.conf.d/50-server.cnf" /etc/mysql/mariadb.conf.d/50-server.cnf \
        && chown root:root /etc/mysql/mariadb.conf.d/50-server.cnf \
        && chmod 0644 /etc/mysql/mariadb.conf.d/50-server.cnf; \
    fi \
    && if [ -f "${CFG_ROOT}/etc/cron.d/genular" ]; then \
        mkdir -p /etc/cron.d \
        && cp "${CFG_ROOT}/etc/cron.d/genular" /etc/cron.d/genular \
        && chown root:root /etc/cron.d/genular \
        && chmod 0644 /etc/cron.d/genular; \
    fi \
    && if [ -f /var/www/genular/pandora-backend/ecosystem.config.example.js ]; then \
        sed 's|const backendPath = PLACEHOLDER|const backendPath = "/var/www/genular/pandora-backend"|g' \
            /var/www/genular/pandora-backend/ecosystem.config.example.js \
            > /var/www/genular/pandora-backend/ecosystem.config.js \
        && chown genular:www-data /var/www/genular/pandora-backend/ecosystem.config.js \
        && chmod 0644 /var/www/genular/pandora-backend/ecosystem.config.js; \
    fi \
    && if [ -d /etc/nginx/sites-available ]; then \
        for vhost in genular.conf default; do \
            if [ -f "${CFG_ROOT}/etc/nginx/sites-available/${vhost}" ]; then \
                cp "${CFG_ROOT}/etc/nginx/sites-available/${vhost}" "/etc/nginx/sites-available/${vhost}"; \
            fi; \
        done; \
    fi \
    && cd /var/www/genular/pandora-backend/server/backend/ \
    && COMPOSER_ALLOW_SUPERUSER=1 /usr/bin/php8.2 /usr/local/bin/composer post-install /tmp/configuration.json \
    && cd /tmp \
    && if [ -f /var/www/genular/pandora-backend/config.yml ]; then \
        chown genular:www-data /var/www/genular/pandora-backend/config.yml \
        && chmod 0640 /var/www/genular/pandora-backend/config.yml; \
    fi \
    && if [ -d /var/www/genular/pandora-backend/server/backend/source/logs ]; then \
        chown -R genular:www-data /var/www/genular/pandora-backend/server/backend/source/logs; \
    fi \
    && for site_conf in /etc/nginx/sites-available/genular.conf /etc/nginx/sites-available/default; do \
        if [ -f "$site_conf" ]; then \
            chown root:www-data "$site_conf" && chmod 0640 "$site_conf"; \
        fi; \
    done \
    && if [ -d /etc/sudoers.d ]; then \
        printf '%s\n' 'www-data ALL=(root) NOPASSWD: /usr/local/bin/pm2 *' > /etc/sudoers.d/www-data-pm2 \
        && printf '%s\n' 'www-data ALL=(root) NOPASSWD: /usr/bin/supervisorctl *' > /etc/sudoers.d/www-data-supervisorctl \
        && chown root:root /etc/sudoers.d/www-data-pm2 /etc/sudoers.d/www-data-supervisorctl \
        && chmod 0440 /etc/sudoers.d/www-data-pm2 /etc/sudoers.d/www-data-supervisorctl; \
    fi \
    && if [ -f /etc/mysql/mariadb.conf.d/50-server.cnf ]; then \
        sed -i 's/^[[:space:]]*skip-bind-address/# skip-bind-address/' /etc/mysql/mariadb.conf.d/50-server.cnf; \
        sed -i -E 's/^[[:space:]]*#?[[:space:]]*bind-address[[:space:]]*=.*/bind-address\t\t= 127.0.0.1/' /etc/mysql/mariadb.conf.d/50-server.cnf; \
    fi \
    && chmod 0755 /var/www/genular/pandora-backend/cron/run_slot.sh /var/www/genular/pandora-backend/cron/maintenance.sh /var/www/genular/pandora-backend/cron/exec_isolated.sh /var/www/genular/pandora-backend/cron/run_model_worker.R /var/www/genular/pandora-backend/cron/run_preprocess_worker.R /var/www/genular/pandora-backend/server/includes/scripts/fast_ingest_cli.R /var/www/genular/pandora-backend/server/includes/scripts/run_isolated_plumber_job.R \
    && MISSING_R_PKGS="$(/usr/bin/Rscript --vanilla -e 'req <- c("svglite","filelock","irlba","RSpectra","matrixStats","processx"); cat(req[!vapply(req, requireNamespace, logical(1L), quietly = TRUE)], sep = " ")')" \
    && if [ -n "$MISSING_R_PKGS" ]; then \
        if printf ' %s ' "$MISSING_R_PKGS" | grep -q ' svglite '; then \
            if grep -q 'VERSION_CODENAME=bookworm' /etc/os-release 2>/dev/null && [ -f /etc/apt/sources.list ]; then \
                sed -i -E 's/\bstable(-security|-updates)?\b/bookworm\1/g' /etc/apt/sources.list; \
            fi \
            && apt-get update -o Dir::Etc::sourcelist=/etc/apt/sources.list -o Dir::Etc::sourceparts=- -o APT::Get::List-Cleanup=0 \
            && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends libfontconfig1-dev libfreetype-dev libfribidi-dev libharfbuzz-dev libcairo2-dev librsvg2-bin \
            && rm -rf /var/lib/apt/lists/*; \
        fi \
        && /usr/bin/Rscript --vanilla -e 'pkgs <- strsplit(commandArgs(TRUE)[1], " +")[[1]]; pkgs <- pkgs[nzchar(pkgs)]; options(Ncpus = max(1L, parallel::detectCores() - 1L)); install.packages(pkgs, repos = "https://cloud.r-project.org"); still <- pkgs[!vapply(pkgs, requireNamespace, logical(1L), quietly = TRUE)]; if (length(still)) stop("Failed to install R packages: ", paste(still, collapse = ", "))' "$MISSING_R_PKGS"; \
    fi

HEALTHCHECK --interval=10s --timeout=5s --start-period=180s --retries=12 \
    CMD /bin/sh -c 'PORT="$(printf "%s" "${SERVER_BACKEND_URL:-http://localhost:3011}" | sed -nE "s|^https?://[^/:]+:([0-9]+)(/.*)?$|\1|p")"; [ -n "$PORT" ] || PORT=3011; curl -fsS --max-time 3 "http://127.0.0.1:${PORT}/backend/system/ready" >/dev/null'

EXPOSE 3010 3011 3012 3013

ENTRYPOINT ["/entrypoint.sh"]
