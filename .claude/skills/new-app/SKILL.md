---
name: new-app
description: Add an app to the homelab k3s cluster through Argo CD. Use when the user wants to install, deploy, or stand up an app (a Helm chart or a container image) on the cluster.
---

# Add an app to the cluster

Argo CD applies every file in `k8s/` from `main` within about 3 minutes. Each file there
is only an `Application`, `k8s/NAME.yaml`, so every app has its own entry in the Argo CD
UI. Never put anything else directly in `k8s/`. An app's own resources go in
`k8s/NAME/`, which its Application reads. Deleting the Application deletes the app.

## 1. Ask

Get these from the user if they did not say:

- What the app is, and whether it should have a web address (`NAME.mfinkel.net`).
- Whether it needs a secret (password, API key) or data that must survive restarts.

## 2. Pick the source

- **Helm chart (preferred)**: use the project's own chart, or a widely used community
  one. Pin `targetRevision` to the latest release. Read its values with
  `nix run nixpkgs#kubernetes-helm -- show values REPO/CHART --repo URL --version X`
  (helm is not installed; this runs it through Nix).
- **Image only**: write plain manifests (Deployment, Service, and so on) in the same
  in `k8s/NAME/resources.yaml`, with an Application pointing at that folder, like
  `k8s/tailscale.yaml`. Pin the image to a version tag, never `latest`.
- **Our own code**: its own public repo whose CI builds `ghcr.io/fffinkel/NAME:COMMIT`
  on an ARM runner. Copy `fffinkel/bananamoney` (`.github/workflows/image.yaml`,
  `Dockerfile`) and `k8s/bananamoney/`. Deploy by setting the image tag to a commit
  whose build passed. New GHCR images can start private: check that it pulls without
  a login.

Check that the image has a `linux/arm64` build. The Pis can run nothing else:

```sh
docker manifest inspect IMAGE:TAG | grep arm64   # or: nix run nixpkgs#crane -- manifest IMAGE:TAG
```

## 3. Write `k8s/NAME.yaml`

Copy `k8s/victoria-metrics.yaml` for a chart. Keep its finalizer, `automated` prune and
selfHeal, and `CreateNamespace=true`. Namespace is the app's name. If a chart app
also needs its own resources (a secret, say), put them in `k8s/NAME/` and make that a
second entry under `sources:`, like `k8s/cert-manager.yaml`.

- **Resources**: set memory requests and limits. The Pis have little memory.
- **Web address**: an Ingress with class `traefik`, host `NAME.mfinkel.net`, TLS
  secret `NAME-tls`, and annotation `cert-manager.io/cluster-issuer: letsencrypt`.
  Most charts take this under `ingress:` in their values. See `server.ingress` in
  `k8s/argocd.yaml`.
- **Secrets**: an `ExternalSecret` from the `onepassword` ClusterSecretStore, with the
  `SkipDryRunOnMissingResource=true` annotation. Copy `tailscale-auth` in
  `k8s/tailscale/resources.yaml`. Never put a secret in the repo: it is public.
- **Storage**: a PersistentVolumeClaim uses k3s's `local-path`, which keeps the data
  on one Pi's disk and ties the pod to that Pi. Say so to the user. Annotate the PVC
  and the Namespace with `argocd.argoproj.io/sync-options: Prune=false,Delete=false`,
  so Argo CD never deletes the data, as in `k8s/bananamoney/resources.yaml`.
- **Read-only filesystem**: with `readOnlyRootFilesystem: true`, mount an `emptyDir` at
  `/tmp`. SQLite and many other programs need it for temporary files, and fail
  without it only on some operations (a migration, a big sort), not at first start.
- Comment anything a reader would not understand from the file alone.

## 4. Things only the user can do

Tell the user, and wait for them:

- **Secret**: name the item to create in the `Homelab` 1Password vault (case
  matters), its type (API Credential), and the field. `remoteRef.key` is `ITEM/FIELD`.
- **Web address**: add the name to `apps` in `terraform/dns.tf`. Ask before running
  `terraform/run.sh`, which reads the credentials from 1Password. The name only works at home or over Tailscale.

## 5. Ship

Update the README if the app changes how the user does something. Commit with a short
imperative message. Ask before pushing to `main`, and `git pull --rebase` first:
other sessions push too.

A pod reads its secrets only when it starts. When you add a key to an app's secret,
push that first and wait until the secret has the key, then push the new image.
Otherwise the new pod can start without it.

An app with one copy and `strategy: Recreate` (anything on SQLite) is down from when
the old pod stops until the new one is ready. After a deploy that changes its
database, watch the new pod's first start and logs, and be ready to roll the image
tag back.

## 6. Check it

Local `kubectl` points at work clusters. Use the Pis:

```sh
ssh -i ~/.ssh/homelab -o IdentitiesOnly=yes admin@192.168.20.11 \
  sudo k3s kubectl -n argocd get application NAME
```

Quote the remote command when it has spaces or braces (`jsonpath`), or the Pi's shell
splits it. Wait for `Synced` and `Healthy`, then check the pods in the app's namespace. If it has
a web address, `curl -sI https://NAME.mfinkel.net` once the certificate is issued
(`kubectl -n NAME get certificate`; it takes a minute or two). Report what you saw.
