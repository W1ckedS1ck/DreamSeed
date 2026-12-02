variable "project_id" {
  description = "GCP project that owns the server (billing account must be linked)."
  type        = string
}

variable "region" {
  description = "Region for the network. The instance lives in one of its zones."
  type        = string
  default     = "us-central1"
}

variable "zone" {
  description = "Zone of the instance."
  type        = string
  default     = "us-central1-a"
}

variable "environment" {
  description = "Name used in resource names. Not an environment: this root is a sidecar (ADR-009)."
  type        = string
  default     = "gcp"

  validation {
    condition     = contains(["gcp"], var.environment)
    error_message = "This root builds only the sidecar \"gcp\"; prod stays on Hetzner/AWS (ADR-008)."
  }
}

variable "machine_type" {
  description = <<-EOT
    e2-medium = 2 vCPU / 4 GB, i.e. the same shape as the Hetzner cx23 that dev-hetz runs on,
    paid from the $300 trial credit (~$25-30/month). In January switch to e2-micro — the only
    Always Free machine (2 shared vCPU / 1 GB) — and drop the IPv4.
  EOT
  type        = string
  default     = "e2-medium"

  validation {
    condition     = contains(["e2-micro", "e2-small", "e2-medium", "e2-standard-2"], var.machine_type)
    error_message = "Keep it in the e2 family: a bigger box is just trial credit burning."
  }
}

variable "disk_type" {
  description = "pd-balanced matches what Hetzner gives you; pd-standard is the free-tier disk."
  type        = string
  default     = "pd-balanced"

  validation {
    condition     = contains(["pd-standard", "pd-balanced", "pd-ssd"], var.disk_type)
    error_message = "Use pd-standard, pd-balanced or pd-ssd."
  }
}

variable "disk_size_gb" {
  description = "Boot disk size. dev-hetz gives 40 GB; the free tier covers 30 GB of pd-standard."
  type        = number
  default     = 40
}

variable "image_project" {
  description = "Project that publishes the image."
  type        = string
  default     = "ubuntu-os-cloud"
}

variable "image_family" {
  description = "Same OS as dev-hetz, so the Ansible playbooks run unchanged."
  type        = string
  default     = "ubuntu-2404-lts-amd64"
}

variable "ssh_user" {
  description = "Linux user the playbooks expect (ansible_user in the inventory)."
  type        = string
  default     = "ubuntu"
}

variable "ssh_public_key" {
  description = <<-EOT
    Public key CONTENT for var.ssh_user. Set TF_VAR_ssh_public_key in the TFC workspace / CI —
    a TFC remote run has no access to your ~/.ssh, so a file path cannot work there.
    Empty = fall back to var.ssh_key_path (local runs only).
  EOT
  type        = string
  default     = ""
}

variable "ssh_key_path" {
  description = "Local fallback when ssh_public_key is empty. Ignored in TFC/CI runs."
  type        = string
  default     = "~/.ssh/Vitali.pub"
}

variable "ssh_source_ranges" {
  description = <<-EOT
    Who may reach port 22. Default mirrors dev-hetz: open to the world, key-only auth,
    PermitRootLogin no — that is what makes `deploy.sh`, Ansible and a plain `ssh` work from
    both the Mac and a GitHub runner with no gcloud and no tunnel.
    Tighten to a CIDR, or to ["35.235.240.0/20"] for IAP-only, once the box stops being a throwaway.
  EOT
  type        = list(string)
  default     = ["0.0.0.0/0", "::/0"]
}

variable "allow_web" {
  description = "Open 80/443 to Cloudflare's edge (the domain is the only way in, as on Hetzner)."
  type        = bool
  default     = true
}

variable "network_name" {
  description = "Dedicated VPC (the default VPC allows SSH from anywhere and RDP — we do not use it)."
  type        = string
  default     = "dreamseed-gcp"
}

variable "subnet_cidr" {
  description = "Subnet range for the instance."
  type        = string
  default     = "10.80.0.0/24"
}

variable "deployer_member" {
  description = <<-EOT
    IAM member that runs Terraform (e.g. "serviceAccount:ci@project.iam.gserviceaccount.com").
    GCE refuses to attach a service account to an instance unless the caller can act as it, so
    this principal gets roles/iam.serviceAccountUser on the runtime account — scoped to that one
    account instead of the whole project. Empty = no binding (the caller must already have it).
  EOT
  type        = string
  default     = ""
}

variable "labels" {
  description = "Extra labels merged into the defaults."
  type        = map(string)
  default     = {}
}
