# Workflows

| Workflow | What it does |
| --- | --- |
| `image-pull.yaml` | Checks Flux variables, then pulls a pull request's new images onto the nodes |
| `renovate.yaml` | Runs Renovate |
| `claude-renovate-triage.yaml` | Answers kritika's findings on Renovate pull requests |
| `claude-renovate-triage-relay.yaml` | Starts the triage as soon as kritika is done |
| `labeler.yaml`, `label-sync.yaml` | Labels |
| `towonel-ports.yaml` | Checks that every tunnelled game port is published on the VPS |

**Tokens.** `banjo-bot` can push to main and has administration rights, and an
app token gets everything its app may do unless a workflow asks for less. So
every workflow names the permissions it needs.

**A new label** goes into `.github/labels.yaml` together with its rule. The
Labeler check fails on that one pull request until `label-sync` has made the
label. A label that exists only on GitHub is deleted every night.

## Claude Renovate Triage

kritika reviews Renovate's pull requests on a local model, and some of its
findings are wrong or out of date. Claude checks each one against the code and
the upstream releases, and answers in its thread: confirmed, wrong, or something
for a person. If the fix lies fully in the pull request's own files, a commit
with the fix is added.

It runs on the Claude subscription (`CLAUDE_CODE_OAUTH_TOKEN`). To stop it, run
`gh workflow disable claude-renovate-triage.yaml`. Disabling only the relay
leaves the schedule, which GitHub often skips.

### Four jobs

Claude reads text that anyone can write, so it never holds a token that can
write.

| Job | Runs a model | Can write |
| --- | --- | --- |
| Find | no | its own status on the pull request |
| Triage | yes | nothing: its answer leaves as data |
| Commit | no | to the pull request's branch, with the triage app |
| Publish | no | replies, in the threads that Find listed |

The triage app is a GitHub App of its own, with only Contents read and write on
this repository. It is not in Main Protection's bypass list, so it cannot push to
main, and GitHub refuses its changes to `.github/workflows`. Without
`CLAUDE_TRIAGE_APP_ID` and `CLAUDE_TRIAGE_APP_PRIVATE_KEY` nothing is committed,
and each reply says so.

### What it answers

- **Pull requests:** open, from Renovate, not a draft, not merged by Renovate
  itself, and with kritika's review finished. At most three in one run.
- **Threads:** unresolved, not outdated, and with nobody's answer yet. Each gets
  one reply at most.
- **Once for each head.** Find sets the "Claude Triage" status before Claude
  starts, so a run that fails waits for the next push.
- **Limits:** 8 runs in 24 hours, 3 of them for one pull request. Each stops at
  100 turns or $5, counted at API prices. One commit for each pull request.

Started by hand for one pull request, it skips only "once for each head" and the
limits in 24 hours. Everything else here still applies.

### What Claude may do

`dontAsk` refuses every tool that is not in the list.

- **No `jq`:** it can print the environment and read any file.
- **`/proc` is denied to Read,** because Claude's own file tools run in the
  process that holds the subscription's token.
- **`crane`** only with the commands that read a registry.
- `git log` and `git show` can write a file. That is fine: the protection is the
  read-only token, not the list.

### What gets committed

Commit applies an edit only if all of this is true:

- The reply confirms the finding, and the thread is still kritika's alone.
- The pull request is open, at the head Claude read, with no commit from this
  workflow yet.
- The pull request already changes that file. It is not under `.github/` and not
  a SOPS file.
- The text to replace occurs exactly once, and a YAML file still parses after it.

### What gets posted

- A reply goes only to a thread that Find listed, and only while the head is the
  one Claude read, or the workflow's own commit on top of it.
- **"Wrong" and "outdated" are posted as gtw2,** with a token for this
  repository's pull requests only. kritika ignores bots, so nothing else ends a
  finding. This dismisses it without anyone reading it first. That is accepted,
  because gtw2 merges every pull request this workflow answers.
- **"Confirmed" and "needs a person"** are posted as `github-actions[bot]`, and
  are left for gtw2.
- An `@dc-clanker` in a reply loses its `@`, or it would be a command to kritika.
- Without `CLAUDE_TRIAGE_REPLY_TOKEN` every reply comes from the bot, with a
  warning. If the token has expired, the status says "Replied to N of M".
