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
        /mnt/runtime/extract \
    && chown -R genular:www-data /mnt/data /mnt/usrdata /mnt/runtime \
    && chmod 2770 /mnt/data /mnt/usrdata /mnt/runtime \
        /mnt/runtime/downloads \
        /mnt/runtime/plots_cache \
        /mnt/runtime/php_cache \
        /mnt/runtime/php_sessions \
        /mnt/runtime/uploads \
        /mnt/runtime/locks \
        /mnt/runtime/extract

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
    && /usr/bin/php8.2 /usr/local/bin/composer install --no-dev --ignore-platform-reqs \
    && /usr/bin/php8.2 /usr/local/bin/composer post-install /tmp/configuration.json

# Switch back to root for remaining hardening tasks
USER root

RUN if [ -f /var/www/genular/pandora-backend/config.yml ]; then \
        chown genular:www-data /var/www/genular/pandora-backend/config.yml \
        && chmod 0640 /var/www/genular/pandora-backend/config.yml; \
    fi \
    && if [ -d /var/www/genular/pandora-backend/server/backend/public/downloads ]; then \
        find /var/www/genular/pandora-backend/server/backend/public/downloads -mindepth 1 ! -name 'index.html' -delete; \
    fi \
    && rm -f /var/www/html/genular-info.php \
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
    && for site_conf in /etc/nginx/sites-available/genular.conf /etc/nginx/sites-available/default; do \
        if [ -f "$site_conf" ]; then \
            chown root:www-data "$site_conf" && chmod 0640 "$site_conf"; \
        fi; \
    done \
    && if [ -f /etc/mysql/mariadb.conf.d/50-server.cnf ]; then \
        sed -i 's/^[[:space:]]*skip-bind-address/# skip-bind-address/' /etc/mysql/mariadb.conf.d/50-server.cnf; \
        sed -i -E 's/^[[:space:]]*#?[[:space:]]*bind-address[[:space:]]*=.*/bind-address\t\t= 127.0.0.1/' /etc/mysql/mariadb.conf.d/50-server.cnf; \
    fi \
    && if ! /usr/bin/Rscript -e 'quit(status = if (requireNamespace("svglite", quietly = TRUE)) 0L else 1L)' >/dev/null 2>&1; then \
        apt-get update \
        && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends libfontconfig1-dev libfreetype-dev libfribidi-dev libharfbuzz-dev libcairo2-dev librsvg2-bin \
        && /usr/bin/Rscript -e 'options(Ncpus = max(1L, parallel::detectCores() - 1L)); install.packages("svglite", repos = "https://cloud.r-project.org")' \
        && rm -rf /var/lib/apt/lists/*; \
    fi

EXPOSE 3010 3011 3012 3013

ENTRYPOINT ["/entrypoint.sh"]
