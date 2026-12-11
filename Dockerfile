ARG COMPOSER_UID=2000
ARG WWW_DATA_UID=33
ARG WWW_DATA_GID=33
ARG COMPOSER_HOME=/home/composer

FROM debian:12.15-slim AS base

# Exact versions so Renovate can bump them (a ^4.1 range silently held us on
# 4.1.0 while 5.x shipped).
# renovate: datasource=packagist depName=islandora/crayfish
ARG CRAYFISH_VERSION=5.0.2
# renovate: datasource=packagist depName=discoverygarden/crayfish-commons-syn
ARG SYN_VERSION=1.0.0

ARG COMPOSER_UID=2000
ARG WWW_DATA_UID=33
ARG WWW_DATA_GID=33
ARG COMPOSER_HOME=/home/composer
ENV COMPOSER_HOME=$COMPOSER_HOME

ARG TARGETARCH
ARG TARGETVARIANT

EXPOSE 80

RUN \
  --mount=type=cache,target=/var/lib/apt/lists,sharing=locked,id=debian-apt-lists-$TARGETARCH$TARGETVARIANT \
  --mount=type=cache,target=/var/cache/apt/archives,sharing=locked,id=debian-apt-archives-$TARGETARCH$TARGETVARIANT \
  <<'EOS'
set -e
apt-get -qqy update
DEBIAN_FRONTEND=noninteractive apt-get install -y -o Dpkg::Options::="--force-confnew" --no-install-recommends --no-install-suggests \
  ca-certificates curl git openssl sudo unzip \
  ffmpeg imagemagick tesseract-ocr \
  apache2 apache2-utils php php-common php-dev libapache2-mod-php \
  php-ctype php-iconv php-simplexml php-curl \
  poppler-utils ghostscript
EOS

FROM base AS composer-install

# composer install (pinned image so Renovate tracks it)
COPY --link --from=composer/composer:2.11.4-bin /composer /usr/local/bin/composer

FROM composer-install AS general-configuration

COPY --link imagemagick_policy.xml /etc/ImageMagick-6/policy.xml

#--------------------------------------------------------------
# setup PHP
ARG PHP_INI_DIR=/etc/php/8.2
WORKDIR $PHP_INI_DIR
COPY --link dgi_99-config.ini dgi/99-config.ini
RUN ln -s $PHP_INI_DIR/dgi/99-config.ini apache2/conf.d/99-config.ini \
  && ln -s $PHP_INI_DIR/dgi/99-config.ini cli/conf.d/99-config.ini
WORKDIR /

# setup apache2
#RUN echo 'ServerName localhost' >> /etc/apache2/apache2.conf \
RUN echo 'ErrorLog /dev/stderr' >> /etc/apache2/apache2.conf \
  && echo 'CustomLog /dev/stdout combined env=!dontlog' >> /etc/apache2/apache2.conf \
  && chown -R $WWW_DATA_UID /var/log/apache2

# disable and enable sites
COPY --link 25-80-crayfish.conf /etc/apache2/sites-available/
COPY --link --chown=$WWW_DATA_UID:$WWW_DATA_GID healthz.html /opt/www-healthz/healthz.html
RUN a2dissite default-ssl.conf \
  && a2ensite 25-80-crayfish.conf \
  && rm /etc/apache2/sites-enabled/000-default.conf

# enable apache2 modules and sites
RUN a2enmod rewrite \
  && a2enmod ssl \
  && a2enmod proxy_http \
  && a2enmod headers


RUN useradd composer -g $WWW_DATA_GID -m --uid $COMPOSER_UID -d $COMPOSER_HOME

FROM general-configuration AS project-installation

#--------------------------------------------------------------
# setup crayfish

USER composer

WORKDIR /opt/www

RUN --mount=type=cache,target=/home/composer/cache,uid=$COMPOSER_UID \
  composer create-project --no-dev --no-interaction -- "islandora/crayfish:${CRAYFISH_VERSION}" crayfish

WORKDIR crayfish

COPY --link --chown=$COMPOSER_UID:$WWW_DATA_GID crayfish/Homarus/ crayfish/common/ Homarus/config/
COPY --link --chown=$COMPOSER_UID:$WWW_DATA_GID crayfish/Hypercube/ crayfish/common/ Hypercube/config/
COPY --link --chown=$COMPOSER_UID:$WWW_DATA_GID crayfish/Houdini/ crayfish/common/ Houdini/config/

COPY --link --chown=$COMPOSER_UID:$WWW_DATA_GID crayfish/syn-settings.xml syn-settings.xml

RUN \
  --mount=type=secret,id=composer-auth,target=/home/composer/auth.json,uid=$COMPOSER_UID \
  --mount=type=cache,target=/home/composer/cache,uid=$COMPOSER_UID \
  <<EOS
set -e
# firebase/php-jwt 6.x is flagged by PKSA-y2cr-5h3j-g3ys (CVE-2025-45769) and
# crayfish-commons-syn pins ^6.10; ignore until it supports 7.x.
for i in "Homarus" "Houdini" "Hypercube"; do \
  composer config --working-dir=$i --no-interaction audit.ignore PKSA-y2cr-5h3j-g3ys
  composer require --working-dir=$i --no-update --no-interaction -- "discoverygarden/crayfish-commons-syn:${SYN_VERSION}"
  composer install --working-dir=$i --no-dev --no-interaction
  composer remove --working-dir=$i --no-interaction -- "lexik/jwt-authentication-bundle"
done
EOS

USER root

RUN chown -R $WWW_DATA_UID:$WWW_DATA_GID .

#--------------------------------------------------------------
# Add healthcheck
COPY healthcheck.sh /healthcheck.sh
#--------------------------------------------------------------

USER root
# Set ENV var OMP_THREAD_LIMIT=1 to avoid multi-threading
ENV OMP_THREAD_LIMIT=1

CMD ["/usr/sbin/apachectl", "-D", "FOREGROUND"]

# --------------------------------------
# Package manifest: prints every installed package to the build log as
#   DGI-PKG <arch> <type> <name> <version>
# so security checks can read versions from the image build's job log.
# deb lines add the source package and source version, apk lines the origin
# (CVE databases index distro packages by source name); a jar whose file name
# has no version adds Implementation-Version/Bundle-Version from its manifest.
# Keep this as the last step of the final stage.
# --------------------------------------
RUN a=$(uname -m); \
  dpkg-query -W -f='${Package} ${Version} ${source:Package} ${source:Version}\n' | sed "s/^/DGI-PKG $a deb /"; \
  for d in Homarus Houdini Hypercube; do \
    COMPOSER_ALLOW_SUPERUSER=1 composer show -d /opt/www/crayfish/$d --no-interaction 2>/dev/null \
      | awk -v a="$a" -v d="$d" '{print "DGI-PKG", a, "composer", $1, $2, d}'; \
  done; \
  true
