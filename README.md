# homelab

A 5-node **k3s** cluster on **Raspberry Pi 5** boards that **netboot from a UniFi Dream Machine Pro**.

- **UDM Pro**: DHCP + TFTP, using UniFi's built-in dnsmasq plus a small persistent hook in [`udm/`](udm/)
- **Nodes**: Raspberry Pi OS Lite (64-bit) with a network-first EEPROM boot order. The root filesystem is on the microSD card, which is also the fallback if network boot fails.
- **Kubernetes**: k3s with 3 servers on embedded etcd and 2 agents, managed with Ansible

See [docs/architecture.md](docs/architecture.md) for how it fits together.

Everything here is public. The only secret, the k3s join token, lives in a gitignored file.

## Prerequisites

On your workstation (macOS), all tooling comes from the [flox](https://flox.dev) environment in `.flox/`.
That covers ansible, ansible-lint, shellcheck, kubectl, pre-commit and gitleaks:

```sh
flox activate                  # also sets KUBECONFIG=./kubeconfig and installs the pre-commit hook
ssh-keygen -t ed25519          # if you don't already have a key
```

Run every `make` target below from inside `flox activate`.

On the UDM Pro:

1. **Settings → Control Plane → Console → SSH**: enable SSH and set a password.
2. Add a **fixed IP** for each Pi (Client Devices → Pi → Settings → Fixed IP Address) and copy
   the IPs into [`inventory/hosts.yml`](inventory/hosts.yml). Set `udm_host` in
   [`inventory/group_vars/all/main.yml`](inventory/group_vars/all/main.yml).
3. Leave UniFi's own **Network Boot** DHCP option **off**. The hook handles it.

## Bring-up

```sh
make secrets                      # generate k3s join token (gitignored)
ssh-copy-id root@192.168.1.1      # once; the hook persists the key across firmware updates
make udm                          # enable TFTP on the UDM

# For each Pi: flash its card, insert it, power on over ethernet
diskutil list external
make flash HOST=pi1 DISK=disk4    # ...repeat for pi2..pi5

make ping                         # all five reachable?
make bootstrap                    # base OS, publish boot files to UDM, flip EEPROM to netboot, reboot
make k3s                          # install k3s, writes ./kubeconfig

# KUBECONFIG is already set by flox activate
kubectl get nodes -o wide
```

`make bootstrap` prints each node's `boot_mode` after rebooting: **2 = network boot** and 1 = SD fallback.

## Day 2

| Task | Command |
|------|---------|
| OS + kernel upgrade (rolling) | `make upgrade` |
| Bump k3s | edit `k3s_version`, then `make k3s` |
| After a UniFi OS firmware update | `make udm` |
| Watch netboot on the UDM | `ssh root@udm 'journalctl -f \| grep -i tftp'` |

## Layout

```
udm/          hook installed on the UDM Pro (dnsmasq TFTP + boot persistence)
scripts/      flash-sd.sh: flashes Raspberry Pi OS and seeds cloud-init
inventory/    hosts and non-secret vars (secrets.example.yml shows what's secret)
roles/        base, netboot (publish boot files), eeprom (boot order), k3s
playbooks/    bootstrap, k3s, upgrade, site
docs/         architecture notes
```
