---
name: checking-a-rollout
description: Use after a pull request was merged to check that it arrived in the cluster and works, or when a merged change does not seem to have any effect, a Kustomization or HelmRelease is not ready, or an app still runs the old version or old secret. Has a read-only script for one app and the known traps.
---

# Checking a rollout

A merge to `main` reaches the cluster within minutes. "Merged" is not "works":
check these in order, and stop at the first that is not right.

Checking only reads. Steps that change something are marked, and need the user's
yes first.

Never read a Secret, not even its keys: you do not need one to check a rollout.

## 1. What to check

```sh
gh pr view <number> --json mergeCommit,files --jq '.mergeCommit.oid, .files[].path'
```

Every `kubernetes/apps/<namespace>/<app>/` in the list is an app to check. A file
in `kubernetes/components/` changes every app that uses it: `git grep` for its
name in the `ks.yaml` files.

Nothing in the cluster changes for `talos/` (the user applies that by hand) or
`docker/sentinel/` (the VPS fetches it once an hour).

## 2. Did it arrive?

```sh
.agents/skills/checking-a-rollout/scripts/rollout.sh <namespace> <app> <merge commit>
```

- **Flux source or Kustomization `NOT at the commit`:** usually too early. Wait two
  minutes and run it again. A commit that was merged after yours counts as not at
  yours too: leave the last argument out to compare with the newest.
- **`Ready=False`:** the message says why. Fix it in the repository, not in the
  cluster.
- **HelmRelease `Ready=True` but the last revision is a rollback:** the new version
  failed and the old one is back. The reason is in
  `kubectl -n <namespace> describe helmrelease <app>`.
- **Pods:** the image is the new one, `ready=true`, and the start time is after the
  merge if the pod should have changed.

One Kustomization can hold several apps, and an app can have several
Kustomizations. Their names are in its `ks.yaml`.

## 3. Does it work?

- Read the log since the start: `kubectl -n <namespace> logs deploy/<app> --tail=100`
- Try what the change was for: open the page, run the query, look at the metric. This
  reaches a page inside the cluster, without a login or the domain:
  `kubectl get --raw /api/v1/namespaces/<namespace>/services/<service>:<port>/proxy/<path>`
  If the answer is `Forbidden`, you have the read-only login: ask the user to open the
  page, and never look for another login.
- Run `.agents/skills/cluster-status/scripts/status.sh` for anything that broke
  beside it.

Say what you tried and what you saw. If you could not try it, say that.

## Traps

- **A Secret changed, the app did not.** Pods read a Secret only when they start.
  Reloader restarts them, but not always when Helm runs in the same minute.
  Compare the pods' start time with the change. Restarting is a change:
  `kubectl -n <namespace> rollout restart deploy/<app>`.
- **`variable not set (strict mode)`.** Flux fills in every `${...}`, in scripts
  too. Put `kustomize.toolkit.fluxcd.io/substitute: disabled` in the annotations of
  that one object. A local `flux build` does not show this error: it leaves the
  value empty.
- **A resource moved from one app to another.** The new owner has to apply before
  the old one goes, or the resource is deleted for a moment and the old
  Kustomization hangs for 5 minutes. It then goes away by itself.
- **A database cluster restarts.** It is done at `Cluster in healthy state`, not
  before: `kubectl get clusters.postgresql.cnpg.io -A`.
- **Konflate shows a whole app as removed**, or a chart source as not ready "also on
  the base branch", although the change did not touch it. That is Konflate. Compare
  with `git diff`.

To hurry Flux up (a change, but only to the timing):
`flux -n <namespace> reconcile kustomization <app> --with-source`
