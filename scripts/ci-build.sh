#!/usr/bin/env bash
# Run spk-compile.py; on a build failure, classify it.  A missing dependency is
# fetched from upstream and added to the local spk-compile.py, then the build is
# retried.  Anything else is handed to GitHub Copilot as an issue.
#
# env: PROFILE (default smechos-plasma-live)   ISO_TYPE (default live, "" = none)
#      MAX_AUTO_FIXES (default 3)              GITHUB_RUN_URL (set by the workflow)
set -uo pipefail
cd "$(dirname "$0")/.."
PROFILE="${PROFILE:-smechos-plasma-live}"
ISO_TYPE="${ISO_TYPE-live}"
MAX_AUTO_FIXES="${MAX_AUTO_FIXES:-3}"
mkdir -p ci-out
: > ci-out/auto-deps.json
fixes=0

run_build() {
  python3 spk-compile.py "$PROFILE" 2>&1 | tee ci-out/build.log
  local rc=${PIPESTATUS[0]}
  if [ "$rc" -eq 0 ] && [ -n "$ISO_TYPE" ]; then
    python3 spk-compile.py "$PROFILE" --iso "$ISO_TYPE" 2>&1 | tee -a ci-out/build.log
    rc=${PIPESTATUS[0]}
  fi
  return "$rc"
}

while true; do
  if run_build; then
    echo "build OK after $fixes automatic dependency fix(es)"
    echo "$fixes" > ci-out/auto-fixes.count
    exit 0
  fi
  python3 scripts/triage.py ci-out/build.log > ci-out/triage.json
  kind=$(python3 -c 'import json;print(json.load(open("ci-out/triage.json"))["kind"])')
  echo "triage: $(cat ci-out/triage.json)"
  if [ "$kind" = "missing-dep" ] && [ "$fixes" -lt "$MAX_AUTO_FIXES" ]; then
    deps=$(python3 -c 'import json;print(" ".join(json.load(open("ci-out/triage.json"))["deps"]))')
    # shellcheck disable=SC2086
    if added=$(python3 scripts/auto_deps.py spk-compile.py $deps); then
      echo "$added" >> ci-out/auto-deps.json
      fixes=$((fixes + 1))
      echo "added upstream dependency, retrying ($fixes/$MAX_AUTO_FIXES): $added"
      continue
    fi
  fi
  echo "not fixable automatically; handing the failure to Copilot"
  echo "$fixes" > ci-out/auto-fixes.count
  bash scripts/file-copilot-issue.sh || echo "could not file the Copilot issue"
  exit 1
done
