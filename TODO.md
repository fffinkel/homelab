# To do

- Test a BananaMoney restore: on a laptop, restore the latest backup from R2 and open the
  database. Steps 1 to 3 at the top of `k8s/bananamoney/backup.yaml`; needs
  `brew install restic`.
- Check that a failed backup sends an ntfy notification.
- BananaMoney: store an exchange rate, and let all accounts' data be shown in either
  dollars or euros.
- BananaMoney: a fixed costs page.
- BananaMoney: a "balance the checkbook" page.
