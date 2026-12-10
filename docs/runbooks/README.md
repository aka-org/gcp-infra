# Runbooks

What to do, step by step, for each operation on the platform. A runbook
lives in the repository whose things it operates:

- **Here** -- the cluster, the Cloudflare zone, tokens, certificates and
  keys, budgets: each Terraform stage's recurring operations.
- **The app's** (`aka-org/pokechamps`, `docs/runbooks/`) -- its jobs, data,
  releases and rollbacks, and the alerts' responses (every alert in
  `pokechamps/prod/shared/alerts.tf` links its runbook there).

One-time setup stays in [`../manual-setup.md`](../manual-setup.md). The
convention and the template (When, Impact, Check, Fix, Verify, Related;
steps as commands or scripts, a script that changes anything dry-run by
default with `--apply`) are the app repository's `docs/runbooks/README.md`.

| Runbook | When |
|---|---|
| [platform-upkeep.md](platform-upkeep.md) | The quarterly look at the Terraform CLI, providers, modules, GKE, the External Secrets chart and the actions; a GKE minor upgrade announced |
| [cloudflare-tokens.md](cloudflare-tokens.md) | A month before Terraform's Cloudflare API tokens expire (around 2027-11-19); an edge plan or apply failing on Cloudflare authentication; a token that may have leaked |

To write when each is next needed, from
`../manual-setup.md`: renewing the Origin certificate, rotating the data
bucket's HMAC key.
