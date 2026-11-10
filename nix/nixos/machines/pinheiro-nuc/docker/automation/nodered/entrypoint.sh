#!/bin/bash
set -euo pipefail

# The repo's package.json is the source of truth for installed palette nodes.
# It comes from the read-only Nix store, so replace the file (not write into
# it) and make it writable, or npm can't save during the install below.
rm -f /data/package.json
cp /usr/src/pinheiro-node-red/package.json /data/package.json
chmod 644 /data/package.json
npm install --prefix /data --omit=dev --no-update-notifier --no-fund

cd /usr/src/node-red
exec ./entrypoint.sh "$@"
