output "name" {
  value = google_compute_instance.main.name
}

output "zone" {
  value = google_compute_instance.main.zone
}

output "ipv4" {
  description = "null in free tier (no IPv4)."
  value       = try(google_compute_instance.main.network_interface[0].access_config[0].nat_ip, null)
}

output "ipv6" {
  description = "null in trial mode."
  value       = try(google_compute_instance.main.network_interface[0].ipv6_access_config[0].external_ipv6, null)
}

output "ssh" {
  value = "ssh -i ~/.ssh/Vitali.pem ubuntu@${try(google_compute_instance.main.network_interface[0].access_config[0].nat_ip, google_compute_instance.main.network_interface[0].ipv6_access_config[0].external_ipv6)}"
}
