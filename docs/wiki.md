# VM wiki

What runs in this Oracle Cloud account, how to log in, and how to look after it.
How changes are planned and applied is described in the [README](../README.md).

## Status update: 2026-12-30

- **`uran`:** the unused TP-Link Omada Controller was removed, with its MongoDB and Java. Nothing else runs there.
- **Both VMs:** all Ubuntu packages upgraded, 2 GB swap added and the VMs rebooted.
- **SSH:** limited to the admin IP. Before, the VCN's default security list applied as well.

| VM | OS | Kernel | Last reboot |
|:---|:---|:-------|:------------|
| `uran` | Ubuntu 24.04.5 LTS | 7.0.0-1021-oracle | 2026-12-30 12:56 UTC |
| `neptun` | Ubuntu 24.04.5 LTS | 7.0.0-1021-oracle | 2026-12-30 13:08 UTC |

## Virtual machines

| | `uran` | `neptun` |
|:--|:--|:--|
| **DNS name** | `uran.germanium.cz` | `neptun.germanium.cz` |
| **Purpose** | free, no application | Docker host |
| **What runs there** | only the system | Docker, Portainer (`https://neptun.germanium.cz:9443`) |
| **Shape** | `VM.Standard.E2.1.Micro` | `VM.Standard.E2.1.Micro` |
| **CPU** | 1/8 OCPU, can burst (seen as 2 vCPUs) | 1/8 OCPU, can burst (seen as 2 vCPUs) |
| **Memory** | 1 GB (952 MB usable) + 2 GB swap | 1 GB (952 MB usable) + 2 GB swap |
| **Disks** | 50 GB system, 50 GB data on `/mnt/sdb1` | 50 GB system, 50 GB data on `/mnt/sdb1` |

Both are in Frankfurt (`eu-frankfurt-1`, AD-3) and run Ubuntu 24.04 LTS. They are small: package
upgrades and searching large logs take minutes. The CPU share comes from Oracle's
[Always Free documentation](https://docs.oracle.com/en-us/iaas/Content/FreeTier/freetier_topic-Always_Free_Resources.htm).

## Connecting with SSH from WSL

```bash
ssh-uran
ssh-neptun
```

**One-time setup**

1. Put the private key in `~/.ssh/oracle-cloud` and run `chmod 600 ~/.ssh/oracle-cloud`.
   If you only have the PuTTY file (`.ppk`), convert it:
   `puttygen key.ppk -O private-openssh -o ~/.ssh/oracle-cloud` (package `putty-tools`).
2. Check that it is the right key: `ssh-keygen -lf ~/.ssh/oracle-cloud` must show
   `SHA256:fHZiEhhjmgJuV+q9MJxyx4862NdtG97yKxieN+TcOUg`.
3. Add this to `~/.ssh/config`, above any `Host *` block:

   ```
   Host uran neptun
     HostName %h.germanium.cz
     User ubuntu
     IdentityFile ~/.ssh/oracle-cloud
     IdentitiesOnly yes
   ```

4. Add the aliases to `~/.zshrc` and open a new terminal:

   ```bash
   alias ssh-uran='ssh uran'
   alias ssh-neptun='ssh neptun'
   ```

On the first connection, compare the host key (ED25519):

| VM | Fingerprint |
|:---|:------------|
| `uran` | `SHA256:IbtrThgVVLy/YpMF6qGv3xbJU5ZI2V8LMx+6qzoEfOM` |
| `neptun` | `SHA256:nTg+JoCePOsUsZQ7axFH9jiQZDS8L5On/LDB2WcpWXA` |

**When it doesn't work**

| Message | Meaning | What to do |
|:--------|:--------|:-----------|
| `Connection timed out` | The firewall drops you, or the VM is down | Compare your public IP (`curl -4 https://api.ipify.org`) with `terraform/main.tf`; check that the VM is running in the OCI console |
| `Connection refused` | The VM is up, but SSH isn't running | Wait if it is booting or upgrading; otherwise reboot it in the OCI console |
| `Permission denied (publickey)` | The network is fine, the key or user is wrong | Check the key's fingerprint, its location and the user `ubuntu` |
| `REMOTE HOST IDENTIFICATION HAS CHANGED` | Expected only after the VM was rebuilt | If it was: `ssh-keygen -R uran.germanium.cz`, and update the table above |

## Network access

| Port | Used for | Open to |
|:-----|:---------|:--------|
| 22 | SSH | admin IP |
| 80 | certificate validation (acme.sh) | everyone |
| 1022 | backup SSH port during an Ubuntu release upgrade | admin IP |
| 8086 | InfluxDB (not running now) | admin IP |
| 9443 | Portainer | admin IP |

The rules apply to both VMs. They, and the admin IP, are in `nsg_rules` in
[`terraform/main.tf`](../terraform/main.tf). Outbound traffic is not limited.

## Routine tasks

### Update and reboot a VM

```bash
sudo apt update && sudo apt full-upgrade
sudo apt autoremove --purge
sudo reboot
```

Do one VM at a time and check that you can log in before starting the next one. Portainer starts by
itself after a reboot of `neptun`.

### The admin IP changed

- **Properly:** replace the old address in `nsg_rules` in `terraform/main.tf` (four rules) and open a PR.
  The change applies when the PR is approved. This works without SSH access.
- **In a hurry:** in the OCI console, open *Networking → Virtual cloud networks → `vcn_01` → Security →
  `vcn_01-nsg`* and edit the source of the SSH rule. Follow up with the PR, because the next apply
  puts back what is in Terraform.

### Rebuild a VM

Prefer an update: a new VM gets the same Ubuntu 24.04. Before rebuilding, know that:

- **It may not come back.** The old VM is deleted first, and Oracle may have no free capacity for this shape.
- **The system disk is deleted.** The data disk is a separate volume and stays, but has to be mounted again.
- **The public IP and the SSH host key change.** Terraform updates the DNS record.
- **Software is not in Terraform.** Install Docker and the rest by hand, see [Influx.md](../Influx.md).

The CI workflows have no rebuild option, and a newer image alone doesn't trigger one. It needs
`terraform apply -replace='module.virtual_machine.oci_core_instance.vm["uran"]'` with all variables set.

## Known gaps

- **No backups that we know of.** Always Free includes five volume backups.
- **Data disks are empty** and unused on both VMs.
- **Little memory:** about 0.5 GB is free. The 2 GB swap covers short peaks, but it is slow.
- **No room for more disks:** the four 50 GB volumes use the whole 200 GB Always Free storage.
- **Oracle may reclaim idle Always Free VMs:** over 7 days, CPU (95th percentile) and network use both under 20%.
- **InfluxDB isn't installed**, although its port is open to the admin IP.
