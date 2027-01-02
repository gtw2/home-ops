# kritika

Reviews pull requests with a model and comments on GitHub as `dc-clanker`. Its
own settings are in `kritika/app/helmrelease.yaml`; what a repository wants from
a review is in that repository's `.kritika.yaml`.

## Models

| Work | Model | If that fails |
| --- | --- | --- |
| Reviews | Muse Glimmer 1.5 on the 3090 | NemoChonk Nano on the Framework |
| Scoring a review | Muse Glimmer 1.5 on the 3090 | NemoChonk Nano on the Framework |
| The first review of gtw2's pull requests here | GPT-6.2 Sol, ChatGPT plan | Muse Glimmer 1.5 |

Each step of a review tries the first model again. While someone streams a game
the 3090 has no model, so those steps run on the Framework, and the review goes
back to the 3090 about 75 seconds after the last stream ends.

Do not set an effort for reviews: the fallback would get it too. On the
Framework a higher effort makes steps several times slower, and reviews then run
into the 90-minute limit.

The Framework serves four sessions of 262144 tokens. Reviews get two of them,
each at about 61 tokens a second, against 84 alone.

## Timeouts

| Setting | Value | Why |
| --- | --- | --- |
| One request to the Framework | 15m | In two weeks, 85 of 6903 requests took longer than the default 5m, and two longer than 10m. LiteLLM gives up at 20m |
| One request to the 3090 | 10m | The slowest step should take about 6m |
| Scoring | 5m | At the default 2m, 5 of 215 reviews got no score. The two models share this time, so the fallback gets 3m, and its longest answer took 158s |
| A whole review | 90m | At 45m, reviews of large pull requests stopped without posting anything |
| The queue alert | 105m | One review can take 95m |

## Scoring

After a review, one more request gives a score from 0 to 5 and a risk. It cannot
remove a finding. A review is approved with a score of 4 or more and a risk of
medium or less. A P1 caps the score at 3, and a P0 at 2. Without a score there is
no approval.

Measured on 12 real requests, asked again:

| Model | Usable answers | Median | Longest |
| --- | --- | --- | --- |
| Glimmer, medium | 32 of 44 | 13s | 30s |
| NemoChonk, low | 12 of 24 | 110s | 158s |
| Flash-Next, low | 24 of 24 | 61s | 116s |

Most of Glimmer's misses are a bug in its engine (bpx03/QEngine#270). NemoChonk
runs out of tokens. Glimmer also scores its own reviews, which is a weaker check:
on one pull request it agreed with two wrong P1s of its own in 5 of 8 answers,
where the other two never did. That is accepted, so that the Framework can run a
coding model.

## The ChatGPT trial

Since January 2027, GPT-6.2 Sol reviews the pull requests that gtw2 opens in this
repository. Before that, 90 of 178 findings on those were withdrawn or dismissed.
Claude helps write nearly all of them, so a model from another company is also a
more independent check. **Keep it if clearly fewer than half are withdrawn after a
month.**

- **Once for each pull request,** when it opens or is marked ready. Later pushes
  get the local model. `@dc-clanker review own-prs` asks for Sol again.
- **Why once:** six reviews in four hours used up the plan's five-hour limit.
- **Renovate's pull requests** stay on the local model, because Claude already
  checks those findings.
- **Private code** stays on the local models: a repository has to ask for the plan
  in its own `.kritika.yaml`.

### Signing in

There is no key. An admin signs in once, and the login is kept in Postgres:

```sh
kubectl -n kritika-system port-forward deploy/kritika 1455:1455
kubectl -n kritika-system exec -it deploy/kritika -c kritika -- \
  /kritika chatgpt login chatgpt
```

Without a login, or once the plan is used up, the fallback takes over and kritika
leaves the plan alone for 15 minutes.

No alert says so: `KritikaModelFallback` is silenced, because every fallback is a
local model and free. If reviews stop using the plan, look here for the reason:

```sh
kubectl -n kritika-system logs deploy/kritika | grep "trying the fallback"
```

## Updating

kritika changes its settings often. Read the changelog before merging an update:

- **Most removed settings stop it from starting.** Some are silently ignored
  instead, so look for every key in the HelmRelease.
- **There is no way back.** Migrations only go forward, and an older version on
  the newer database breaks.
- A new index format makes it rebuild the index of every repository, a few at a
  time.
- `.kritika.yaml` takes only the tools and keys that the running version knows.
