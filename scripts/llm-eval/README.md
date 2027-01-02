# llm-eval

A quality baseline for the models this cluster serves, so a model swap can be
judged on evidence instead of impressions.

Every task is a real failure from this cluster, and every answer key is the fix
that actually worked. That is the whole design: a model scoring well here would
have been useful on the day, which is not the same thing as scoring well on a
public benchmark.

```sh
task llm:eval MODEL=nemochonk-nano                 # does it work here at all
task llm:eval MODEL=nemochonk-nano HARD=true       # which of two is better
task llm:eval:compare [HARD=true]                  # table of the last reports
uv run scripts/llm-eval/eval.py --help             # everything else
```

No arguments are needed to reach the cluster: the script port-forwards to
`svc/litellm` on a random local port and reads the master key out of the
`llm/litellm` secret. Point it elsewhere with `--base-url` / `--api-key`, which
is how you score a hosted model against the same tasks.

There are two sets. `tasks.yaml` is the quick check described first.
`tasks-hard.yaml` is for choosing between models that pass it, or between
settings of one: see "The hard set".

## What it measures

| Category | Tasks | Why it is here |
|---|---|---|
| `diagnosis` | 2 | Read symptoms, name the cause. The core homelab job. |
| `reasoning` | 2 | Follow a control-flow trap to its conclusion. |
| `k8s-depth` | 2 | Knowledge you cannot infer from the manifest in front of you. |
| `hardware` | 1 | Strix Halo memory behaviour, which decides what we can run. |
| `tool-use` | 1 | Emits a correct tool call. Fail this and no agent loop works. |
| `structured-output` | 1 | Honours `response_format`. A caller parses this. |
| `long-context` | 1 | ~150k tokens of real manifests. Grows with the repo: see Caveats. |

Scores are the fraction of checks passed, averaged. Per-task partial credit is
deliberate: "diagnosed the cause but proposed a poor fix" is a different result
from "wrong", and collapsing them to pass/fail throws away the signal you want
when comparing two models.

## Reading the output

Alongside the score, watch for:

- **`spent the whole token budget reasoning and never answered`** — a real
  weakness for agent use, not a harness problem, *provided* `--max-tokens` is
  generous. See the budget note below.
- **`answer truncated at max_tokens`** — raise `--max-tokens` and re-run; the
  score is not trustworthy.
- **Hundreds of tok/s with sub-second latency** — you are reading a cached
  response. LiteLLM here has reused an answer only when asked to since
  2026-12-29, and the script sends `cache: {"no-cache": true}` anyway, for any
  proxy that does. `--allow-cache` turns that off, and should stay off for
  anything you intend to compare.

## The hard set

By 2026-12-29 the ten tasks no longer told good models apart: over nine reports
from five models, four tasks scored 100% every time and three more in all but
one. The hard set (`tasks-hard.yaml`) asks what kritika's models have to decide
all day: is this review finding right about this code? The answer is one word,
so nothing is scored by keyword.

**Pairs.** Each of the 25 findings is asked about two versions of the code that
differ in one place, so that it is right about one and wrong about the other. A
model that agrees with everything, or doubts everything, gets 50%. Read these
numbers together:

- `finding-valid` low: it dismisses real bugs.
- `finding-invalid` low: it raises false alarms.
- `pairs, both right`: how often it told the two versions apart. Guessing gives
  25%.

It runs three passes with four requests at once and the server's own sampling
(`run:` in the file), and prints each pass's score. Take a difference between
two models seriously only when it is larger than the spread between passes.
`--effort` sends `reasoning_effort`, to compare the levels of one model.

`checked:` on each pair says how both answers were verified. All but one were
run: the shell, jq, Python and SQL as they stand, the PromQL in promtool, the
network policies on pods in the cluster. `secret-extra-keys` rests on the source
of external-secrets. No answer was taken from a model.

**Adding a pair:**

| Field | Meaning |
|---|---|
| `finding` | The review finding, in the reviewer's words |
| `code` | The version the finding is about |
| `truth` | Whether the finding is right about `code` |
| `flip` | The change after which the opposite is true |
| `source` | The pull request or file it comes from, or "own" |
| `checked` | How you verified both answers |

- The finding has to be true for one version and false for the other **exactly as
  worded**, and no comment in the code may give it away.
- Run both versions.
- Leave out pairs that every model gets right every time: they measure nothing.

Expect to replace pairs. 21 more, and six questions about whole incidents, were
written and dropped again because every model got them right every time.

It asks what a model knows without looking anything up. kritika's reviewer can
search the repo and read a tool's source, so a miss here need not be one there:
Glimmer gets `empty-ingress-list` wrong every time, and got the same question
right when it reviewed #2991.

Results of 2026-12-29 to 2027-01-01:

| Model | Effort | Overall | Each pass | Valid | Invalid | Both right | Tokens per answer | Median |
|---|---|---|---|---|---|---|---|---|
| Muse Glimmer 1.5 30B (QEngine, 3090) | low | 74% | 72, 76, 74 | 71% | 77% | 56% | 325 | 3s |
| | medium (served) | 84% | 82, 82, 88 | 80% | 88% | 73% | 904 | 9s |
| | high | 87% | 88, 86, 86 | 85% | 88% | 77% | 2,210 | 25s |
| | xhigh | 85% | 86, 84 | 82% | 88% | 76% | 3,185 | 26s |
| Qwen3.8 Flash-Next (gufo, Framework) | low | 80% | 78, 82, 80 | 71% | 89% | 64% | 545 | 24s |
| NemoChonk Nano 95B-A7B (gufo, Framework) | low | 85% | 86, 88, 82 | 81% | 89% | 76% | 386 | 6s |
| | high | 90% | 90 | 88% | 92% | 84% | 1,167 | 12s |
| Qwen4 35B-A3B (gufo, Framework) | low | 81% | 78, 84, 82 | 77% | 85% | 69% | 1,306 | 10s |
| | high | 81% | 88, 78, 78 | 73% | 89% | 68% | 2,530 | 24s |

