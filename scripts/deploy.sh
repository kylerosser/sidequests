#!/usr/bin/env bash
# Deploys the current checkout on the droplet: installs server deps, puts the
# client build in place, and reloads the API under PM2.
#
# The GitHub Actions workflow (.github/workflows/deploy.yml) builds the client in
# CI, copies it over as a tarball, moves the clone to origin/main, then runs this.
# Run by hand without CLIENT_TARBALL and it builds the client on the droplet
# instead (slow, and needs swap on a 1 GB droplet).
#
# Config (env vars, all optional):
#   APP_DIR         repo clone on the droplet         (default: dir above this script)
#   PM2_APP         PM2 process name for the API      (default: sidequests-server)
#   CLIENT_TARBALL  .tgz of a prebuilt client/dist    (default: build here)
set -euo pipefail

APP_DIR="${APP_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
PM2_APP="${PM2_APP:-sidequests-server}"
CLIENT_TARBALL="${CLIENT_TARBALL:-}"

# Non-interactive SSH shells don't load nvm; load it if Node was installed that way.
export NVM_DIR="${NVM_DIR:-$HOME/.nvm}"
# shellcheck disable=SC1091
[ -s "$NVM_DIR/nvm.sh" ] && . "$NVM_DIR/nvm.sh"

cd "$APP_DIR"
echo "==> Deploying $(git rev-parse --short HEAD) in $APP_DIR"

# Fail early rather than starting a second copy of the API on the same port.
if ! pm2 describe "$PM2_APP" >/dev/null 2>&1; then
  echo "PM2 process '$PM2_APP' not found. Running processes:" >&2
  pm2 ls >&2
  exit 1
fi

# `npm install`, not `npm ci`: ci deletes node_modules first, so a failed install
# would leave the running API unable to restart. Dev deps are needed: the server
# runs through tsx. shared/ is imported by both server and client via @shared.
echo "==> Installing shared + server dependencies"
(cd shared && npm install --no-audit --no-fund)
(cd server && npm install --no-audit --no-fund)

echo "==> Updating client"
(
  cd client
  rm -rf dist.new
  if [ -n "$CLIENT_TARBALL" ]; then
    mkdir dist.new
    tar -xzf "$CLIENT_TARBALL" -C dist.new
    rm -f "$CLIENT_TARBALL"
  else
    npm install --no-audit --no-fund
    npm run build -- --outDir dist.new --emptyOutDir
  fi
  [ -f dist.new/index.html ] || { echo "Client build has no index.html" >&2; exit 1; }
  # Swap in one step so Caddy never serves a half-written dist/.
  rm -rf dist.old
  [ -d dist ] && mv dist dist.old
  mv dist.new dist
  rm -rf dist.old
)

echo "==> Reloading API ($PM2_APP)"
pm2 reload "$PM2_APP" --update-env
pm2 save

echo "==> Deploy complete"
