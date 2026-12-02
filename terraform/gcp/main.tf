locals {
  labels = {
    service    = "dreamseed"
    managed_by = "terraform"
  }

  # Two presets, nothing in between. Trial values are a constant on purpose: this is a
  # temporary box, the free one is the target.
  machine_type = var.free_tier ? "e2-micro" : "e2-medium"
  disk_size    = var.free_tier ? 30 : 40
  disk_type    = var.free_tier ? "pd-standard" : "pd-balanced"

  # A TFC run has no ~/.ssh, so the key normally arrives as TF_VAR_ssh_public_key.
  ssh_public_key = var.ssh_public_key != "" ? var.ssh_public_key : try(trimspace(file(pathexpand(var.ssh_key_path))), "")
}

# A fresh project has these off; without them the first apply fails.
resource "google_project_service" "required" {
  for_each = toset([
    "compute.googleapis.com",
    "iam.googleapis.com",
    "cloudresourcemanager.googleapis.com",
  ])

  service            = each.value
  disable_on_destroy = false
}

resource "google_compute_network" "main" {
  name                    = var.name
  auto_create_subnetworks = false

  depends_on = [google_project_service.required]
}

resource "google_compute_subnetwork" "main" {
  #checkov:skip=CKV_GCP_26:flow logs are billed per GiB and nobody reads them for one sidecar host
  name          = "${var.name}-${var.region}"
  ip_cidr_range = "10.80.0.0/24"
  region        = var.region
  network       = google_compute_network.main.id

  # Free tier has no IPv4, so the box gets a free external IPv6 instead.
  stack_type       = var.free_tier ? "IPV4_IPV6" : "IPV4_ONLY"
  ipv6_access_type = var.free_tier ? "EXTERNAL" : null

  private_ip_google_access = true
}

resource "google_compute_firewall" "ssh" {
  #checkov:skip=CKV_GCP_2:key-only auth, PermitRootLogin off — the box is reached over SSH, not HTTP
  name          = "${var.name}-ssh"
  network       = google_compute_network.main.id
  direction     = "INGRESS"
  source_ranges = ["0.0.0.0/0"]
  target_tags   = ["dreamseed"]

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}

resource "google_compute_firewall" "ssh_v6" {
  #checkov:skip=CKV_GCP_2:key-only auth; this is the only way in when there is no IPv4
  count = var.free_tier ? 1 : 0

  name          = "${var.name}-ssh-v6"
  network       = google_compute_network.main.id
  direction     = "INGRESS"
  source_ranges = ["::/0"]
  target_tags   = ["dreamseed"]

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}

resource "google_compute_firewall" "web" {
  #checkov:skip=CKV_GCP_1:test origin behind Cloudflare; direct 80/443 is needed while debugging
  name          = "${var.name}-web"
  network       = google_compute_network.main.id
  direction     = "INGRESS"
  source_ranges = ["0.0.0.0/0"]
  target_tags   = ["dreamseed"]

  allow {
    protocol = "tcp"
    ports    = ["80", "443"]
  }
}

resource "google_compute_instance" "main" {
  #checkov:skip=CKV_GCP_38:CSEK would put a key into Terraform state — wrong trade for one box
  #checkov:skip=CKV_GCP_40:trial mode needs outbound internet; free_tier drops the IPv4 entirely
  name         = var.name
  machine_type = local.machine_type
  zone         = var.zone

  tags   = ["dreamseed"]
  labels = local.labels

  boot_disk {
    initialize_params {
      image = var.image
      size  = local.disk_size
      type  = local.disk_type
    }
  }

  network_interface {
    subnetwork = google_compute_subnetwork.main.id
    stack_type = var.free_tier ? "IPV4_IPV6" : "IPV4_ONLY"

    # Trial: ephemeral IPv4. Free: none — the free IPv6 address is the way out.
    dynamic "access_config" {
      for_each = var.free_tier ? [] : [1]
      content {}
    }

    dynamic "ipv6_access_config" {
      for_each = var.free_tier ? [1] : []
      content {
        network_tier = "PREMIUM"
      }
    }
  }

  # The guest agent creates the `ubuntu` user from this key and adds it to google-sudoers,
  # so there is no cloud-init file to maintain.
  metadata = {
    enable-oslogin         = "FALSE"
    block-project-ssh-keys = "TRUE"
    ssh-keys               = "ubuntu:${local.ssh_public_key}"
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

  depends_on = [google_project_service.required]

  lifecycle {
    precondition {
      condition     = local.ssh_public_key != ""
      error_message = "No SSH key: set TF_VAR_ssh_public_key (CI) or var.ssh_key_path (local)."
    }

    # user-data runs at first boot; recreating on every edit would wipe the disk.
    ignore_changes = [
      metadata["user-data"],
      boot_disk[0].initialize_params[0].image,
    ]
  }
}
