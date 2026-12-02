variable "project_id" {
  description = "GCP project (billing account must be linked)."
  type        = string
}

variable "name" {
  description = "Instance name. Change it to keep the old box while building a new one."
  type        = string
  default     = "dreamseed-gcp"
}

variable "free_tier" {
  description = <<-EOT
    The one switch. false = trial credit: e2-medium, 40 GB pd-balanced, public IPv4.
    true  = Always Free: e2-micro, 30 GB pd-standard, no IPv4 (internet over the free IPv6).
  EOT
  type        = bool
  default     = false
}

variable "image" {
  description = "Boot image family (ubuntu-os-cloud/ubuntu-2404-lts-amd64 by default)."
  type        = string
  default     = "ubuntu-os-cloud/ubuntu-2404-lts-amd64"
}

variable "region" {
  description = "Region."
  type        = string
  default     = "us-central1"
}

variable "zone" {
  description = "Zone."
  type        = string
  default     = "us-central1-a"
}

variable "ssh_public_key" {
  description = "Public key CONTENT (set TF_VAR_ssh_public_key in CI — a TFC run has no ~/.ssh)."
  type        = string
  default     = ""
}

variable "ssh_key_path" {
  description = "Local fallback for the key when ssh_public_key is empty."
  type        = string
  default     = "~/.ssh/Vitali.pub"
}
