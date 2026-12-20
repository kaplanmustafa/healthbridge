#!/usr/bin/env bash
# Synthetic-only tests with a fake GitHub CLI; no network or credentials.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cat > "$WORK/gh" <<'MOCK'
#!/usr/bin/env python3
import json, os, sys
mode=os.environ["TEST_MODE"]
if mode=="api-error": sys.exit(2)
if mode=="malformed":
    print("broken JSON")
    sys.exit(0)
r=dict(head_sha=os.environ["GITHUB_SHA"],head_branch="main",event="push",
       status="completed",conclusion="success",
       head_repository={"full_name":os.environ["GITHUB_REPOSITORY"]})
backend=any("backend-ci.yml" in arg for arg in sys.argv)
if mode=="manual": r["event"]="workflow_dispatch"
elif mode=="wrong-sha": r["head_sha"]="0"*40
elif mode=="wrong-branch": r["head_branch"]="feature"
elif mode=="pr": r["event"]="pull_request"
elif mode=="fork": r["head_repository"]={"full_name":"other/healthbridge"}
elif mode=="failed": r["conclusion"]="failure"
elif mode=="in-progress": r["status"]="in_progress"
elif mode=="missing-backend" and backend:
    print(json.dumps({"workflow_runs":[]}))
    sys.exit(0)
print(json.dumps({"workflow_runs":[r]}))
MOCK
chmod +x "$WORK/gh"
export PATH="$WORK:$PATH"
export GITHUB_REPOSITORY=kaplanmustafa/healthbridge GITHUB_REF=refs/heads/main
export GITHUB_SHA=1111111111111111111111111111111111111111
for TEST_MODE in success manual; do
  export TEST_MODE
  bash "$ROOT/verify-testflight-ci.sh" >/dev/null
done
for TEST_MODE in wrong-sha wrong-branch pr fork failed in-progress missing-backend api-error malformed; do
  export TEST_MODE
  if bash "$ROOT/verify-testflight-ci.sh" >/dev/null 2>&1; then
    echo "Unexpected pass: $TEST_MODE"; exit 1
  fi
done
export TEST_MODE=success GITHUB_REF=refs/heads/feature
if bash "$ROOT/verify-testflight-ci.sh" >/dev/null 2>&1; then
  echo "Unexpected pass: non-main ref"; exit 1
fi
echo "12 synthetic release-gate cases passed"
