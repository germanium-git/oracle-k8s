# oracle-vm

Terraform for small virtual machines in Oracle Cloud (OCI, Always Free tier),
with DNS records in Cloudflare.

What runs on the VMs and how to log in: [VM wiki](https://github.com/germanium-git/oracle-vm/wiki).

## What it creates

| Resource | Details |
|:---------|:--------|
| VMs | `uran`, `neptun`: `VM.Standard.E2.1.Micro`, Ubuntu 24.04, 50 GB boot + 50 GB block volume each |
| Network | VCN `vcn_01` (10.1.0.0/16), `subnet1`, NSG allowing 80 from anywhere and 22, 1022, 8086 (InfluxDB), 9443 (Portainer) from one admin IP |
| DNS | Cloudflare A record per VM (`uran`, `neptun`) |

Everything is in the **root compartment**, region **eu-frankfurt-1**, AD-3.
In the OCI console: *Compute → Instances*, compartment = tenancy (root).

The repo was called `oracle-k8s` until December 2026.

## Layout

```
terraform/            root module (state in Terraform Cloud: mygermanium/oracle-vm)
  modules/virtualNetwork/      VCN, subnet, internet gateway, NSG
  modules/virtualMachine/      instances + block volumes
  modules/cloudFlareDnsRecord/ A records
.github/workflows/    CI (see below)
scripts/              secret renewal walkthrough
Influx.md             manual setup of Docker, Portainer and InfluxDB on a VM
```

## Workflow

1. Open a PR against `main`: **plan** runs and posts the plan to the PR.
2. Approve the PR as `germanium-git` or `czpene1` (not the PR's author): **apply** runs.
   Approvals from other accounts don't start it (list in `apply.yml`).
3. **destroy** is manual only (`workflow_dispatch`).

New VMs get the newest Ubuntu 24.04 image. Image changes are ignored for existing
VMs, because applying one would replace the boot volume.

## OCI CLI

Check the status of the VMs (use `--profile NAME` for another account in `~/.oci/config`):

```bash
export SUPPRESS_LABEL_WARNING=True   # optional: hides the API key label warning

oci search resource structured-search \
  --query-text 'query instance resources' \
  --query 'data.items[].{name:"display-name",state:"lifecycle-state"}' --output table
```

Use `oci` for looking things up; make changes through Terraform.

On a new computer, install it first:

```bash
python3 -m venv ~/.venvs/oci-cli
~/.venvs/oci-cli/bin/pip install oci-cli
mkdir -p ~/.local/bin && ln -s ~/.venvs/oci-cli/bin/oci ~/.local/bin/oci
oci setup config   # user and tenancy OCID, region eu-frankfurt-1, generate a new API key
```

Then add the generated public key in the OCI console: *My profile → Tokens and keys → API keys → Add API key*.
Some calls can fail with `401 NotAuthenticated` for the first few minutes.

### OCI API keys

The OCI user has two API keys, listed in the console under *My profile → Tokens and keys*:

| Fingerprint | Created | Used by | Private key |
|:------------|:--------|:--------|:------------|
| `40:1c:cd:57:…:50:43:3c` | 2026-12-30 | GitHub workflows (Terraform) | secret `TF_PRIVATE_KEY` |
| `88:8e:b6:f9:…:a5:72:53` | 2026-12-31 | `oci` on the admin's computer | `~/.oci/oci_api_key_oracle_vm.pem` |

`scripts/renew-secrets.sh oci` replaces only the GitHub key. When it asks you to delete the old key,
keep the one used by `oci`. Update this table after replacing either key.

## Secrets

The Terraform workflows (`plan.yml`, `apply.yml`, `destroy.yml`) read these repository secrets
(`TF_PLAN_PASSPHRASE` only plan and apply).
Each one is stored twice: as an **Actions** secret and as a **Dependabot** secret, because workflows
started by Dependabot can only read Dependabot secrets (without them, the plan fails on every Dependabot PR).

| Secret | Purpose | Where it comes from | Expires |
|:-------|:--------|:--------------------|:--------|
| `TF_API_TOKEN` | Terraform Cloud login (remote state, workspace `mygermanium/oracle-vm`) | Terraform Cloud → User settings → Tokens (`gh-oracle-vm`) | 2027-12-30 |
| `TF_PRIVATE_KEY` | OCI API key, private part | OCI console → My profile → Tokens and keys → API keys | never (rotate yearly) |
| `TF_FINGERPRINT` | Fingerprint of that API key | same API key | — |
| `TF_USER_OCID` | OCI user the API key belongs to | same API key, configuration file preview | — |
| `TF_TENANCY_OCID` | OCI tenancy | same API key, configuration file preview | — |
| `TF_CLOUDFLARE_API_TOKEN` | Creates the VMs' DNS A records | Cloudflare → My Profile → API Tokens (`oracle-vm-terraform`, DNS Edit on `germanium.cz`) | 2027-12-30 |
| `TF_CLOUDFLARE_ZONE_ID` | Cloudflare zone of those records | Cloudflare → domain → Overview → Zone ID | — |
| `TF_PLAN_PASSPHRASE` | Encrypts the plan artifact between plan and apply | random, see below | never |

A Terraform plan file contains the values of all variables, including the credentials above, and
artifacts of a public repo can be downloaded by anyone with a GitHub account. The plan workflow
therefore uploads the plan only encrypted, and apply decrypts it. To replace the passphrase (plans
made before that can't be applied any more; push to the PR to get a new one):

```bash
p=$(openssl rand -hex 32)
printf '%s' "$p" | gh secret set TF_PLAN_PASSPHRASE
printf '%s' "$p" | gh secret set TF_PLAN_PASSPHRASE --app dependabot
unset p
```

PR comments and the plan artifact download use the built-in `github.token`, which GitHub issues for each
run, so there is nothing to renew. The `permissions` block in each workflow sets what it can do.

`TF_COMPARTMENT_OCID` is referenced by the workflows but not used by the Terraform code
(everything is in the root compartment), so it is not set.

### Renewing secrets

Run the guided walkthrough from the repo root. It tells you where to click, tests each new credential
before saving it, stores it in both Actions and Dependabot secrets and verifies the set with a
Terraform plan on `main` (plan only, never apply):

```bash
scripts/renew-secrets.sh          # menu
scripts/renew-secrets.sh status   # which secrets exist and when they were last set
scripts/renew-secrets.sh all      # renew everything, verify once, then delete the old credentials
```

Single sections: `tf`, `oci`, `cloudflare`; `verify` only runs the verification plan.
Requires `gh` (logged in), `curl` and `openssl`. After a renewal, fill in the new expiry dates above.
