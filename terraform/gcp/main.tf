locals {
  labels = merge(
    {
      environment = var.environment
      service     = "dreamseed"
      managed_by  = "terraform"
    },
    var.labels,
  )

  # One tag for every rule: the instance carries it, the firewalls target it.
  network_tag = "dreamseed"

  # A GCP firewall rule cannot mix address families ("Mixture of IPv4 and IPv6 in the same rule
  # is not allowed"), so each list is split before it reaches source_ranges.
  ssh_v4 = [for r in var.ssh_source_ranges : r if !can(regex(":", r))]
  ssh_v6 = [for r in var.ssh_source_ranges : r if can(regex(":", r))]

  # HTTP/HTTPS only from Cloudflare's edge, exactly like the Hetzner root (ADR-005: Cloudflare is
  # the only ingress). Direct hits on the IP are refused; the site is reached through the domain.
  cf_ipv4 = sort(compact(split("\n", trimspace(data.http.cf_ips_v4.response_body))))
  cf_ipv6 = sort(compact(split("\n", trimspace(data.http.cf_ips_v6.response_body))))

  # TFC remote runs have no ~/.ssh, so the key normally arrives as TF_VAR_ssh_public_key.
  # `try` keeps the file-read branch from failing the plan when the variable is set.
  ssh_public_key = var.ssh_public_key != "" ? var.ssh_public_key : try(trimspace(file(pathexpand(var.ssh_key_path))), "")
}

# Fetched at plan time. The postcondition is deliberate: an empty/garbage answer must fail the run
# instead of silently applying a firewall with no allowed sources.
data "http" "cf_ips_v4" {
  url = "https://www.cloudflare.com/ips-v4"

  lifecycle {
    postcondition {
      condition     = self.status_code == 200 && length(trimspace(self.response_body)) > 0
      error_message = "Cloudflare ips-v4 fetch failed or returned an empty body — refusing to apply a firewall with an empty allowlist."
    }
  }
}

data "http" "cf_ips_v6" {
  url = "https://www.cloudflare.com/ips-v6"

  lifecycle {
    postcondition {
      condition     = self.status_code == 200 && length(trimspace(self.response_body)) > 0
      error_message = "Cloudflare ips-v6 fetch failed or returned an empty body — refusing to apply a firewall with an empty allowlist."
    }
  }
}

# A runtime identity with no project roles: the box needs no GCP API access, and the default
# compute service account is far too broad for something reachable from the internet.
#
# The random suffix matters: a deleted service account id is reserved for 30 days, so a plain
# destroy→apply (exactly what the trial→free migration does) would otherwise fail.
resource "random_id" "sa" {
  byte_length = 3
}

# A fresh project has these off; the first apply would fail on "API has not been used in project".
# disable_on_destroy = false: destroying the box must not switch APIs other resources may use.
resource "google_project_service" "required" {
  for_each = toset([
    "compute.googleapis.com",
    "iam.googleapis.com",
    "cloudresourcemanager.googleapis.com",
  ])

  service            = each.value
  disable_on_destroy = false
}

resource "google_service_account" "vm" {
  account_id   = "dreamseed-${var.environment}-${random_id.sa.hex}"
  display_name = "DreamSeed ${var.environment} (no project roles)"

  depends_on = [google_project_service.required]
}

# Without this the apply fails with "The user does not have access to service account ... Ask a
# project owner to grant you the iam.serviceAccountUser role" — scoped to the runtime account only.
resource "google_service_account_iam_member" "deployer_act_as" {
  count = var.deployer_member == "" ? 0 : 1

  service_account_id = google_service_account.vm.name
  role               = "roles/iam.serviceAccountUser"
  member             = var.deployer_member
}

resource "google_compute_network" "main" {
  name                    = var.network_name
  auto_create_subnetworks = false

  depends_on = [google_project_service.required]
}

