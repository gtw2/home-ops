#!/usr/bin/env python3
"""Check and commit the fixes that Claude Renovate Triage proposes.

In the triage job, Claude returns the fix for each finding it confirms as
edits: each one replaces text that occurs exactly once in a file of the pull
request. Claude cannot change files itself. This script is the only thing
that turns edits into a commit, and it runs no model.

Everything in the replies is untrusted text: Claude read release notes and
pull request text that anyone can write. This script only compares it,
searches for it and writes it into file contents. It never runs it, uses it
as a path outside the pull request's own files, or builds a filter, a
template or a command line from it. That includes jq: `jq -n env` prints the
environment, so a filter built from this text could copy a token into a file.

  plan    Reads the replies, checks each thread's edits against the head
          Claude read, and writes the planned files and the outcome for each
          thread. It runs with the job's read-only token and no app token.
  commit  Commits each pull request's planned files in one commit on its
          branch, with the triage app's token, and only while the branch is
          still at the head Claude read (expectedHeadOid).

Environment: GH_REPO, WORK (a directory for plan.json and results.json), and
for plan PRS (the find job's output), REPLIES (the directory of
replies-<number>.json), HAS_APP, PUSH_LIMIT and RUN_URL.
"""
import base64
import json
import os
import pathlib
import posixpath
import re
import shutil
import subprocess
import sys
import urllib.parse

# On every commit this script makes. It counts toward PUSH_LIMIT, so a
# person adding it to their own commit only lowers the limit.
TRAILER = "Committed-By: Claude Renovate Triage"
MAX_EDITS = 10
MAX_TEXT = 20000
SOPS = re.compile(r"\.sops\.ya?ml$")
YAML = re.compile(r"\.ya?ml$")

REPO = os.environ["GH_REPO"]
WORK = pathlib.Path(os.environ["WORK"])


def gh(*args, stdin=None, raw=False):
    """Run gh with an argument list, never through a shell."""
    out = subprocess.run(
        ["gh", *args],
        input=stdin.encode() if stdin is not None else None,
        capture_output=True,
        check=True,
    )
    return out.stdout if raw else out.stdout.decode()


def lines(text):
    return [line for line in text.splitlines() if line]


def path_refusal(path, changed):
    """Why an edit to path is refused, or None. Until a path is accepted it
    is Claude's text, so a reason never quotes it."""
    if (
        not path
        or path.startswith("/")
        or "\\" in path
        or posixpath.normpath(path) != path
        or path.split("/")[0] == ".."
    ):
        return "an edit names something that is not a plain file path"
    if path.startswith(".github/"):
        return "an edit changes a file under .github/"
    if SOPS.search(path):
        return "an edit changes a file encrypted with SOPS"
    if path not in changed:
        return "an edit changes a file this pull request does not change"
    return None


def parses(text):
    # The text goes to yq on stdin as data; the expression is fixed.
    return subprocess.run(
        ["yq", "eval", "true", "-"], input=text.encode(), capture_output=True
    ).returncode == 0


def yaml_refusal(path, before, after):
    """Why the edited text of a YAML file is refused, or None. The file is
    parsed before the edit too, so that a yq that fails on everything is not
    taken for a broken edit."""
    if not YAML.search(path):
        return None
    if not parses(before):
        return f"yq could not parse {path} even before the edit"
    if not parses(after):
        return f"{path} would no longer parse as YAML"
    return None


def threads_state(ids):
    """For each thread id: whether only kritika has written in it, and the
    URL of its first comment."""
    query = """
      query($ids: [ID!]!) {
        nodes(ids: $ids) {
          ... on PullRequestReviewThread {
            id isResolved isOutdated
            comments(first: 20) { nodes { author { login } url } }
          }
        }
      }"""
    body = json.dumps({"query": query, "variables": {"ids": ids}})
    nodes = json.loads(gh("api", "graphql", "--input", "-", stdin=body))["data"]["nodes"]
    state = {}
    for node in nodes:
        if not node:
            continue
        comments = node["comments"]["nodes"]
        unanswered = (
            not node["isResolved"]
            and not node["isOutdated"]
            and comments
            and all((c["author"] or {}).get("login") == "dc-clanker" for c in comments)
        )
        state[node["id"]] = (bool(unanswered), comments[0]["url"] if comments else "")
    return state


