#!/usr/bin/env bash
# Deploy the Vercel Services project with the Vercel CLI (Tangled CI: .tangled/workflows/deploy.yml).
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
  echo "deploy-vercel: VERCEL_TOKEN is not set; add it under Tangled repo Settings → Pipelines → Secrets." >&2
  exit 1
fi
vercel() { npx --yes "vercel@$CLI_VERSION" "$@" ${auth[@]+"${auth[@]}"}; }

branch="${TANGLED_REF_NAME:-$(git rev-parse --abbrev-ref HEAD)}"
sha="${TANGLED_SHA:-$(git rev-parse HEAD)}"
deploy=(deploy --yes --json --archive=tgz
  --meta "gitCommitSha=$sha" --meta "gitCommitRef=$branch"
  --meta "tangledPipeline=${TANGLED_PIPELINE_ID:-local}")

deployment_url() {
  node -e 'let s="";process.stdin.on("data",c=>s+=c).on("end",()=>{const u=JSON.parse(s).deployment?.url;if(!u)process.exit(1);console.log(u)})'
}

case "$branch" in
  main)
    url="$(vercel "${deploy[@]}" --prod | deployment_url)"
    ;;
  dev)
    url="$(vercel "${deploy[@]}" | deployment_url)"
    for domain in "${DEV_ALIASES[@]}"; do
      vercel alias set "${url#https://}" "$domain"
    done
    ;;
  *)
    url="$(vercel "${deploy[@]}" | deployment_url)"
    ;;
esac
echo "deploy-vercel: $branch@${sha:0:7} → $url"
