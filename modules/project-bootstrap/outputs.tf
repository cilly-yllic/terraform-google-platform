output "project_id" {
  description = "The project ID"
  value       = module.project.project_id
}

output "project_number" {
  description = "The numeric identifier of the project"
  value       = module.project.project_number
}

output "terraform_service_account_id" {
  description = "The Terraform service account ID"
  value       = module.service_account.id
}

output "terraform_service_account_email" {
  description = "The Terraform service account email"
  value       = module.service_account.email
}

output "workload_identity_pool_id" {
  description = "The Workload Identity Pool ID (pass-through for downstream modules)"
  value       = var.workload_identity_pool_id
}

output "workload_identity_provider_id" {
  description = "The Workload Identity Provider ID (pass-through for downstream modules)"
  value       = var.workload_identity_provider_id
}

output "project_iam_members" {
  description = "Map of IAM role to member binding for the Terraform SA"
  value       = module.iam.project_iam_members
}

output "wif_principal" {
  description = "The Terraform Cloud Workload Identity Federation principal used for the SA binding (null when tfc_workspace_name is not set)"
  value       = module.iam.wif_principal
}

output "github_wif_principals" {
  description = "Map of GitHub Actions subject to the Workload Identity Federation principal bound to the Terraform SA"
  value       = module.iam.github_wif_principals
}

output "state_bucket_name" {
  description = "Name of the Terraform state bucket (null when create_state_bucket is false)"
  value       = var.create_state_bucket ? google_storage_bucket.state[0].name : null
}

output "plan_service_account_email" {
  description = "Email of the read-only plan SA (null when github_actions_plan_subjects is empty)"
  value       = local.create_plan_sa ? module.plan_service_account[0].email : null
}

output "github_plan_wif_principals" {
  description = "Map of GitHub Actions subject to the Workload Identity Federation principal bound to the read-only plan SA"
  value       = local.create_plan_sa ? module.plan_iam[0].github_wif_principals : {}
}