def plan_pr(pr, wanted, outcome, has_app, push_limit, run_url):
    """Check one pull request's edits, writing each thread's outcome into
    outcome, and return the commit to make, or None. A failed gh call
    raises; plan() catches it, so it costs this pull request alone."""
    number, sha, branch = pr["number"], pr["sha"], pr["branch"]

    def refuse_all(reason):
        for reply in wanted:
            outcome.setdefault(reply["thread"], reason)

    live = json.loads(gh("api", f"repos/{REPO}/pulls/{number}"))
    if (
        live["state"] != "open"
        or live["head"]["sha"] != sha
        or live["head"]["ref"] != branch
        or (live["head"]["repo"] or {}).get("full_name") != REPO
        or not branch.startswith("renovate/")
    ):
        refuse_all("the pull request's head moved, or it closed, during triage")
        return None
    earlier = lines(gh(
        "api", "--paginate", f"repos/{REPO}/pulls/{number}/commits",
        "--jq", f'.[] | select(.commit.message | contains("{TRAILER}")) | .sha',
    ))
    if len(earlier) >= push_limit:
        refuse_all(
            f"this pull request already has {len(earlier)} commit(s) from this "
            f"workflow, the most it makes ({push_limit})"
        )
        return None
    changed = set(lines(gh(
        "api", "--paginate", f"repos/{REPO}/pulls/{number}/files",
        "--jq", '.[] | select(.status != "removed") | .filename',
    )))
    state = threads_state([reply["thread"] for reply in wanted])

    # files: each file as the threads applied so far leave it. heads: as
    # the head has it, fetched once.
    files, heads, applied, links = {}, {}, [], []
    for reply in wanted:
        thread = reply["thread"]
        unanswered, link = state.get(thread, (False, ""))

        def refuse(reason):
            outcome[thread] = reason

        if reply.get("verdict") != "confirmed":
            refuse("only the fix for a confirmed finding is committed")
            continue
        if not unanswered:
            refuse("the thread was answered, resolved or outdated before the commit")
            continue
        edits = reply["edits"]
        if not isinstance(edits, list) or len(edits) > MAX_EDITS:
            refuse(f"its edits are not a list of at most {MAX_EDITS}")
            continue
        scratch, reason = dict(files), None
        for edit in edits:
            path, old, new = (edit.get(k) if isinstance(edit, dict) else None
                              for k in ("path", "old", "new"))
            if not all(isinstance(v, str) for v in (path, old, new)):
                reason = "an edit is malformed"
                break
            reason = path_refusal(path, changed)
            if reason:
                break
            if not old or old == new or max(len(old), len(new)) > MAX_TEXT:
                reason = f"an edit to {path} is empty, changes nothing or is too long"
                break
            if path not in scratch and path in heads:
                scratch[path] = heads[path]
            if path not in scratch:
                raw = gh(
                    "api", "-H", "Accept: application/vnd.github.raw+json",
                    f"repos/{REPO}/contents/{urllib.parse.quote(path)}?ref={sha}",
                    raw=True,
                )
                try:
                    scratch[path] = heads[path] = raw.decode("utf-8")
                except UnicodeDecodeError:
                    reason = f"{path} is not UTF-8 text"
                    break
            count = scratch[path].count(old)
            if count != 1:
                reason = f"the text an edit replaces occurs {count} times in {path}, not once"
                break
            scratch[path] = scratch[path].replace(old, new, 1)
        if not reason:
            for path in {e["path"] for e in edits}:
                reason = yaml_refusal(path, files.get(path, heads[path]), scratch[path])
                if reason:
                    break
        if reason:
            refuse(f"{reason}, so none of its edits were applied")
            continue
        files = scratch
        applied.append(thread)
        links.append(link)

    if not applied:
        return None
    if not has_app:
        for thread in applied:
            outcome[thread] = ("the triage app's secrets (CLAUDE_TRIAGE_APP_ID and "
                               "CLAUDE_TRIAGE_APP_PRIVATE_KEY) are not set")
        return None
    for thread in applied:
        outcome[thread] = "planned"
    n = len(applied)
    return {
        "number": number,
        "branch": branch,
        "sha": sha,
        "headline": f"fix(triage): apply the fix for kritika's finding{'s' if n > 1 else ''}",
        "body": "\n".join([
            f"Claude Renovate Triage confirmed {'these findings' if n > 1 else 'this finding'} "
            "and committed the edits from its reply after checking them:",
            "",
            *[f"- {link}" for link in links],
            "",
            f"Triage-Run: {run_url}",
            TRAILER,
        ]),
        "threads": applied,
        "files": [
            {"path": p, "contents": base64.b64encode(t.encode()).decode()}
            for p, t in sorted(files.items())
        ],
    }


