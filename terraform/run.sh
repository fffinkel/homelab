#!/bin/bash
# Runs terraform with the UniFi and Cloudflare credentials from 1Password.
#   run.sh          init, then apply (shows the plan and asks before changing anything)
#   run.sh plan     init, then any other terraform command
set -euo pipefail

cd "$(dirname "$0")"

read_secret() {
  op read --account my.1password.com "op://Homelab/$1/credential"
}

export UNIFI_API=https://192.168.2.1 # the UDM Pro
export UNIFI_INSECURE=true           # it uses a self-signed certificate
UNIFI_API_KEY=$(read_secret 'UDM Pro Terraform API Key')
CLOUDFLARE_API_TOKEN=$(read_secret Cloudflare)
export UNIFI_API_KEY CLOUDFLARE_API_TOKEN

terraform init -input=false >/dev/null
if [ $# -eq 0 ]; then
  set -- apply
fi
terraform "$@"
