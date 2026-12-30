# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Terraform for two Always Free VMs (`uran`, `neptun`) in Oracle Cloud, with Cloudflare DNS records. `README.md` covers the resources, the secrets table and secret renewal. The GitHub repo is **public**, including PR comments and workflow logs.

## Commands

There are no tests. Local checks need no credentials:

```bash
tenv tf install 1.10.5                 # once; the version is pinned exactly in provider.tf
export TFENV_TERRAFORM_VERSION=1.10.5  # otherwise init fails with "Unsupported Terraform Core version"

cd terraform
terraform fmt -check -recursive
terraform init -backend=false          # skips the Terraform Cloud state
terraform validate
tflint --recursive                     # warnings about versions in modules and unused variables are known

bash -n ../scripts/renew-secrets.sh    # after editing the script
```

`terraform plan` needs the Terraform Cloud login and all `TF_VAR_*` values, so it normally runs in CI. To plan `main` without a PR (never applies): `gh workflow run plan.yml --ref main`.

## How a change reaches the cloud

1. A PR against `main` runs `plan.yml`, which uploads the plan as the artifact `<PR number>-tf-plan` (kept 7 days) and comments it on the PR. Plan files contain the credentials in readable form, so the artifact is encrypted with `TF_PLAN_PASSPHRASE`; never upload an unencrypted plan.
2. An approving review by an account listed in `apply.yml` runs the apply. It downloads and decrypts that PR's saved plan and applies it, with no new plan.

So **approving a PR changes the infrastructure before the merge**. Merging applies nothing. A saved plan goes stale if the state changes after it was made (for example, another PR was applied); push again to get a new one.

`destroy.yml` runs `terraform destroy -auto-approve` on everything, with no confirmation. Never start it unless the user explicitly asks.

Each workflow in `.github/workflows/` is a thin wrapper that passes secrets to a composite action in `.github/{plan,apply,destroy}/action.yml`, where the Terraform steps are. Consequences:

- A new root variable needs a secret in all three workflows, plus an input and a `TF_VAR_*` env entry in all three actions (`plan/action.yml` has two plan steps: PR and manual). Store the secret for both Actions and Dependabot, and add it to `ALL_SECRETS` in `scripts/renew-secrets.sh` and to the README table.
- A Terraform version bump touches `terraform/provider.tf`, `terraform/terraform-version`, `TERRAFORM_VERSION` in the three workflows and the default in the three actions.

## Terraform structure

The modules are driven by maps in `terraform/main.tf` and use `for_each`. Map keys link things together:

- The `vm_config` key is the VM's display name, the prefix of its block volume's name and its DNS record name. Renaming a key destroys and recreates the VM and its volume.
- `vcn_key` in subnets and NSG rules refers to a key of `vcn_config`. A subnet's CIDR is computed from the VCN CIDR and `cidr_id`.
- `module.virtual_machine.vm_public_ip` (name → IP) feeds the Cloudflare module, so a new VM gets its A record automatically.

Things that are easy to get wrong:

- `zone` is a zero-based index into the availability domains: `zone = 2` is AD-3.
- `virtualMachine.tf` ignores changes to `shape_config` and the image ID, so editing `cpu_count`, `memory_gb` or the image has no effect on existing VMs. This is intentional for the image: applying a new one would replace the boot volume.
- NSG rules are always TCP ingress. The module hardcodes the protocol; `protocol` in `main.tf` isn't declared in the module and is ignored.
- OCI allows traffic that either the subnet's security list or the NSG permits. Open TCP ports only through `nsg_rules`; the security list (`oci_core_security_list.sl`) holds just ICMP and the egress rule that all outbound traffic depends on. The VCN's default security list allows SSH from anywhere, so don't attach it to a subnet.
- Everything is in the root compartment: `compartment_id` is `TENANCY_OCID`. `COMPARTMENT_OCID` and `vcn_cidr` in `variables.tf` are unused.
- `.terraform.lock.hcl` is gitignored, so the root provider versions are pinned exactly in `provider.tf`.

What runs on the VMs (Docker, Portainer, InfluxDB, certificates) is set up by hand, following `Influx.md`; Terraform doesn't manage it. Their current state, SSH access and routine tasks are in the [GitHub wiki](https://github.com/germanium-git/oracle-vm/wiki), a separate git repo (`oracle-vm.wiki.git`) without PRs: update it after changing something on a VM.
