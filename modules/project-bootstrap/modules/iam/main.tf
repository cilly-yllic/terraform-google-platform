locals {
  # per-env terraform SA はターゲットプロジェクト専用 (1 project = 1 service-env)
  # なので owner で閉じる。firebase-project-platform モジュールが作る
  # google_firebase_project / Firestore / Storage / Hosting 等を作成するには
  # firebase.admin 等が必要で、個別列挙だと機能追加のたびに権限漏れを起こす。
  # プロジェクト単位で隔離されている前提なので owner が素直 (旧:
  # projectIamAdmin / serviceUsageAdmin / serviceAccountAdmin の 3 ロールは
  # owner に内包される)。
  project_roles = toset([
    "roles/owner",
  ])

  pool_path = "principalSet://iam.googleapis.com/projects/${var.bootstrap_project_number}/locations/global/workloadIdentityPools/${var.workload_identity_pool_id}"

  # Terraform Cloud の workspace から成り代わる (tfc_workspace_name を指定したときだけ)
  wif_principal = var.tfc_workspace_name == null ? null : "${local.pool_path}/attribute.terraform_workspace/${var.tfc_workspace_name}"

  # GitHub Actions のジョブから成り代わる。provider の attribute (既定 factory_subject) に、OIDC の sub
  # (例: repo:OWNER/REPO:environment:NAME) が入る前提。bootstrap スクリプトの github-actions モードが作る
  # provider は、pull_request 系のイベントでは sub の代わりに "pull_request" を入れるので、PR のジョブは
  # ここに並べた sub に一致しない
  github_principals = {
    for subject in var.github_actions_subjects :
    subject => "${local.pool_path}/attribute.${var.github_actions_subject_attribute}/${subject}"
  }
}

resource "google_project_iam_member" "terraform_sa" {
  for_each = local.project_roles

  project = var.project_id
  role    = each.value
  member  = "serviceAccount:${var.service_account_email}"
}

resource "google_service_account_iam_member" "workload_identity_user" {
  count = var.tfc_workspace_name == null ? 0 : 1

  service_account_id = var.service_account_name
  role               = "roles/iam.workloadIdentityUser"
  member             = local.wif_principal
}

# count を付ける前のアドレスから移す (既存の state をそのまま使う)
moved {
  from = google_service_account_iam_member.workload_identity_user
  to   = google_service_account_iam_member.workload_identity_user[0]
}

resource "google_service_account_iam_member" "github_workload_identity_user" {
  for_each = local.github_principals

  service_account_id = var.service_account_name
  role               = "roles/iam.workloadIdentityUser"
  member             = each.value
}
