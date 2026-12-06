#!/usr/bin/env bash
#
# Collect the lines that the listener workflow wrote: oldest first, each one
# once. They go to ../step0-listener.md, with the time and the run they came
# from. A run that has not finished is left for the next time.
#
# Run it from the root of the clone:   bash step0/listener.sh
# save-payloads.sh runs it too.

# shellcheck disable=SC1091
. step0/env.sh || exit 1

OUT="../step0-listener.md"
touch "$OUT"

gh api "repos/$R/actions/workflows/listener.yml/runs?per_page=100" --paginate \
  --jq '.workflow_runs[] | select(.status=="completed") | "\(.created_at) \(.id) \(.event) \(.head_sha[0:7])"' |
  sort |
  while read -r WHEN RUN EVENT SHA; do
    if grep -q " run $RUN " "$OUT"; then continue; fi
    URL="$(gh api "repos/$R/actions/runs/$RUN/jobs" --jq '.jobs[0].check_run_url // empty' 2>/dev/null)" || true
    LINE=""
    if [ -n "$URL" ]; then
      LINE="$(gh api "$URL/annotations" --jq '.[0].message // empty' 2>/dev/null)" || true
    fi
    echo "- $WHEN run $RUN ($EVENT, ran on $SHA): ${LINE:-no line found}" >>"$OUT"
  done

echo "The listener's lines so far: $(wc -l <"$OUT" | tr -d ' ')"
