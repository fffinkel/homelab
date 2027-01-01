# Where the cluster's backups go: an R2 bucket. restic encrypts everything before it is
# uploaded (see k8s/bananamoney/backup.yaml). Its access key is made by hand in the
# Cloudflare dashboard and kept in the Backups item in 1Password, so no secret is in
# the Terraform state. Terraform's Cloudflare token needs "Workers R2 Storage: Edit".
resource "cloudflare_r2_bucket" "backups" {
  account_id    = data.cloudflare_zone.domain.account.id
  name          = "homelab-backups"
  storage_class = "Standard" # the free tier covers only Standard

  lifecycle {
    prevent_destroy = true # it holds the only off-site copies
  }
}
