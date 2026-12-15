output "project_iam_members" {
  description = "Map of IAM role to member binding"
  value       = { for role, member in google_project_iam_member.terraform_sa : role => member.member }
}

output "wif_principal" {
  description = "The Terraform Cloud Workload Identity Federation principal (null when tfc_workspace_name is not set)"
  value       = local.wif_principal
}

output "github_wif_principals" {
  description = "Map of GitHub Actions subject to Workload Identity Federation principal"
  value       = local.github_principals
}
