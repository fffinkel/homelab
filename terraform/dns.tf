# Names for apps in the cluster. They point at the Pis' private addresses, so they
# only work at home or over Tailscale. "DNS only": Cloudflare can't proxy them.

# Reads CLOUDFLARE_API_TOKEN from the environment.
provider "cloudflare" {}

data "cloudflare_zone" "domain" {
  filter = { name = "mfinkel.net" }
}

locals {
  # Traefik answers on every node, so each name points at all of them.
  apps = ["argo", "bananamoney", "computer"]
  records = {
    for pair in setproduct(local.apps, local.cluster.nodes) :
    "${pair[0]}-${pair[1].name}" => { name = pair[0], ip = pair[1].ip }
  }
}

resource "cloudflare_dns_record" "app" {
  for_each = local.records

  zone_id = data.cloudflare_zone.domain.id
  name    = "${each.value.name}.mfinkel.net"
  type    = "A"
  content = each.value.ip
  ttl     = 300
  proxied = false
}
