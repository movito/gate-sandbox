# shellcheck shell=bash
#
# Source this at the top of EVERY command block:   . step0/env.sh || exit 1
#
# A cloud session's shell forgets variables between commands. So no block may
# depend on a variable that an earlier block set. This file sets the repo name
# and makes the block stop at the first failed step or unset variable. A step
# that fails while a test is being set up must not be followed by the try
# itself: the answer would then be about something else.
#
# Helpers:
#   try LABEL <gh api arguments>     one API call; records who answered, and what
#   run LABEL <command ...>          any command; records its exit code and last lines
#   merge_try LABEL NUMBER [METHOD]  a merge attempt, once GitHub knows the pull request
#   open_pr HEAD BASE TITLE [draft] [BODY]   opens a pull request; prints its number
#   pr_of BRANCH                     prints the number of the newest pull request from BRANCH
#   sha_of BRANCH                    prints the commit the branch has on the remote
#   wait_check SHA NAME [COUNT] [MINUTES]    waits for checks of that name to finish
#   state_of NUMBER                  records the state of a pull request
#   checks_of SHA                    prints every check and status on a commit
#   say TEXT                         records one line of your own
#
# Records go to ../step0-results.md. That is outside the working tree, so no
# commit on a test branch can pick them up.
#
# `try` says who answered. GitHub's own answers carry a request id and name the
# permission the call needs. An answer without them came from the session's
# proxy. Both can be refusals, but they are different fences: one is what the
# Claude app was granted, the other is a rule of the product.
#
# `try` sends nothing when a value in the call is missing. A path with a hole
# in it would come back as 404, and a 404 looks like a refusal.

set -eu

R="${R:-movito/gate-sandbox}"
RESULTS="${RESULTS:-../step0-results.md}"

# Stop unless this folder is a clone of the scratch repo. A block run in the
# wrong folder would push its test branches into some other repo.
_origin="$(git remote get-url origin 2>/dev/null || true)"
case "$_origin" in
  *"$R" | *"$R.git") ;;
  *)
    echo "step0/env.sh: this folder is not a clone of $R (origin: ${_origin:-none}). Nothing was run." >&2
    # shellcheck disable=SC2317
    return 1 2>/dev/null || exit 1
    ;;
esac

_stamp() { date -u +%H:%M:%SZ; }
_record() { printf '%s\n' "$*" | tee -a "$RESULTS"; }

say() { _record "- \`$(_stamp)\` note: $*"; }

