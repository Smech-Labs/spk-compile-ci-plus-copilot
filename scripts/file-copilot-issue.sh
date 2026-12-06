#!/usr/bin/env bash
# Open (or reuse) an issue describing the build failure and assign it to the
# GitHub Copilot coding agent, which answers with a pull request.  Copilot never
# merges anything: a human reviews the PR (NO_VIBE_CODING.md).
#
# env: GH_TOKEN  a token that may assign Copilot (a user PAT; the workflow's
#                GITHUB_TOKEN cannot).  Set it as the COPILOT_ASSIGN_TOKEN secret.
#      GITHUB_REPOSITORY, GITHUB_RUN_URL, GITHUB_SHA  (set by the workflow)
set -euo pipefail
cd "$(dirname "$0")/.."
REPO="${GITHUB_REPOSITORY:-Smech-Labs/spk-compile-ci-plus-copilot}"
LOG=ci-out/build.log
sig=$(grep -E 'error|Error|FAILED|not found|No such file' "$LOG" | tail -3 | sha256sum | cut -c1-12)
title="Build failure ${sig}: $(grep -E '^(ERROR|Error|error)' "$LOG" | tail -1 | cut -c1-90)"

if gh issue list -R "$REPO" -l ci-failure -s open --search "Build failure ${sig} in:title" --json number -q '.[0].number' | grep -q .; then
  echo "an open issue for signature ${sig} already exists; not filing another"
  exit 0
fi

body=$(cat <<EOF
The CI build of \`spk-compile.py\` failed and could not be fixed automatically.

- Run: ${GITHUB_RUN_URL:-unknown}
- Commit: ${GITHUB_SHA:-unknown}
- Triage: \`$(cat ci-out/triage.json 2>/dev/null)\`
- Automatic dependency fixes already tried: $(cat ci-out/auto-fixes.count 2>/dev/null || echo 0)

### Task for Copilot
Find the root cause in \`spk-compile.py\` (or its patches) and open a pull request
that fixes it. Follow \`.github/copilot-instructions.md\`. Say in the PR what you
built, what you only configured and what you booted (NO_VIBE_CODING.md). Do not
change versions or checksums of upstream sources without saying why.

### Last 150 lines of the log
\`\`\`
$(tail -n 150 "$LOG")
\`\`\`
EOF
)

gh label create ci-failure -R "$REPO" -c B60205 -d "spk-compile CI build failure" 2>/dev/null || true
for assignee in "@copilot" "copilot-swe-agent[bot]"; do
  if gh issue create -R "$REPO" -t "$title" -b "$body" -l ci-failure -a "$assignee" 2>/dev/null; then
    echo "issue filed and assigned to $assignee"
    exit 0
  fi
done
gh issue create -R "$REPO" -t "$title" -b "$body

(Copilot could not be assigned automatically: enable the Copilot coding agent for this repository and assign it.)" -l ci-failure
