#!/bin/bash
# Puts site/public online: https://tpt-granular.codyh.xyz (Cloudflare Pages project tpt-granular). Only pushed main goes up.
# Needs CLOUDFLARE_API_TOKEN and CLOUDFLARE_ACCOUNT_ID in the environment.
set -euo pipefail
cd "$(dirname "$0")"
git fetch -q origin main
[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || { echo "This copy isn't at origin/main: push or pull first."; exit 1; }
[ -z "$(git status --porcelain -- .)" ] || { echo "There are changes in site/ that aren't committed."; exit 1; }
npx --yes wrangler@4.84.1 pages deploy public --project-name tpt-granular --branch main --commit-hash "$(git rev-parse HEAD)" --commit-message "$(git log -1 --format=%s)"
