output "github_wif_principals" {
  description = "Map of GitHub Actions subject to Workload Identity Federation principal"
  value       = local.github_principals
}

output "project_iam_members" {
  description = "Map of project role to member binding of the plan SA"
  value       = { for role, m in google_project_iam_member.plan_sa : role => m.member }
}
