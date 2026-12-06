#!/usr/bin/env bash
#
# Put the saved answers on the branch `payloads` of this repo.
#
# The answers are kept outside the working tree, so that no commit on a test
# branch can pick them up:
#   ../step0-payloads      what capture.py saved
#   ../step0-results.md    what the helpers in env.sh recorded
#   ../step0-listener.md   the lines of the listener workflow
# This script copies them into a fresh clone and pushes the branch `payloads`.
# Run it after every test. It only adds what is new.
#
# Run it from the root of the clone:   bash step0/save-payloads.sh

set -euo pipefail

SOURCE="../step0-payloads"
TREE="../payloads-tree"

bash step0/listener.sh || echo "The listener's lines could not be read this time."

notes=0
for file in ../step0-*.md; do
  if [ -f "$file" ]; then notes=1; fi
done
if [ ! -d "$SOURCE" ] && [ "$notes" = 0 ]; then
  echo "Nothing to save: neither $SOURCE nor ../step0-*.md exists." >&2
  exit 1
fi
URL="$(git remote get-url origin)"

rm -rf "$TREE"
git clone --quiet "$URL" "$TREE"
if git -C "$TREE" ls-remote --exit-code --heads origin payloads >/dev/null 2>&1; then
  git -C "$TREE" switch --quiet payloads
else
  git -C "$TREE" switch --quiet -c payloads origin/main
fi
mkdir -p "$TREE/payloads"
if [ -d "$SOURCE" ]; then cp -R "$SOURCE/." "$TREE/payloads/"; fi
for file in ../step0-*.md; do
  if [ -f "$file" ]; then cp "$file" "$TREE/payloads/"; fi
done
git -C "$TREE" add -A
if git -C "$TREE" diff --cached --quiet; then
  echo "Nothing new to save."
else
  git -C "$TREE" commit --quiet -m "Step 0: what GitHub and the bots reported"
  git -C "$TREE" push --quiet origin payloads
  echo "Saved to the branch payloads."
fi
rm -rf "$TREE"
