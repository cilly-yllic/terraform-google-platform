# 読むだけの plan 用 SA の権限と、GitHub Actions のジョブからの成り代わりの許可。
# 束縛の形は ../iam (terraform の SA) と同じ (provider の attribute に OIDC の sub が入る前提)
locals {
  pool_path = "principalSet://iam.googleapis.com/projects/${var.bootstrap_project_number}/locations/global/workloadIdentityPools/${var.workload_identity_pool_id}"

  github_principals = {
    for subject in var.github_actions_subjects :
    subject => "${local.pool_path}/attribute.${var.github_actions_subject_attribute}/${subject}"
  }
}

resource "google_project_iam_member" "plan_sa" {
  for_each = toset(var.project_roles)

  project = var.project_id
  role    = each.value
  member  = "serviceAccount:${var.service_account_email}"
}

resource "google_service_account_iam_member" "github_workload_identity_user" {
  for_each = local.github_principals

  service_account_id = var.service_account_name
  role               = "roles/iam.workloadIdentityUser"
  member             = each.value
}
