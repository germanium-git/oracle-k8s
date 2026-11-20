# Zone name is needed because v5 requires the record name as a full FQDN
data "cloudflare_zone" "this" {
  zone_id = var.cloudflare_zone_id
}

# Create A record in Cloudflare DNS for the compute node
resource "cloudflare_dns_record" "a_record" {
  for_each = var.vm_public_ip

  zone_id = var.cloudflare_zone_id
  name    = "${each.key}.${data.cloudflare_zone.this.name}"
  content = each.value
  type    = "A"
  ttl     = 1 # 1 = automatic (same as the v4 default)
}

# v4 -> v5 rename; the provider migrates the existing state. Safe to remove
# after the first successful apply with the v5 provider.
moved {
  from = cloudflare_record.a_record
  to   = cloudflare_dns_record.a_record
}
