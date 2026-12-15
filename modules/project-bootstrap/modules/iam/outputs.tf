output "project_iam_members" {
  description = "Map of IAM role to member binding"
  value       = { for role, member in google_project_iam_member.terraform_sa : role => member.member }
}

output "wif_principal" {
  description = "The Terraform Cloud Workload Identity Federation principal (null when tfc_workspace_name is not set)"
  value       = one(google_service_account_iam_member.workload_identity_user[*].member)
}

output "github_wif_principals" {
  description = "Map of GitHub Actions subject to Workload Identity Federation principal"
  value       = { for subject, binding in google_service_account_iam_member.github_workload_identity_user : subject => binding.member }
}
