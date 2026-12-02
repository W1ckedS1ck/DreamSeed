<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.5, < 2.0 |
| <a name="requirement_google"></a> [google](#requirement\_google) | ~> 8.12 |
| <a name="requirement_http"></a> [http](#requirement\_http) | ~> 3.0 |
| <a name="requirement_random"></a> [random](#requirement\_random) | ~> 3.6 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_google"></a> [google](#provider\_google) | 8.12.0 |
| <a name="provider_http"></a> [http](#provider\_http) | 3.6.3 |
| <a name="provider_random"></a> [random](#provider\_random) | 3.9.1 |

## Modules

No modules.

## Resources

| Name | Type |
| ---- | ---- |
| [google_compute_firewall.ssh](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/compute_firewall) | resource |
| [google_compute_firewall.web](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/compute_firewall) | resource |
| [google_compute_instance.main](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/compute_instance) | resource |
| [google_compute_network.main](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/compute_network) | resource |
| [google_compute_subnetwork.main](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/compute_subnetwork) | resource |
| [google_project_service.required](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/project_service) | resource |
| [google_service_account.vm](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/service_account) | resource |
| [google_service_account_iam_member.deployer_act_as](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/service_account_iam_member) | resource |
| [random_id.sa](https://registry.terraform.io/providers/hashicorp/random/latest/docs/resources/id) | resource |
| [http_http.cf_ips_v4](https://registry.terraform.io/providers/hashicorp/http/latest/docs/data-sources/http) | data source |
| [http_http.cf_ips_v6](https://registry.terraform.io/providers/hashicorp/http/latest/docs/data-sources/http) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_allow_web"></a> [allow\_web](#input\_allow\_web) | Open 80/443 to Cloudflare's edge (the domain is the only way in, as on Hetzner). | `bool` | `true` | no |
| <a name="input_deployer_member"></a> [deployer\_member](#input\_deployer\_member) | IAM member that runs Terraform (e.g. "serviceAccount:ci@project.iam.gserviceaccount.com").<br/>GCE refuses to attach a service account to an instance unless the caller can act as it, so<br/>this principal gets roles/iam.serviceAccountUser on the runtime account — scoped to that one<br/>account instead of the whole project. Empty = no binding (the caller must already have it). | `string` | `""` | no |
| <a name="input_disk_size_gb"></a> [disk\_size\_gb](#input\_disk\_size\_gb) | Boot disk size. dev-hetz gives 40 GB; the free tier covers 30 GB of pd-standard. | `number` | `40` | no |
| <a name="input_disk_type"></a> [disk\_type](#input\_disk\_type) | pd-balanced matches what Hetzner gives you; pd-standard is the free-tier disk. | `string` | `"pd-balanced"` | no |
| <a name="input_environment"></a> [environment](#input\_environment) | Name used in resource names. Not an environment: this root is a sidecar (ADR-009). | `string` | `"gcp"` | no |
| <a name="input_image_family"></a> [image\_family](#input\_image\_family) | Same OS as dev-hetz, so the Ansible playbooks run unchanged. | `string` | `"ubuntu-2404-lts-amd64"` | no |
| <a name="input_image_project"></a> [image\_project](#input\_image\_project) | Project that publishes the image. | `string` | `"ubuntu-os-cloud"` | no |
| <a name="input_labels"></a> [labels](#input\_labels) | Extra labels merged into the defaults. | `map(string)` | `{}` | no |
| <a name="input_machine_type"></a> [machine\_type](#input\_machine\_type) | e2-medium = 2 vCPU / 4 GB, i.e. the same shape as the Hetzner cx23 that dev-hetz runs on,<br/>paid from the $300 trial credit (~$25-30/month). In January switch to e2-micro — the only<br/>Always Free machine (2 shared vCPU / 1 GB) — and drop the IPv4. | `string` | `"e2-medium"` | no |
| <a name="input_network_name"></a> [network\_name](#input\_network\_name) | Dedicated VPC (the default VPC allows SSH from anywhere and RDP — we do not use it). | `string` | `"dreamseed-gcp"` | no |
| <a name="input_project_id"></a> [project\_id](#input\_project\_id) | GCP project that owns the server (billing account must be linked). | `string` | n/a | yes |
| <a name="input_region"></a> [region](#input\_region) | Region for the network. The instance lives in one of its zones. | `string` | `"us-central1"` | no |
| <a name="input_ssh_key_path"></a> [ssh\_key\_path](#input\_ssh\_key\_path) | Local fallback when ssh\_public\_key is empty. Ignored in TFC/CI runs. | `string` | `"~/.ssh/Vitali.pub"` | no |
| <a name="input_ssh_public_key"></a> [ssh\_public\_key](#input\_ssh\_public\_key) | Public key CONTENT for var.ssh\_user. Set TF\_VAR\_ssh\_public\_key in the TFC workspace / CI —<br/>a TFC remote run has no access to your ~/.ssh, so a file path cannot work there.<br/>Empty = fall back to var.ssh\_key\_path (local runs only). | `string` | `""` | no |
| <a name="input_ssh_source_ranges"></a> [ssh\_source\_ranges](#input\_ssh\_source\_ranges) | Who may reach port 22. Default mirrors dev-hetz: open to the world, key-only auth,<br/>PermitRootLogin no — that is what makes `deploy.sh`, Ansible and a plain `ssh` work from<br/>both the Mac and a GitHub runner with no gcloud and no tunnel.<br/>Tighten to a CIDR, or to ["35.235.240.0/20"] for IAP-only, once the box stops being a throwaway. | `list(string)` | <pre>[<br/>  "0.0.0.0/0",<br/>  "::/0"<br/>]</pre> | no |
| <a name="input_ssh_user"></a> [ssh\_user](#input\_ssh\_user) | Linux user the playbooks expect (ansible\_user in the inventory). | `string` | `"ubuntu"` | no |
| <a name="input_subnet_cidr"></a> [subnet\_cidr](#input\_subnet\_cidr) | Subnet range for the instance. | `string` | `"10.80.0.0/24"` | no |
| <a name="input_zone"></a> [zone](#input\_zone) | Zone of the instance. | `string` | `"us-central1-a"` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_ansible_host"></a> [ansible\_host](#output\_ansible\_host) | n/a |
| <a name="output_ansible_user"></a> [ansible\_user](#output\_ansible\_user) | n/a |
| <a name="output_instance_name"></a> [instance\_name](#output\_instance\_name) | VM name (same convention as the Hetzner root: dreamseed-<environment>). |
| <a name="output_internal_ip"></a> [internal\_ip](#output\_internal\_ip) | n/a |
| <a name="output_ipv4"></a> [ipv4](#output\_ipv4) | Ephemeral external IPv4. It changes when the instance is stopped and started. |
| <a name="output_server_ip"></a> [server\_ip](#output\_server\_ip) | Alias kept for tooling/inventory that expects `server_ip`. |
| <a name="output_ssh"></a> [ssh](#output\_ssh) | Plain SSH — no gcloud needed locally or in CI. |
| <a name="output_zone"></a> [zone](#output\_zone) | n/a |
<!-- END_TF_DOCS -->
