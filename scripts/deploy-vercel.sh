#!/usr/bin/env bash
# Deploy the Vercel Services project with the Vercel CLI (GitHub Actions: .github/workflows/ci.yml).
#   main → production; dev → preview aliased to testing.latr.link and api.testing.latr.link;
#   any other branch → unaliased preview (useful for trying this script locally).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

export VERCEL_ORG_ID="${VERCEL_ORG_ID:-team_bkhdFggoSZpUiLHe0aLuShOR}"
export VERCEL_PROJECT_ID="${VERCEL_PROJECT_ID:-prj_7ScjUHcjIQN6L4Kw64ExMba0DyJi}"
export VERCEL_TELEMETRY_DISABLED=1
CLI_VERSION="${VERCEL_CLI_VERSION:-66.6.0}"
DEV_ALIASES=(testing.latr.link api.testing.latr.link)

auth=()
if [ -n "${VERCEL_TOKEN:-}" ]; then
  auth=(--token "$VERCEL_TOKEN")
elif [ "${CI:-}" = true ]; then
  echo "deploy-vercel: VERCEL_TOKEN is not set; add it under GitHub Settings → Secrets and variables → Actions." >&2
  exit 1
fi
vercel() { npx --yes "vercel@$CLI_VERSION" "$@" ${auth[@]+"${auth[@]}"}; }

branch="${GITHUB_REF_NAME:-$(git rev-parse --abbrev-ref HEAD)}"
sha="${GITHUB_SHA:-$(git rev-parse HEAD)}"
deploy=(deploy --yes --archive=tgz
  --meta "gitCommitSha=$sha" --meta "gitCommitRef=$branch"
  --meta "githubRun=${GITHUB_RUN_ID:-local}")

# https://vercel.com/docs/cli/deploy guarantees the deployment URL on stdout.
if [[ "$branch" == main ]]; then
  deploy+=(--prod)
fi
url="$(vercel "${deploy[@]}")"
if [[ ! "$url" =~ ^https://[a-zA-Z0-9.-]+/?$ ]]; then
  echo "deploy-vercel: expected a single HTTPS deployment URL on stdout" >&2
  exit 1
fi
if [[ "$branch" == dev ]]; then
  host="${url#https://}"
  for domain in "${DEV_ALIASES[@]}"; do
    vercel alias set "${host%/}" "$domain"
  done
fi
echo "deploy-vercel: $branch@${sha:0:7} → $url"
