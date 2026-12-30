# VMs in OCI
Virtual machines in Oracle Cloud

## Secrets

The Terraform workflows (`plan.yml`, `apply.yml`, `destroy.yml`) read these repository secrets.
Each one is stored twice: as an **Actions** secret and as a **Dependabot** secret, because workflows
started by Dependabot can only read Dependabot secrets (without them, the plan fails on every Dependabot PR).

| Secret | Purpose | Where it comes from | Expires |
|:-------|:--------|:--------------------|:--------|
| `TF_API_TOKEN` | Terraform Cloud login (remote state, workspace `mygermanium/oracle-k8s`) | Terraform Cloud → User settings → Tokens (`gh-oracle-k8s`) | |
| `TF_PRIVATE_KEY` | OCI API key, private part | OCI console → My profile → Tokens and keys → API keys | never (rotate yearly) |
| `TF_FINGERPRINT` | Fingerprint of that API key | same API key | — |
| `TF_USER_OCID` | OCI user the API key belongs to | same API key, configuration file preview | — |
| `TF_TENANCY_OCID` | OCI tenancy | same API key, configuration file preview | — |
| `TF_CLOUDFLARE_API_TOKEN` | Creates the VMs' DNS A records | Cloudflare → My Profile → API Tokens (`oracle-k8s-terraform`, Zone DNS Edit) | |
| `TF_CLOUDFLARE_ZONE_ID` | Cloudflare zone of those records | Cloudflare → domain → Overview → Zone ID | — |
| `GH_TOKEN` | Posts plan/apply output as PR comments, downloads the plan artifact | GitHub fine-grained PAT `oracle-k8s GH Action 2026` (Actions: read, Pull requests: read/write) | 2027-12-30 |

`TF_COMPARTMENT_OCID` is referenced by the workflows but not used by the Terraform code
(`terraform/compartment.tf` is commented out), so it is not set.

### Renewing secrets

Run the guided walkthrough from the repo root. It tells you where to click, tests each new credential
before saving it, stores it in both Actions and Dependabot secrets and verifies the set with a
Terraform plan on `main` (plan only, never apply):

```bash
scripts/renew-secrets.sh          # menu
scripts/renew-secrets.sh status   # which secrets exist and when they were last set
scripts/renew-secrets.sh all      # renew everything, verify once, then delete the old credentials
```

Single sections: `tf`, `oci`, `cloudflare`, `github`; `verify` only runs the verification plan.
Requires `gh` (logged in), `curl` and `openssl`. After a renewal, fill in the new expiry dates above.