resource "google_compute_subnetwork" "main" {
  name          = "${var.network_name}-${var.region}"
  ip_cidr_range = var.subnet_cidr
  region        = var.region
  network       = google_compute_network.main.id

  # apt/Ansible/composer traffic to Google APIs stays inside Google's network when it can.
  private_ip_google_access = true

  # VPC Flow Logs: sampled at 50% with 1-minute aggregation — enough to see what the box talks
  # to, cheap enough that a dev instance's traffic never shows up on the bill in a visible way.
  log_config {
    aggregation_interval = "INTERVAL_1_MIN"
    flow_sampling        = 0.5
    metadata             = "EXCLUDE_ALL_METADATA"
  }
}

resource "google_compute_firewall" "ssh" {
  #checkov:skip=CKV_GCP_2:dev parity with Hetzner — key-only auth, root login off, no passwords
  for_each = { for k, v in { v4 = local.ssh_v4, v6 = local.ssh_v6 } : k => v if length(v) > 0 }

  name          = "${var.network_name}-ssh-${each.key}"
  network       = google_compute_network.main.id
  direction     = "INGRESS"
  source_ranges = each.value
  target_tags   = [local.network_tag]

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}

resource "google_compute_firewall" "web" {
  for_each = var.allow_web ? { v4 = local.cf_ipv4, v6 = local.cf_ipv6 } : {}

  name          = "${var.network_name}-web-${each.key}"
  network       = google_compute_network.main.id
  direction     = "INGRESS"
  source_ranges = each.value
  target_tags   = [local.network_tag]

  allow {
    protocol = "tcp"
    ports    = ["80", "443"]
  }
}

# The only public address this box needs is outbound: egress for apt/Ansible/git. There is no
# ingress except SSH through IAP, and no web entry unless allow_web is flipped on.
#trivy:ignore:GCP-0031:egress-only IPv4; no ingress, SSH via IAP, web closed by default
resource "google_compute_instance" "main" {
  #checkov:skip=CKV_GCP_38,CKV_GCP_40:dev box — CSEK would put a key in state; IPv4 is egress-only, SSH is IAP-only
  name         = "dreamseed-${var.environment}"
  machine_type = var.machine_type
  zone         = var.zone

  tags   = [local.network_tag]
  labels = local.labels

  boot_disk {
    initialize_params {
      # "project/family" keeps `plan` free of API calls and still lands on the current release.
      image  = "${var.image_project}/${var.image_family}"
      size   = var.disk_size_gb
      type   = var.disk_type
      labels = local.labels
    }
  }

  network_interface {
    subnetwork = google_compute_subnetwork.main.id

    # Ephemeral IPv4: the same network model dev-hetz has, so Ansible, Let's Encrypt and
    # git/composer work with no tunnel and no rewritten inventory.
    access_config {}
  }

  metadata = {
    # The box is managed like the Hetzner one (ubuntu + key), not through OS Login: the
    # playbooks and deploy.sh both assume /home/ubuntu.
    enable-oslogin = "FALSE"
    # Project-wide keys would let anyone with project IAM in; only the instance key exists.
    block-project-ssh-keys = "TRUE"
    user-data = templatefile("${path.module}/cloud-init.tftpl", {
      environment    = var.environment
      ssh_user       = var.ssh_user
      ssh_public_key = local.ssh_public_key
    })
  }

  service_account {
    email  = google_service_account.vm.email
    scopes = ["https://www.googleapis.com/auth/cloud-platform"]
  }

  scheduling {
    provisioning_model  = "STANDARD"
    preemptible         = false
    automatic_restart   = true
    on_host_maintenance = "MIGRATE"
  }

  shielded_instance_config {
    enable_secure_boot          = true
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }

  deletion_protection       = false
  allow_stopping_for_update = true

  depends_on = [
    google_project_service.required,
    google_service_account_iam_member.deployer_act_as,
  ]

  lifecycle {
    precondition {
      condition     = local.ssh_public_key != ""
      error_message = "No SSH key: set TF_VAR_ssh_public_key (TFC/CI) or var.ssh_key_path (local)."
    }

    # Same as the Hetzner root: user-data runs at first boot and is not re-applied by Terraform,
    # and the image family rolls forward — recreating the box would wipe the disk.
    ignore_changes = [
      metadata["user-data"],
      boot_disk[0].initialize_params[0].image,
    ]
  }
}
