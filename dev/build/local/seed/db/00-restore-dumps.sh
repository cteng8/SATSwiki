#!/usr/bin/env bash
# Restores every custom-format snapshot (`pg_dump -Fc`, *.dump) in this folder into the local test
# database. The postgres image runs this once, when its data volume is empty; plain *.sql and *.sql.gz
# files placed here are run by the image itself, without this script.
#
# Ownership and grants are dropped, so a snapshot taken with another role restores as the local `wiki`
# role. The wiki migrates the restored database forward on its next start.
set -euo pipefail

shopt -s nullglob
for dump in /docker-entrypoint-initdb.d/*.dump; do
  echo "Restoring $(basename "$dump")..."
  pg_restore --no-owner --no-privileges --exit-on-error \
    -U "$POSTGRES_USER" -d "$POSTGRES_DB" "$dump"
done
