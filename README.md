# homelab

Raspberry Pi 5s that load NixOS over the network, run it from RAM, and form a
k3s cluster of control plane nodes and workers.

```
merge to main ─► GitHub Actions tests it, builds one image, publishes a release
                 ─► UDM Pro downloads it (checks every 10 minutes)
                    ─► each Pi runs it from its next reboot
```

| Path | What it is |
| --- | --- |
| `cluster.json` | The network, your SSH keys, and the list of Pis. Everything else reads it. |
| `nix/` | The operating system: `netboot.nix` (boots into RAM), `pi5.nix` (hardware), `node.nix` (k3s and the disk), `argocd.yaml` (installs Argo CD on a new cluster) |
| `k8s/` | Apps: one Argo CD `Application` per file, and an app's own resources in `k8s/NAME/`. No new image or reboot |
| `udm/` | The boot file server for the UDM Pro, and the script that fetches new images |
| `terraform/` | The Pis' network in UniFi |
| `tests/` | Boots a virtual node from a virtual boot server and checks that k3s survives a reboot |

## What is on a Pi's disk

One partition labelled `cluster-state`, which holds etcd, the k3s certificates and
token, the node's SSH host key, and pods' scratch files and logs. It also caches
container images. The operating system is never on it.

There are no secrets in this repo or in the image. The k3s token exists only on the disks.

## Set up the first Pi

You need a computer with `terraform`. A wired connection is safest, because changing
networks can briefly interrupt Wi-Fi.

### 1. Fill in `cluster.json`

- `sshKeys`: your public key, for example the contents of `~/.ssh/id_ed25519.pub`.
  Without one, nobody can log in to the Pi.
- `nodes[0].mac`: the Pi's Ethernet MAC address. UniFi shows it once the Pi has been
  on your network, and `ip link show eth0` shows it on Raspberry Pi OS. Label each Pi
  with its address: one that is not in the list still boots, but does not start k3s.
- `network`: check that VLAN 20 and `192.168.20.0/24` are not already in use at home.

Merge that to `main` and wait for the release to appear.

### 2. Create the network

