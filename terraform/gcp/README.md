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
| [google_compute_firewall.web](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/compute_firewall) | resource |
| [google_compute_instance.main](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/compute_instance) | resource |
| [google_compute_network.main](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/compute_network) | resource |
| [google_compute_subnetwork.main](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/compute_subnetwork) | resource |
| [google_project_service.required](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/project_service) | resource |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_free_tier"></a> [free\_tier](#input\_free\_tier) | The one switch. false = trial credit: e2-medium, 40 GB pd-balanced, public IPv4.<br/>true  = Always Free: e2-micro, 30 GB pd-standard, no IPv4 (internet over the free IPv6). | `bool` | `false` | no |
| <a name="input_image"></a> [image](#input\_image) | Boot image family (ubuntu-os-cloud/ubuntu-2404-lts-amd64 by default). | `string` | `"ubuntu-os-cloud/ubuntu-2404-lts-amd64"` | no |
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
| <a name="output_ssh"></a> [ssh](#output\_ssh) | n/a |
<!-- END_TF_DOCS -->
