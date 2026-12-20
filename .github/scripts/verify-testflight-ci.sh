#!/usr/bin/env bash
# Read-only provenance gate; never access signing secrets.
set -euo pipefail
if [[ "${GITHUB_REPOSITORY:-}" != kaplanmustafa/healthbridge ||
      "${GITHUB_REF:-}" != refs/heads/main ||
      ! "${GITHUB_SHA:-}" =~ ^[0-9a-f]{40}$ ]]; then
  echo "::error::Invalid release context"
  exit 1
fi
for workflow in ios-ci.yml backend-ci.yml; do
  # Query only the two fixed workflows and exact commit. Fail closed on API,
  # schema or result errors. PR/fork/scheduled runs cannot satisfy the gate.
  if ! gh api --method GET "repos/$GITHUB_REPOSITORY/actions/workflows/$workflow/runs" \
      -f branch=main -f head_sha="$GITHUB_SHA" -f status=success -f per_page=100 |
    python3 -c '
import json, os, sys
result=json.load(sys.stdin)
sha=os.environ["GITHUB_SHA"]
repo=os.environ["GITHUB_REPOSITORY"]
ok=any(r.get("head_sha")==sha and r.get("head_branch")=="main"
       and r.get("event") in ("push","workflow_dispatch")
       and r.get("status")=="completed" and r.get("conclusion")=="success"
       and (r.get("head_repository") or {}).get("full_name")==repo
       for r in result["workflow_runs"])
sys.exit(0 if ok else 1)
'; then
    echo "::error::No verified successful $workflow run for this main commit"
    exit 1
  fi
  echo "Verified $workflow for exact main commit"
done
