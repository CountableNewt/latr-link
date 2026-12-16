#!/usr/bin/env bash
set -euo pipefail
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
cat >"$temp/npx" <<'MOCK'
#!/usr/bin/env bash
echo "$*" >>"$LOG"
echo '{"deployment":{"url":"https://example.invalid"}}'
MOCK
chmod +x "$temp/npx"
export PATH="$temp:$PATH" LOG="$temp/log" CI=true GITHUB_SHA=abcdef123 GITHUB_RUN_ID=123
export VERCEL_TOKEN=dummy
GITHUB_REF_NAME=dev bash scripts/deploy-vercel.sh
grep -q 'gitCommitSha=abcdef123 --meta gitCommitRef=dev --meta githubRun=123' "$LOG"
for domain in testing.latr.link api.testing.latr.link; do
  grep -Fq "alias set example.invalid $domain " "$LOG"
done
if grep -q -- '--prod' "$LOG"; then exit 1; fi
: >"$LOG"
GITHUB_REF_NAME=main bash scripts/deploy-vercel.sh
grep -q -- '--prod' "$LOG"
test "$(wc -l <"$LOG")" -eq 1
if VERCEL_TOKEN='' bash scripts/deploy-vercel.sh; then exit 1; fi
test "$(wc -l <"$LOG")" -eq 1
