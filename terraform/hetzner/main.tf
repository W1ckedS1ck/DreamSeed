# Fetched live at plan time — HTTP/HTTPS restricted to current CF edge ranges (origin hidden behind proxy); SSH stays open for Ansible.
data "http" "cf_ips_v4" {
  url = "https://www.cloudflare.com/ips-v4"

  lifecycle {
    postcondition {
      # A truncated-but-non-empty list would silently lock everyone out.
      condition     = self.status_code == 200 && length(compact(split("\n", trimspace(self.response_body)))) >= 10
      error_message = "Cloudflare ips-v4 fetch failed or returned fewer than 10 ranges — refusing to apply a firewall with an incomplete allowlist."
    }
  }
}

data "http" "cf_ips_v6" {
  url = "https://www.cloudflare.com/ips-v6"

  lifecycle {
    postcondition {
      condition     = self.status_code == 200 && length(compact(split("\n", trimspace(self.response_body)))) >= 5
      error_message = "Cloudflare ips-v6 fetch failed or returned fewer than 5 ranges — refusing to apply a firewall with an incomplete allowlist."
    }
  }
}

locals {
  use_existing_key  = var.ssh_key_name != ""
  use_existing_ip   = var.primary_ip_name != ""
  create_primary_ip = var.primary_ip_name == "" && var.enable_primary_ip
  labels = {
    environment = var.environment
    service     = "DreamSeed"
    managed_by  = "terraform"
  }
  cf_ipv4 = sort(compact(split("\n", trimspace(data.http.cf_ips_v4.response_body))))
  cf_ipv6 = sort(compact(split("\n", trimspace(data.http.cf_ips_v6.response_body))))
}

data "hcloud_ssh_key" "default" {
  count = local.use_existing_key ? 1 : 0
  name  = var.ssh_key_name
}

resource "hcloud_ssh_key" "ci_key" {
  count      = local.use_existing_key ? 0 : 1
  name       = "dreamseed-ci-${var.environment}"
  public_key = var.ssh_public_key
}

resource "hcloud_firewall" "web" {
  name   = "dreamseed-fw-${var.environment}"
  labels = local.labels

  # Rules reference live Cloudflare edge ranges (data.http cf_ips_v4/v6),
  # sorted locally so ordering is deterministic across plan/apply.
  # Do NOT re-add lifecycle.ignore_changes = [rule] here: it freezes the rules
  # forever (apply would never update them, even explicitly). If drift-detection
  # shows pure reordering noise again, fix the sort — don't freeze the resource.
  # One-off resync (if ever needed): terraform apply -replace="hcloud_firewall.web"

  rule {
    direction  = "in"
    protocol   = "tcp"
    port       = "22"
    source_ips = ["0.0.0.0/0", "::/0"]
  }

  rule {
    direction  = "in"
    protocol   = "tcp"
    port       = "80"
    source_ips = concat(local.cf_ipv4, local.cf_ipv6)
  }

  rule {
    direction  = "in"
    protocol   = "tcp"
    port       = "443"
    source_ips = concat(local.cf_ipv4, local.cf_ipv6)
  }

  rule {
    direction       = "out"
    protocol        = "tcp"
    port            = "80"
    destination_ips = ["0.0.0.0/0", "::/0"]
  }

  rule {
    direction       = "out"
    protocol        = "tcp"
    port            = "443"
    destination_ips = ["0.0.0.0/0", "::/0"]
  }

  rule {
    direction       = "out"
    protocol        = "udp"
    port            = "53"
    destination_ips = ["0.0.0.0/0", "::/0"]
  }

  rule {
    direction       = "out"
    protocol        = "udp"
    port            = "123"
    destination_ips = ["0.0.0.0/0", "::/0"]
  }

  rule {
    direction       = "out"
    protocol        = "tcp"
    port            = "587"
    destination_ips = ["0.0.0.0/0", "::/0"]
  }

}

data "hcloud_primary_ip" "main" {
  count = local.use_existing_ip ? 1 : 0
  name  = var.primary_ip_name
}

resource "hcloud_primary_ip" "main" {
  count             = local.create_primary_ip ? 1 : 0
  name              = "dreamseed-main-${var.environment}"
  location          = var.location
  type              = "ipv4"
  auto_delete       = false
  labels            = local.labels
  delete_protection = var.environment == "prod-hetz"

  lifecycle {
    ignore_changes = [
      assignee_id,
      assignee_type,
    ]
  }
}

resource "hcloud_server" "main" {
  name               = "dreamseed-${var.environment}"
  server_type        = var.server_type
  image              = var.os_image
  location           = var.location
  labels             = local.labels
  ssh_keys           = local.use_existing_key ? [data.hcloud_ssh_key.default[0].id] : [hcloud_ssh_key.ci_key[0].id]
  firewall_ids       = [hcloud_firewall.web.id]
  delete_protection  = var.environment == "prod-hetz"
  rebuild_protection = var.environment == "prod-hetz"

  public_net {
    ipv4_enabled = true
    ipv6_enabled = true
    ipv4         = local.use_existing_ip ? data.hcloud_primary_ip.main[0].id : (local.create_primary_ip ? hcloud_primary_ip.main[0].id : null)
  }

  user_data = templatefile("${path.module}/cloud-init.tftpl", {
    environment         = var.environment
    additional_ssh_keys = var.additional_ssh_keys
  })

  lifecycle {
    # No create_before_destroy: with a bound hcloud_primary_ip, CBD would
    # fail (IP can't be attached to two servers at once). destroy→create is safe.
    # ssh_keys managed by Ansible; user_data runs once at first boot.
    ignore_changes = [
      ssh_keys,
      user_data,
    ]
  }
}
