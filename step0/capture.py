#!/usr/bin/env python3
"""Save what GitHub and the review bots report about one pull request, over time.

Usage:
    python3 step0/capture.py OWNER/REPO NUMBER [--every 60] [--for 540] [--out ../step0-payloads]
    python3 step0/capture.py OWNER/REPO NUMBER --once

Each round reads the pull request, its reviews, review comments, issue
comments, check runs, commit statuses and review threads. A file is written
only when its content changed since the round before. Every change adds one
line to timeline.md.

The saved files are GitHub's own answers, unchanged. They become test data for
the gate, so nothing is trimmed or renamed.

The default folder is ../step0-payloads, outside the working tree, so that no
commit on a test branch can pick the files up. step0/save-payloads.sh puts
them on the branch `payloads`.

Read-only. It uses the gh command and makes GET requests only.
"""

import argparse
import hashlib
import json
import pathlib
import subprocess
import sys
import time
from datetime import datetime, timezone


def now():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H-%M-%SZ")


def parse_pages(text):
    """gh --paginate prints one JSON document per page. Join them."""
    decoder = json.JSONDecoder()
    position = 0
    pages = []
    while position < len(text):
        while position < len(text) and text[position].isspace():
            position += 1
        if position >= len(text):
            break
        page, position = decoder.raw_decode(text, position)
        pages.append(page)
    if not pages:
        return None
    if all(isinstance(page, list) for page in pages):
        return [item for page in pages for item in page]
    if all(isinstance(page, dict) for page in pages):
        merged = dict(pages[0])
        for page in pages[1:]:
            for key, value in page.items():
                if isinstance(value, list) and isinstance(merged.get(key), list):
                    merged[key] = merged[key] + value
        return merged
    return pages


def get(path, paginate=True):
    """GET one API path. A failure is returned as data, never raised."""
    command = ["gh", "api", path]
    if paginate:
        command.append("--paginate")
    try:
        done = subprocess.run(command, capture_output=True, text=True, timeout=120)
    except subprocess.TimeoutExpired:
        return {"_error": "timeout", "_path": path}
    if done.returncode != 0:
        message = (done.stderr or done.stdout).strip()
        return {"_error": message[:300], "_path": path}
    try:
        return parse_pages(done.stdout)
    except json.JSONDecodeError as error:
        return {"_error": f"not JSON: {error}", "_path": path}


def failed(data):
    return isinstance(data, dict) and "_error" in data


def describe(name, data):
    """One short line for the timeline. Never raises: an odd answer is still saved."""
    try:
        return _describe(name, data)
    except (AttributeError, KeyError, TypeError) as error:
        return f"saved, but its shape was not the expected one ({type(error).__name__})"


def _login(item):
    return (item.get("user") or {}).get("login") or "nobody"


def _describe(name, data):
    if failed(data):
        return f"could not be read: {data['_error'][:120]}"
    if name == "pull":
        auto = "on" if data.get("auto_merge") else "off"
        return (
            f"state={data.get('state')} draft={data.get('draft')} merged={data.get('merged')} "
            f"mergeable_state={data.get('mergeable_state')} auto_merge={auto} "
            f"head={str(data.get('head', {}).get('sha'))[:7]}"
        )
    if name == "reviews":
        parts = [f"{_login(r)}:{r.get('state')}@{str(r.get('commit_id'))[:7]}" for r in data]
        return f"{len(data)} reviews: " + ", ".join(parts)
    if name == "review_comments":
        authors = sorted({_login(c) for c in data})
        return f"{len(data)} review comments by " + (", ".join(authors) or "nobody")
    if name == "issue_comments":
        authors = sorted({_login(c) for c in data})
        return f"{len(data)} comments by " + (", ".join(authors) or "nobody")
    if name == "check_runs":
        runs = data.get("check_runs", [])
        parts = [
            f"{r['name']}={r.get('conclusion') or r.get('status')}"
            f"({(r.get('app') or {}).get('slug')})"
            for r in runs
        ]
        return f"{len(runs)} check runs: " + ", ".join(parts)
    if name == "statuses":
        parts = [
            f"{s['context']}={s['state']}({(s.get('creator') or {}).get('login')})"
            for s in data.get("statuses", [])
        ]
        return f"combined={data.get('state')}: " + (", ".join(parts) or "no statuses")
    if name == "threads":
        resolved = sum(1 for t in data if t.get("resolved"))
        return f"{len(data)} threads, {resolved} resolved"
    return "changed"


def one_round(repo, number, folder, seen):
    """Read everything once. Return the number of files written."""
    pull = get(f"repos/{repo}/pulls/{number}", paginate=False)
    answers = {"pull": pull}
    if not failed(pull):
        sha = pull["head"]["sha"]
        answers["reviews"] = get(f"repos/{repo}/pulls/{number}/reviews?per_page=100")
        answers["review_comments"] = get(f"repos/{repo}/pulls/{number}/comments?per_page=100")
        answers["issue_comments"] = get(f"repos/{repo}/issues/{number}/comments?per_page=100")
        answers["check_runs"] = get(f"repos/{repo}/commits/{sha}/check-runs?per_page=100")
        answers["statuses"] = get(f"repos/{repo}/commits/{sha}/status?per_page=100")
        # Exists only in a Claude cloud session. Elsewhere it is recorded as unreadable, once.
        answers["threads"] = get(f"repos/{repo}/pulls/{number}/ccr/review_threads", paginate=False)

    stamp = now()
    written = 0
    for name, data in answers.items():
        text = json.dumps(data, indent=2, sort_keys=True)
        digest = hashlib.sha256(text.encode()).hexdigest()
        if seen.get(name) == digest:
            continue
        seen[name] = digest
        target = folder / stamp
        target.mkdir(parents=True, exist_ok=True)
        (target / f"{name}.json").write_text(text + "\n")
        with (folder / "timeline.md").open("a") as timeline:
            timeline.write(f"- `{stamp}` **{name}**: {describe(name, data)}\n")
        written += 1
    return written


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("repo", help="OWNER/REPO")
    parser.add_argument("number", type=int, help="pull request number")
    parser.add_argument("--every", type=int, default=60, help="seconds between rounds")
    parser.add_argument("--for", dest="duration", type=int, default=540, help="seconds to keep going")
    parser.add_argument("--once", action="store_true", help="one round, then stop")
    parser.add_argument("--out", default="../step0-payloads", help="folder to write to")
    args = parser.parse_args()

    folder = pathlib.Path(args.out) / f"pr-{args.number}"
    folder.mkdir(parents=True, exist_ok=True)

    # Start from what the newest saved round holds, so a second run adds only changes.
    seen = {}
    for saved in sorted(folder.glob("*/*.json")):
        seen[saved.stem] = hashlib.sha256(saved.read_text().rstrip("\n").encode()).hexdigest()

    deadline = time.monotonic() + args.duration
    rounds = 0
    while True:
        written = one_round(args.repo, args.number, folder, seen)
        rounds += 1
        print(f"{now()} round {rounds}: {written} file(s) changed", flush=True)
        if args.once or time.monotonic() + args.every > deadline:
            break
        time.sleep(args.every)
    print(f"Saved under {folder}/. The story so far is in {folder}/timeline.md")


if __name__ == "__main__":
    sys.exit(main())
