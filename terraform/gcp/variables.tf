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

variable "machine_type" {
  description = "Trial machine size (ignored when free_tier = true)."
  type        = string
  default     = "e2-medium"
}

variable "disk_size_gb" {
  description = "Trial disk size in GB (ignored when free_tier = true)."
  type        = number
  default     = 40
}

variable "disk_type" {
  description = "Trial disk type (ignored when free_tier = true)."
  type        = string
  default     = "pd-balanced"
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
