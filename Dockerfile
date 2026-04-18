# syntax=docker/dockerfile:1
#
# Copyright 2026 Nialto Services Ltd
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#   http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#

ARG ALPINE_VERSION=edge
ARG MARIADB_VERSION=
ARG POSTGRESQL_VERSION=

FROM alpine:${ALPINE_VERSION}

ARG MARIADB_VERSION
ARG POSTGRESQL_VERSION

LABEL org.opencontainers.image.description="Scheduled backups of databases and files to restic, rsync, and rclone"
LABEL org.opencontainers.image.licenses="Apache-2.0"
LABEL org.opencontainers.image.source="https://github.com/NialtoServices/docker-backup"

RUN apk upgrade --no-cache
RUN apk add --no-cache curl openssh-client rclone restic rsync tini util-linux zstd

RUN [ -z "${MARIADB_VERSION}" ] || apk add --no-cache "mariadb-client~=${MARIADB_VERSION}"
RUN [ -z "${POSTGRESQL_VERSION}" ] || apk add --no-cache "postgresql${POSTGRESQL_VERSION%.*}-client~=${POSTGRESQL_VERSION}"

RUN \
  mkdir -p /root/.ssh && \
  ln -sf /run/secrets/ssh_config /root/.ssh/config && \
  ln -sf /run/secrets/ssh_known_hosts /root/.ssh/known_hosts

COPY ./bin/backup /usr/local/bin/backup
COPY ./bin/notify-failure /usr/local/bin/notify-failure
COPY ./bin/restic-env /usr/local/bin/restic-env
COPY ./bin/start /usr/local/bin/start

ENTRYPOINT ["/sbin/tini", "--"]

CMD ["/usr/local/bin/start"]
