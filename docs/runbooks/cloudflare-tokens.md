# Rotate the Cloudflare API tokens

Terraform reaches the Cloudflare zone (`pokechamps/prod/edge`) with two
account API tokens, each a GitHub Actions secret named
`CLOUDFLARE_API_TOKEN` ([manual-setup.md](../manual-setup.md), "API tokens
for Terraform", has their permissions):

| Token | Secret | Read by |
|---|---|---|
| `gcp-infra-plan` (read-only) | the repository secret | a pull request's plan |
| `gcp-infra-apply` (edit) | the `prod` environment's secret | an apply on `main`, after the environment's reviewer approves |

Both were made with a one-year lifetime on 2026-11-19 and expire around
2027-11-19. Rotating one: a new token, the secret replaced, the new token
seen working, the old one deleted.

Every step that touches a token's value is the owner's: a token is made in
Cloudflare's dashboard and pasted into GitHub, never through a session, a
file or a shell history. A session reads only the secrets' metadata and
the CI runs.

## When

- A month before a token expires (the first by 2027-10-19), so a plan
  never fails on the day.
- An edge stage plan or apply failed with an authentication error from
  Cloudflare's API (HTTP 401 or 403): the token expired, was deleted, or
  lost a permission.
- A token may have leaked: rotate it at once, deleting the old one first.

## Impact

None on the site: the tokens are used only by Terraform. While a token is
expired or missing, the edge stage's plan (on a pull request touching
`pokechamps/prod/edge`, or one that runs every stage) or its apply fails,
and nothing in the zone can change through Terraform.

## Check

Read-only; a session may run these.

- When each secret was last set:

      gh api repos/aka-org/gcp-infra/actions/secrets/CLOUDFLARE_API_TOKEN --jq .updated_at
      gh api repos/aka-org/gcp-infra/environments/prod/secrets/CLOUDFLARE_API_TOKEN --jq .updated_at

- Each token's expiry: Cloudflare dashboard, My Profile -> API Tokens
  (the list's "Expires" column, by name).
- The last edge runs, and whether one failed on authentication:

      gh run list -R aka-org/gcp-infra --workflow terraform.yml -L 5
      gh run view <id> -R aka-org/gcp-infra --log-failed | grep -i -E 'cloudflare|401|403|token'

## Fix

The owner, for each token (plan first: a mistake there breaks only plans):

1. **Make the new token.** My Profile -> API Tokens -> Create Custom
   Token, with the old token's permissions and zone
   ([manual-setup.md](../manual-setup.md) lists them; the old token's
   page shows them too), named with the year (`gcp-infra-plan-2027`),
   its TTL ending a year ahead. Cloudflare shows the value once, with a
   test command; run that test in your own shell: it answers
   `"status": "active"`.
2. **Replace the secret**, pasting the value at the prompt (never as an
   argument, so it stays out of the shell history):

       gh secret set CLOUDFLARE_API_TOKEN -R aka-org/gcp-infra               # gcp-infra-plan
       gh secret set CLOUDFLARE_API_TOKEN -R aka-org/gcp-infra --env prod    # gcp-infra-apply

   (or Settings -> Secrets and variables -> Actions, and Settings ->
   Environments -> prod).
3. **See it work** (Verify, below), then **delete the old token** in My
   Profile -> API Tokens. On a suspected leak, delete the old token first
   and accept that plans fail until the new secret is in.
4. Update the dates in this page and in
   [manual-setup.md](../manual-setup.md) ("created ..., so they expire
   around ...") in a pull request.

The pokechamps scheduled checks read a third token, the read-only
Cloudflare analytics token on the workstation (expiring 2027-11-24): it is
the app repository's, rotated as its `docs/development.md`, "Credentials
and connections", says. Rotating all three in one sitting is simplest.

## Verify

- Both secrets' `updated_at` (Check, above) is today.
- **The plan token**: the next pull request touching
  `pokechamps/prod/edge` plans the edge stage without an authentication
  error. The pull request of step 4 does it if it also touches that
  folder: a one-line edit to the comment above `provider "cloudflare"`
  in `pokechamps/prod/edge/main.tf` is enough. A session may open that
  pull request and read its checks:

      ~/repos/handbook/tools/ghpr checks <worktree>

- **The apply token**: the same pull request's apply, after the owner
  merges it and approves the `prod` environment, ends green with no
  changes to the zone (`gh run view <id> -R aka-org/gcp-infra --log`, the
  edge stage's "No changes" or "0 to add, 0 to change, 0 to destroy").
  Never a manual run of the workflow to test it: that applies every
  stage on `main` without a plan to review first.

## Related

- [manual-setup.md](../manual-setup.md), "Cloudflare" (the tokens'
  permissions, the zone's hand-made settings).
- `.github/workflows/terraform.yml` and `terraform-project.yml` (which job
  reads which secret); `pokechamps/prod/edge/main.tf` (the provider reads
  `CLOUDFLARE_API_TOKEN` from the environment).