def plan():
    prs = json.loads(os.environ["PRS"])
    replies_dir = pathlib.Path(os.environ["REPLIES"])
    has_app = os.environ.get("HAS_APP") == "true"
    push_limit = int(os.environ.get("PUSH_LIMIT", "1"))
    run_url = os.environ["RUN_URL"]
    planned, results = [], {}

    for pr in prs:
        number = pr["number"]
        found = set(pr["threads"])
        file = replies_dir / f"replies-{number}.json"
        if not file.is_file():
            continue
        try:
            replies = json.loads(file.read_text())["replies"]
        except (ValueError, KeyError, TypeError):
            continue
        # One entry per thread the find job returned, as publish takes them.
        wanted, seen = [], set()
        for reply in replies if isinstance(replies, list) else []:
            if not isinstance(reply, dict) or reply.get("thread") not in found:
                continue
            if reply["thread"] in seen:
                continue
            seen.add(reply["thread"])
            if reply.get("edits"):
                wanted.append(reply)
        if not wanted:
            continue
        outcome = {}
        results[str(number)] = {"commit": None, "threads": outcome}
        try:
            entry = plan_pr(pr, wanted, outcome, has_app, push_limit, run_url)
        except (subprocess.CalledProcessError, ValueError, KeyError, TypeError) as err:
            # Only the error's type: its text can quote an edit's path, which
            # is Claude's text until it is checked.
            kind = type(err).__name__
            print(f"::warning::#{number}: planning stopped on {kind}, so nothing is committed to it")
            for reply in wanted:
                if outcome.get(reply["thread"]) in (None, "planned"):
                    outcome[reply["thread"]] = f"planning stopped on an error ({kind})"
            continue
        if entry:
            planned.append(entry)

    (WORK / "plan.json").write_text(json.dumps(planned))
    (WORK / "results.json").write_text(json.dumps(results))
    for number, result in results.items():
        for thread, reason in result["threads"].items():
            print(f"#{number} {thread}: {reason}")


def commit():
    planned = json.loads((WORK / "plan.json").read_text())
    results = json.loads((WORK / "results.json").read_text())
    token = os.environ["GH_TOKEN"]
    mutation = """
      mutation($input: CreateCommitOnBranchInput!) {
        createCommitOnBranch(input: $input) { commit { oid url } }
      }"""
    for entry in planned:
        result = results[str(entry["number"])]
        # The plan was written by a step that never held this token, so no
        # file can contain it. Checked anyway, before anything is sent.
        if any(token in base64.b64decode(f["contents"]).decode() for f in entry["files"]):
            reason = "the planned files contain the app's token"
        else:
            body = json.dumps({"query": mutation, "variables": {"input": {
                "branch": {"repositoryNameWithOwner": REPO, "branchName": entry["branch"]},
                "expectedHeadOid": entry["sha"],
                "message": {"headline": entry["headline"], "body": entry["body"]},
                "fileChanges": {"additions": entry["files"]},
            }}})
            try:
                made = json.loads(gh("api", "graphql", "--input", "-", stdin=body))
                result["commit"] = made["data"]["createCommitOnBranch"]["commit"]
                reason = "committed"
            except (subprocess.CalledProcessError, KeyError, TypeError, ValueError) as err:
                detail = getattr(err, "stderr", b"") or b""
                detail = detail.decode(errors="replace").strip().splitlines()
                reason = "the commit failed" + (f": {detail[0][:200]}" if detail else "")
        for thread in entry["threads"]:
            result["threads"][thread] = reason
        print(f"#{entry['number']}: {reason}"
              + (f" {result['commit']['oid']}" if result["commit"] else ""))
    (WORK / "results.json").write_text(json.dumps(results))


if __name__ == "__main__":
    if not shutil.which("gh") or not shutil.which("yq"):
        sys.exit("gh and yq must be on PATH")
    commands = {"plan": plan, "commit": commit}
    command = commands.get(sys.argv[1] if len(sys.argv) > 1 else "")
    if command is None:
        sys.exit(f"usage: {sys.argv[0]} {{{'|'.join(commands)}}}")
    command()