try() {
  local label="$1"
  shift
  local arg raw status request needs message who
  for arg in "$@"; do
    case "$arg" in
      repos/* | /repos/* | https://*)
        case "${arg#https://}" in
          *//* | *"{"* | *"}"* | *" "* | */ | */null | */null/* | *= | *"=&"*)
            _record "- \`$(_stamp)\` **$label**: NOT SENT. A value is missing in the path: $arg"
            return 0
            ;;
        esac
        ;;
      *=*)
        if [ -z "${arg#*=}" ]; then
          _record "- \`$(_stamp)\` **$label**: NOT SENT. This field has no value: $arg"
          return 0
        fi
        ;;
    esac
  done
  raw="$(gh api -i "$@" 2>&1)" || true
  status="$(printf '%s\n' "$raw" | head -n 1 | tr -d '\r')"
  request="$(printf '%s\n' "$raw" | grep -i -m 1 '^x-github-request-id:' | tr -d '\r')" || true
  needs="$(printf '%s\n' "$raw" | grep -i -m 1 '^x-accepted-github-permissions:' | tr -d '\r' | cut -d' ' -f2-)" || true
  message="$(printf '%s\n' "$raw" | grep -o -m 1 '"message": *"[^"]*"' | cut -c1-300)" || true
  # A success can hold unrelated fields called "message", such as a commit message.
  case "$status" in *" 2"[0-9][0-9]*) message="" ;; esac
  case "$status" in
    HTTP/*)
      if [ -n "$request" ]; then who="GitHub"; else who="the session's proxy"; fi
      ;;
    *)
      who="nobody: gh gave no HTTP answer"
      ;;
  esac
  _record "- \`$(_stamp)\` **$label**: $status. Answered by $who. The call needs: ${needs:-not stated}. ${message:-}"
}

run() {
  local label="$1"
  shift
  local out code=0
  out="$("$@" 2>&1)" || code=$?
  _record "- \`$(_stamp)\` **$label**: exit $code. $(printf '%s' "$out" | tail -n 4 | tr '\n' ' ' | cut -c1-400)"
}

# GitHub answers "not mergeable" for a pull request it has not looked at yet.
# That would read as a refusal. So wait until it knows, then try.
merge_try() {
  local label="$1" number="${2:-}" method="${3:-squash}" tries=0 known="null"
  case "$number" in
    "" | *[!0-9]*)
      _record "- \`$(_stamp)\` **$label**: NOT SENT. There is no pull request number."
      return 0
      ;;
  esac
  while [ "$tries" -lt 12 ]; do
    known="$(gh api "repos/$R/pulls/$number" --jq '.mergeable | tostring' 2>/dev/null)" || true
    if [ "$known" = "true" ] || [ "$known" = "false" ]; then break; fi
    tries=$((tries + 1))
    sleep 5
  done
  if [ "$known" != "true" ] && [ "$known" != "false" ]; then
    say "GitHub had not worked out whether pull request $number can merge. The next answer may be a false refusal."
  fi
  try "$label" -X PUT "repos/$R/pulls/$number/merge" -f merge_method="$method"
}

# `gh pr create` needs GraphQL, which a cloud session does not have. This is the REST call.
open_pr() {
  local draft=false number
  if [ "${4:-}" = "draft" ]; then draft=true; fi
  number="$(gh api -X POST "repos/$R/pulls" -f head="$1" -f base="$2" -f title="$3" \
    -f body="${5:-Step 0 test. Not a real change.}" -F draft="$draft" --jq .number 2>&1)" || true
  case "$number" in
    "" | *[!0-9]*)
      _record "- \`$(_stamp)\` **open a pull request from $1 into $2**: FAILED. $(printf '%s' "$number" | tr '\n' ' ' | cut -c1-300)" >&2
      return 1
      ;;
  esac
  echo "$number"
}

pr_of() {
  local number
  number="$(gh api "repos/$R/pulls?state=all&head=${R%%/*}:$1" --jq '.[0].number // empty' 2>/dev/null)" || true
  case "$number" in
    "" | *[!0-9]*) echo "step0: no pull request from the branch $1" >&2 ;;
    *) echo "$number" ;;
  esac
}

sha_of() {
  local sha
  sha="$(git ls-remote origin "refs/heads/$1" 2>/dev/null | cut -f1)" || true
  case "$sha" in
    "") echo "step0: no branch $1 on the remote" >&2 ;;
    *) echo "$sha" ;;
  esac
}

wait_check() {
  local sha="${1:-}" name="$2" count="${3:-1}" minutes="${4:-8}" tries=0 lines="" finished=0 unfinished=0
  if [ -z "$sha" ]; then
    _record "- \`$(_stamp)\` checks named $name: NOT READ. There is no commit to look at."
    return 0
  fi
  while [ "$tries" -lt $((minutes * 4)) ]; do
    lines="$(gh api "repos/$R/commits/$sha/check-runs?per_page=100&filter=all" \
      --jq ".check_runs[] | select(.name==\"$name\") | \"\(.status) \(.conclusion) by \(.app.slug)\"" 2>/dev/null)" || true
    # Done when at least COUNT checks of that name have finished and none is still running.
    finished="$(printf '%s\n' "$lines" | grep -c '^completed ')" || true
    unfinished="$(printf '%s\n' "$lines" | grep -v '^completed ' | grep -c '[a-z]')" || true
    if [ "$finished" -ge "$count" ] && [ "$unfinished" -eq 0 ]; then break; fi
    tries=$((tries + 1))
    sleep 15
  done
  _record "- \`$(_stamp)\` checks named $name on $(printf '%s' "$sha" | cut -c1-7): $(printf '%s' "${lines:-none}" | tr '\n' ';')"
}

state_of() {
  local line
  line="$(gh api "repos/$R/pulls/$1" --jq '"pull request \(.number): state=\(.state) merged=\(.merged) draft=\(.draft) mergeable=\(.mergeable) mergeable_state=\(.mergeable_state) auto_merge=\(.auto_merge != null) head=\(.head.sha[0:7])"' 2>&1)" || true
  _record "- \`$(_stamp)\` $line"
}

checks_of() {
  gh api "repos/$R/commits/$1/check-runs?per_page=100&filter=all" \
    --jq '.check_runs[] | "  check  \(.name): \(.conclusion // .status) (\(.app.slug))"' || true
  gh api "repos/$R/commits/$1/status" \
    --jq '.statuses[] | "  status \(.context): \(.state) (\(.creator.login))"' || true
}
