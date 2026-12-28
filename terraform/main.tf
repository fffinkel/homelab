terraform {
  required_version = ">= 1.5"
  required_providers {
    unifi = {
      source  = "ubiquiti-community/unifi"
      version = "0.70.2" # exact: these releases can change how they treat your router
    }
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 5.30"
    }
  }
}

# Reads UNIFI_API, UNIFI_API_KEY and UNIFI_INSECURE from the environment.
provider "unifi" {}

locals {
  cluster = jsondecode(file("${path.module}/../cluster.json"))
  net     = local.cluster.network
}

resource "unifi_network" "pis" {
  name   = local.net.name
  vlan   = local.net.vlan
  subnet = "${local.net.gateway}/${local.net.prefix}"

  # With "auto", UniFi throws away the boot settings below.
  setting_preference = "manual"

  dhcp_server = {
    enabled     = true
    start       = local.net.dhcpStart
    stop        = local.net.dhcpStop
    tftp_server = local.net.gateway
    boot = {
      enabled  = true
      server   = local.net.gateway
      filename = "config.txt" # UniFi wants a name. The Pi 5 ignores it.
    }
  }
}

resource "unifi_client" "node" {
  for_each = { for node in local.cluster.nodes : node.name => node }

  name           = each.key
  mac            = lower(each.value.mac)
  fixed_ip       = each.value.ip
  network_id     = unifi_network.pis.id # joins this network whichever port it is plugged into
  allow_existing = true
}
