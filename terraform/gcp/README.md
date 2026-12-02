<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.5, < 2.0 |
| <a name="requirement_google"></a> [google](#requirement\_google) | ~> 8.12 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_google"></a> [google](#provider\_google) | 8.12.0 |

## Modules

No modules.

## Resources

| Name | Type |
| ---- | ---- |
| [google_compute_firewall.ssh](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/compute_firewall) | resource |
| [google_compute_firewall.ssh_v6](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/compute_firewall) | resource |
| [google_compute_instance.main](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/compute_instance) | resource |
| [google_compute_network.main](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/compute_network) | resource |
| [google_compute_subnetwork.main](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/compute_subnetwork) | resource |
| [google_project_service.required](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/project_service) | resource |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_disk_size_gb"></a> [disk\_size\_gb](#input\_disk\_size\_gb) | Trial disk size in GB (ignored when free\_tier = true). | `number` | `40` | no |
| <a name="input_disk_type"></a> [disk\_type](#input\_disk\_type) | Trial disk type (ignored when free\_tier = true). | `string` | `"pd-balanced"` | no |
| <a name="input_free_tier"></a> [free\_tier](#input\_free\_tier) | The one switch. false = trial credit: e2-medium, 40 GB pd-balanced, public IPv4.<br/>true  = Always Free: e2-micro, 30 GB pd-standard, no IPv4 (internet over the free IPv6). | `bool` | `false` | no |
| <a name="input_machine_type"></a> [machine\_type](#input\_machine\_type) | Trial machine size (ignored when free\_tier = true). | `string` | `"e2-medium"` | no |
| <a name="input_name"></a> [name](#input\_name) | Instance name. Change it to keep the old box while building a new one. | `string` | `"dreamseed-gcp"` | no |
| <a name="input_project_id"></a> [project\_id](#input\_project\_id) | GCP project (billing account must be linked). | `string` | n/a | yes |
| <a name="input_region"></a> [region](#input\_region) | Region. | `string` | `"us-central1"` | no |
| <a name="input_ssh_key_path"></a> [ssh\_key\_path](#input\_ssh\_key\_path) | Local fallback for the key when ssh\_public\_key is empty. | `string` | `"~/.ssh/Vitali.pub"` | no |
| <a name="input_ssh_public_key"></a> [ssh\_public\_key](#input\_ssh\_public\_key) | Public key CONTENT (set TF\_VAR\_ssh\_public\_key in CI — a TFC run has no ~/.ssh). | `string` | `""` | no |
| <a name="input_zone"></a> [zone](#input\_zone) | Zone. | `string` | `"us-central1-a"` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_ipv4"></a> [ipv4](#output\_ipv4) | null in free tier (no IPv4). |
| <a name="output_ipv6"></a> [ipv6](#output\_ipv6) | null in trial mode. |
| <a name="output_name"></a> [name](#output\_name) | n/a |
| <a name="output_ssh"></a> [ssh](#output\_ssh) | n/a |
| <a name="output_zone"></a> [zone](#output\_zone) | n/a |
<!-- END_TF_DOCS -->