The UniFi API key is read from 1Password, using its [command-line tool](https://developer.1password.com/docs/cli/get-started/):

```sh
terraform/run.sh plan    # should only add things: one network, one client per Pi, and app names
terraform/run.sh         # apply
```

It reads `UDM Pro Terraform API Key` and `Cloudflare` (see step 8) from the `Homelab`
vault and expects the UDM Pro at `192.168.2.1`. Any other argument is passed to
`terraform`.

The state file stays on your computer and is ignored by git. Commit
`.terraform.lock.hcl`. UniFi now puts each Pi on `pi-cluster` by its MAC address,
whichever port it is plugged into. Give each Pi one cable. A switch that is connected
twice makes a loop, which slows down your whole network.

### 3. Install the boot server on the UDM Pro

Turn on SSH in the UDM Pro's console settings, `ssh root@192.168.2.1`, then:

```sh
df -h /data    # needs about 3 GB free
mkdir -p /data/pi-netboot && cd /data/pi-netboot
curl -fLO https://github.com/fffinkel/homelab/releases/latest/download/udm-server
curl -fLO https://raw.githubusercontent.com/fffinkel/homelab/main/udm/install.sh
curl -fLO https://raw.githubusercontent.com/fffinkel/homelab/main/udm/sync.sh
bash install.sh fffinkel/homelab 192.168.20.1 8069
bash sync.sh
```

If it says another sync is running, the automatic one got there first. Check with
`systemctl status pi-netboot` and `ls current/tftp`.

It listens only on the Pi network's address, and downloads each new release by itself
from then on. That needs this repo to be public.

**After a UniFi firmware update**, run `bash /data/pi-netboot/install.sh` again. The
update removes the services but keeps the files.

### 4. Tell the Pi to boot from the network

Once per Pi, from Raspberry Pi OS on any card:

```sh
sudo apt update && sudo apt full-upgrade -y && sudo rpi-eeprom-update -a && sudo reboot
cat /sys/class/net/eth0/address    # the MAC address for cluster.json
{ sudo rpi-eeprom-config | grep -v '^BOOT_ORDER'; printf '[all]\nBOOT_ORDER=0xf2\n'; } > boot.conf
sudo rpi-eeprom-config --apply boot.conf
sudo reboot
```

`0xf2` means "network only, and keep retrying", so the Pi never starts from its disk.

To undo this, flash the bootloader recovery image from Raspberry Pi Imager to a card.

### 5. Boot it and prepare the disk

Put in the microSD card, power on, and wait a minute or two.

```sh
ssh admin@192.168.20.11
lsblk
# ERASES the card. NVMe drives are /dev/nvme0n1
sudo prepare-disk /dev/mmcblk0 --new-cluster
sudo reboot
```

After the reboot:

```sh
ssh admin@192.168.20.11 sudo k3s kubectl get nodes
```

### 6. Give the cluster its secrets

There are no secrets in this repo. `k8s/external-secrets.yaml` copies them from a 1Password
vault named `Homelab` into the cluster, and checks for changes every hour. Files in `k8s/`
name the item and field they need.

In 1Password, create the `Homelab` vault. Then, under Developer > Service Accounts, create
a service account that can only read that vault. Save its token in your `Private` vault as
an API Credential named `homelab service account`, and give it to the cluster:

```sh
op read -n --account my.1password.com 'op://Private/homelab service account/credential' |
  ssh admin@192.168.20.11 'sudo k3s kubectl create namespace external-secrets --dry-run=client -o yaml |
    sudo k3s kubectl apply -f - &&
    sudo k3s kubectl -n external-secrets create secret generic onepassword-token --from-file=token=/dev/stdin'
```

This is the only secret you make by hand. Check that it works with
`kubectl get clustersecretstore onepassword`, which should say `Valid`.

### 7. Reach the Pi network from anywhere (optional)

`k8s/tailscale/` runs a Tailscale subnet router, so your tailnet can reach
`192.168.20.0/24`.

In the Tailscale admin console, add this to the access controls. It lets the router offer
the Pi network without asking, and lets only admins use it. If your policy still has the
default rule that allows everything, the last part changes nothing until you remove it.

```json
"tagOwners":     { "tag:homelab": ["autogroup:admin"] },
"autoApprovers": { "routes": { "192.168.20.0/24": ["tag:homelab"] } },
"grants": [{ "src": ["autogroup:admin"], "dst": ["192.168.20.0/24"], "ip": ["*"] }]
```

Then, under Settings > Keys, generate an auth key with the tag `tag:homelab`. Save it in
the `Homelab` vault as an API Credential named `Tailscale`. Within an hour, or after
`kubectl -n tailscale annotate externalsecret tailscale-auth force-sync=$(date +%s) --overwrite`,
the router logs in and appears in the admin console as `homelab`. It keeps its login in the
`tailscale-state` secret, so the key is only used once. Tagged devices never need to log
in again.

### 8. HTTPS names for apps

Apps get names like `argo.mfinkel.net`. Terraform creates them in Cloudflare, pointing at
the Pis, so they only work at home or over Tailscale. cert-manager gets their certificates
from Let's Encrypt by proving you own the domain through a DNS record.

Both use one Cloudflare API token. In the Cloudflare dashboard, under My Profile > API
Tokens, create a token with the permissions Zone > DNS > Edit and Zone > Zone > Read, for
the `mfinkel.net` zone only. Save it in the `Homelab` vault as an API Credential named
`Cloudflare`, then run `terraform/run.sh` as in step 2.

## Everyday use

**Change something:** open a pull request, let the tests pass, merge, then reboot the
Pis one at a time. Wait for each to be `Ready` before the next.

**Change an app:** edit or add an Argo CD `Application` in `k8s/` and merge. Argo CD
applies it within about 3 minutes, and undoes changes made by hand. Deleting a file
deletes the app. `k8s/` holds only `Application`s, so each app has its own entry in the
Argo CD UI. Anything that is not a Helm chart, such as an app's own Deployment or secrets,
goes in `k8s/NAME/`, which the app reads as a source. Namespaces and disks that hold data
are marked so Argo CD never deletes them. CI skips changes that only touch `k8s/`, `.claude/` or Markdown files.
In Claude Code, `/new-app` walks through adding one.

The Argo CD UI is at https://argo.mfinkel.net. Log in as `admin`, with the password in
your `Private` vault in 1Password.

On a new cluster, the first password is in a secret. Change it under User Info > Update
Password, then delete the secret, as Argo CD recommends:

```sh
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
kubectl -n argocd delete secret argocd-initial-admin-secret
```

Argo CD manages itself from `k8s/argocd.yaml`. k3s installs it first, from
`nix/argocd.yaml`, on a new cluster. Keep the two in step.

**Give an app a name:** add it to `apps` in `terraform/dns.tf` and run `terraform/run.sh`.
Then give the app an Ingress for `NAME.mfinkel.net` with the annotation
`cert-manager.io/cluster-issuer: letsencrypt`, and it gets an HTTPS certificate.

**Backup storage:** `terraform/backups.tf` makes the `homelab-backups` R2 bucket. For
it, Terraform's Cloudflare token (the `Cloudflare` item) needs **Workers R2 Storage:
Edit** as well as DNS. The bucket's access key is made by hand and kept in the `Backups`
item, so it never lands in the Terraform state.

**BananaMoney:** our finance app, from [its own
repo](https://github.com/fffinkel/bananamoney), at https://bananamoney.mfinkel.net. Its
login password is a Password item named `BananaMoney` in the `Homelab` vault. Capital One
comes from [SimpleFIN](https://bridge.simplefin.org): its access URL is the `SimpleFIN`
item, an API Credential. Santander comes from [Enable Banking](https://enablebanking.com):
the `Enable Banking` item has an `application_id` field and the app's key attached as
`private_key.pem`. New transactions are announced on the `ntfy` topic, with counts only. To
deploy a new version, set the image tag in `k8s/bananamoney/resources.yaml` to that commit.

**Mailbox:** lets apps on the cluster read the homelab Gmail account, from [its
own repo](https://github.com/fffinkel/mailbox), at `http://mailbox.mailbox` inside the
cluster only. The `Mailbox` item in the `Homelab` vault holds `username`, `password` (a
Gmail app password) and a key per app, such as `bananamoney_key`. The senders each app may
read are in `k8s/mailbox/resources.yaml`.

**Computer:** a Linux desktop (Debian, XFCE) in the browser, at https://computer.mfinkel.net,
from linuxserver's [webtop](https://github.com/linuxserver/docker-webtop). Its login is a
Login item named `Computer` in the `Homelab` vault, with `username` and `password`. Anyone
logged in has root in it. It runs on a worker, and its home folder stays on that Pi's disk.
At each start it installs zsh and make, and the first start installs Nix. To get your tools
and dotfiles, run this once in its terminal (the first run takes a while):

```sh
mkdir -p ~/src/github.com/fffinkel && cd ~/src/github.com/fffinkel
git clone https://github.com/fffinkel/nix-config
git clone --recurse-submodules https://github.com/fffinkel/dotfiles
. ~/.nix-profile/etc/profile.d/nix.sh
NIX_CONFIG='experimental-features = nix-command flakes' \
  nix run home-manager/master -- switch -b before-nix --flake ./nix-config#computer
```

Then, in a new terminal, run `make -C ~/src/github.com/fffinkel/dotfiles install`. After a
change to nix-config, run `home-manager switch --flake ~/src/github.com/fffinkel/nix-config#computer`.
Don't sign in to `op`, `gh` or cloud tools there unless you accept that anyone who gets
past its login can read those credentials.

**Backups:** BananaMoney's database is copied each night at 03:30 (Lisbon time),
encrypted with [restic](https://restic.net), and uploaded to a Cloudflare R2 bucket. A
failed backup sends an ntfy notification, and an alert fires if there is no successful
backup for 26 hours (through
[kube-state-metrics](https://github.com/kubernetes/kube-state-metrics)). The R2 key and
the restic password are in the `Backups` item in the `Homelab` vault: without the
password the backups can't be read. How to restore is at the top of
`k8s/bananamoney/backup.yaml`. When deploying a new BananaMoney version, set its image
tag in both files in `k8s/bananamoney/`.

**See metrics:** `kubectl -n monitoring port-forward svc/victoria-metrics-victoria-metrics-single-server 8428`,
then open http://localhost:8428/vmui.

**See alerts:** the rules are in `k8s/alerts.yaml`. To see which ones are firing:
`kubectl -n monitoring port-forward svc/alerts-victoria-metrics-alert-server 8880`,
then open http://localhost:8880.

Alerts go to your phone through [ntfy](https://ntfy.sh), which is free. Install its app
and subscribe to a topic with a long random name on the default server, `ntfy.sh`. Anyone
who knows the name can read it, so keep it out of this repo: save it in the `Homelab`
vault as an API Credential named `ntfy`, with the name as the credential. You get a
notification about 5 minutes after a node goes away, and it changes when the node is back.

**Go back to the previous image:** on the UDM Pro, then reboot the Pi:

```sh
cd /data/pi-netboot && ls -t images && ln -sfn images/ID current
```

**Add a Pi:** add it to `nodes`, merge, run `terraform/run.sh`, and repeat steps 4 and 5.
Give `prepare-disk` the cluster's token, from any control plane node, instead of
`--new-cluster`:

```sh
ssh admin@192.168.20.11 sudo cat /state/k3s-token    # save it in a password manager
sudo prepare-disk /dev/mmcblk0 TOKEN
```

For a worker, which runs apps but no etcd or control plane, add `"worker": true` to its
entry. Give it the same token. A node keeps its role for life: to change it, run
`kubectl delete node` and `prepare-disk` again.

**Replace a card, or move to NVMe:** do one Pi at a time, and only while the other
control plane nodes are `Ready`. It is the same for every Pi:

1. `kubectl delete node NAME`
2. Shut the Pi down, swap the card or drive, and start it.
3. On the Pi, `sudo prepare-disk DISK TOKEN`, then `sudo reboot`. Wait until it is `Ready`.

Files that apps saved on the old disk are lost.

**If it does not boot:** on the UDM Pro, `journalctl -fu pi-netboot` shows each file the
Pi asks for, and an HDMI screen shows the kernel's messages.

- No requests: find the Pi with `ip neigh | grep -i ITS_MAC`. If it is on `br0`, or has an
  address outside the Pi network, run `terraform/run.sh`, then restart the Pi.
- Many timeouts: look for a network loop.
- `store.squashfs` is never requested: Linux failed to start, or has no network.
- It worked, then dropped off the network: it resets its network port after about a minute,
  and restarts after about ten. `/state/watchdog.log` on the Pi says when and why.
- It boots, but is called `nixos` and k3s does not run: its MAC address is not in `cluster.json`.

## Limits

- The Pi network is trusted. Anything on it can read the image, and something posing as
  the boot server could replace it. Keep other devices off it.
- Keep an odd number of control plane nodes. Two are less reliable than one.
- microSD is only for trying this out. etcd writes too much for it.
- If the UDM Pro's boot server is down, running nodes carry on, but a node that reboots
  waits for it.
- Tailscale runs in the cluster, so if the cluster is down you can only reach the Pis from
  home.
