output "instance_name" {
  description = "VM name (same convention as the Hetzner root: dreamseed-<environment>)."
  value       = google_compute_instance.main.name
}

output "zone" {
  value = google_compute_instance.main.zone
}

output "ipv4" {
  description = "Ephemeral external IPv4. It changes when the instance is stopped and started."
  value       = google_compute_instance.main.network_interface[0].access_config[0].nat_ip
}

output "server_ip" {
  description = "Alias kept for tooling/inventory that expects `server_ip`."
  value       = google_compute_instance.main.network_interface[0].access_config[0].nat_ip
}

output "ansible_host" {
  value = google_compute_instance.main.network_interface[0].access_config[0].nat_ip
}

output "ansible_user" {
  value = var.ssh_user
}

output "ssh" {
  description = "Plain SSH — no gcloud needed locally or in CI."
  value       = "ssh ${var.ssh_user}@${google_compute_instance.main.network_interface[0].access_config[0].nat_ip}"
}

output "internal_ip" {
  value = google_compute_instance.main.network_interface[0].network_ip
}