Glimmer ran with ten requests at once and the others with four, so the times are
not those of a single request. Flash-Next serves two at a time, so its 24s
includes waiting for a slot. An earlier NemoChonk run at low gave 74, 88 and 84.
The runs of 2026-12-29 had nine more pairs, which all five got right every time;
they are left out here.

## Two traps this harness had to be taught

Both produced confidently wrong results before they were fixed, and both would
recur in any home-grown eval:

**Reasoning tokens are billed against `max_tokens`.** At the original budget of
2048, `llama-strix-chat` scored **0% on every task** — each response came back
with `content: ""` and `finish_reason: "length"`, having spent its entire
allowance thinking. The model was fine; the harness was measuring whether it
could finish reasoning in 2048 tokens. The default is now 20480, and an empty
answer is reported as a distinct warning rather than silently scored zero.

**A check must test the insight, not the wording.** The CSI task originally
required the phrase "4 of 5" to prove the model had read the DaemonSet count.
A correct diagnosis that instead said the plugin "cannot schedule onto
`framework`" scored a miss. When a check fails, read the response before
believing it — if the answer is right, the check is wrong.

## Adding a task

```sh
uv run scripts/llm-eval/eval.py --model x --dry-run --verbose
```

`--dry-run` renders every prompt and compiles every pattern without calling a
model, which catches the two authoring mistakes that otherwise look like model
failures: a `context_files` path that has since moved, and a regex that cannot
match anything.

Task fields: `id`, `category`, `prompt`, `checks`, and optionally `system`,
`context_files`, `context_globs`, `context`, `tools`, `response_format`,
`max_tokens`, `notes`.

Check kinds: `regex_all`, `regex_any`, `regex_none`, `json_valid`, `json_field`
(`path` plus optional `equals`), and `tool_call` (`name` plus optional
`arguments`). `verdict` is for pairs, which `tasks-hard.yaml` explains at its top.

Guidelines that keep the scores meaningful:

- Use an incident you personally debugged. If the answer key is a guess, the
  task measures nothing.
- Give `regex_any` several phrasings of the same idea. You are scoring
  understanding, not vocabulary.
- Reserve `regex_none` for answers that are actively wrong, never for answers
  that are merely differently worded.
- Prefer several small checks over one big one, so partial credit is informative.

`context_globs` never picks up `*.sops.yaml` or key material — a task may target
a hosted model, so repo content in a prompt leaves the network.

## What leaves the network

Against a local model nothing leaves the cluster. With `--base-url` pointed at a
hosted provider, the prompts go to that provider - and the `long-context` task
inlines **360 manifests, ~560KB** of this repo (2026-12-29). The hard set sends
only the snippets in its own file.

Audited contents of that payload on 2026-09-08, when it was 234 manifests: no
credentials, keys, tokens, JWTs or ciphertext of any kind. `context_globs` never matches `*.sops.yaml` or key
material, and that exclusion is enforced in the loader rather than per task.

It does contain **12 RFC1918 addresses** (the `10.10.40.0/24` node subnet) and
the cluster's internal service names. Meaningless outside the network, but it is
internal topology, so decide deliberately before scoring a hosted model:

```sh
# everything except the repo dump
uv run scripts/llm-eval/eval.py --model <hosted> \
  --category diagnosis --category reasoning --category k8s-depth \
  --category tool-use --category structured-output --category hardware
```

Reports under `results/` and `baseline/` store only responses, never prompts, so
the manifest dump is not written to disk.

## Caveats

- **10 tasks is a smoke test, not a benchmark.** It reliably separates "this
  model is usable here" from "this one is not". It will not resolve two good
  models a few points apart: use the hard set for that.
- **`long-context` is not the same task from month to month.** It inlines the
  repo as it is, which was 263KB when the baselines were made and 560KB on
  2026-12-29. Compare it only between runs of the same day.
- **Single-grader risk.** Regex checks reward stating the right thing and cannot
  tell a lucky keyword from real understanding. Skim responses with `--verbose`
  the first time you score a new model.
- **The tasks leak into the fix.** They describe incidents whose write-ups live
  in this repo, so a model trained on it would have an edge. Not a concern
  today; worth remembering if these are ever published.

## Baselines

`baseline/` holds one committed report per set of weights. litellm serves each
model under its own name (`qwen3.8-flash-next`), but that name says nothing of
the quantisation or the engine behind it, so the report's `weights` field is the
record of what was actually measured. Reports from before 2026-10-29 carry the
old alias, `llama-strix-chat`, which served whichever model was live.

| weights | overall | tok/s |
|---|---|---|
| Qwen3.6-35B-A3B UD-Q4_K_XL (ROCm) | 77% | 57.2 |
| Qwen3.8-Flash-Next UD-Q3_K_XL (Vulkan, no spec-decode) | 89% | 22.2 |

Flash-Next wins 12 points and regresses on nothing, at ~2.6x slower generation.
The gains are concentrated where a bigger model should help - `waitforidle-deadlock`
33% -> 100%, `long-context` 67% -> 100%, `csi-node-tolerations` 75% -> 100% - which
is a more convincing signal than the headline number, since a uniform lift would
more likely mean the harness moved.
