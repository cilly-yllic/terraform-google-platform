module "project" {
  source = "./modules/project"

  project_id         = var.project_id
  project_name       = var.project_name
  org_id             = var.org_id
  folder_id          = var.folder_id
  billing_account_id = var.billing_account_id
  labels             = var.labels
  deletion_policy    = var.deletion_policy
}

# ---------------------------------------------------------------------------
# ターゲットプロジェクトの最小 API 有効化
#
# SA をターゲット内に作る (modules/service-account) には iam.googleapis.com が
# 必須。serviceusage / cloudresourcemanager は新規 project でも既定で有効な
# ことが多いが、明示的に有効化して以降の API 操作の前提を固める。
# firebase 等その他の API は後段 (firebase-project-platform) で有効化するので
# ここでは「SA を作るための最小限」に留める。
# 実行者は project-factory SA (org/folder 権限) なので、作成直後の project に
# 対して API 有効化できる (要 serviceusage.serviceUsageAdmin 相当 / 通常は
# project 作成者に付く owner で充足)。
# ---------------------------------------------------------------------------

resource "google_project_service" "bootstrap" {
  for_each = toset([
    "iam.googleapis.com",
    "serviceusage.googleapis.com",
    "cloudresourcemanager.googleapis.com",
  ])
  project                    = module.project.project_id
  service                    = each.value
  disable_on_destroy         = false
  disable_dependent_services = false

  # 変数どうしの組み合わせは variable の validation では見られない (Terraform 1.9 未満) ので、ここで確かめる
  lifecycle {
    precondition {
      condition     = var.tfc_workspace_name != null || length(var.github_actions_subjects) > 0
      error_message = "At least one of tfc_workspace_name or github_actions_subjects must be set, otherwise nothing can impersonate the Terraform SA."
    }
    precondition {
      condition     = length(var.github_actions_plan_subjects) == 0 || var.plan_service_account_id != null
      error_message = "github_actions_plan_subjects requires plan_service_account_id."
    }
    precondition {
      condition     = length(setintersection(toset(var.github_actions_plan_subjects), toset(var.github_actions_subjects))) == 0
      error_message = "A subject must not be in both github_actions_subjects and github_actions_plan_subjects (the plan SA exists so that the plan subject cannot reach the Terraform SA)."
    }
    precondition {
      condition     = var.plan_service_account_id == null || var.plan_service_account_id != var.terraform_service_account_id
      error_message = "plan_service_account_id must differ from terraform_service_account_id."
    }
  }
}

module "service_account" {
  source = "./modules/service-account"

  # SA はターゲットプロジェクト内に作る (infra への SA 集中を回避)。
  project_id         = module.project.project_id
  service_account_id = var.terraform_service_account_id

  # SA 作成は iam API 有効化が前提
  depends_on = [google_project_service.bootstrap]
}

module "iam" {
  source = "./modules/iam"

  project_id                = module.project.project_id
  service_account_email     = module.service_account.email
  service_account_name      = module.service_account.name
  bootstrap_project_number  = var.bootstrap_project_number
  workload_identity_pool_id = var.workload_identity_pool_id
  tfc_workspace_name        = var.tfc_workspace_name

  github_actions_subjects          = var.github_actions_subjects
  github_actions_subject_attribute = var.github_actions_subject_attribute
}

# ---------------------------------------------------------------------------
# Terraform state bucket (create_state_bucket = true のときだけ)
#
# そのプロジェクトの terraform の state を、そのプロジェクトの中に置くためのバケット。
# force_destroy = false なので、state が残っている間はバケットを消せない (project ごと消すときも
# 先に中身を片付ける必要がある)。scripts/bootstrap.sh の state-bucket と同じ設定にそろえる。
# ---------------------------------------------------------------------------

locals {
  state_bucket_name      = coalesce(var.state_bucket_name, "${var.project_id}-tfstate")
  state_bucket_lifecycle = var.state_bucket_noncurrent_days > 0 && var.state_bucket_num_newer_versions > 0
}

resource "google_project_service" "state_bucket" {
  count = var.create_state_bucket ? 1 : 0

  project                    = module.project.project_id
  service                    = "storage.googleapis.com"
  disable_on_destroy         = false
  disable_dependent_services = false
}

resource "google_storage_bucket" "state" {
  count = var.create_state_bucket ? 1 : 0

  project                     = module.project.project_id
  name                        = local.state_bucket_name
  location                    = var.state_bucket_location
  storage_class               = "STANDARD"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = false
  labels                      = var.labels

  versioning {
    enabled = true
  }

  soft_delete_policy {
    retention_duration_seconds = var.state_bucket_soft_delete_days * 86400
  }

  # 古い版は「noncurrent になって N 日たち、かつ新しい版が M 以上ある」ものだけ消す (1 つの規則の AND)。
  # 今の版 (live) は消さない
  dynamic "lifecycle_rule" {
    for_each = local.state_bucket_lifecycle ? [1] : []
    content {
      action {
        type = "Delete"
      }
      condition {
        with_state                 = "ARCHIVED"
        days_since_noncurrent_time = var.state_bucket_noncurrent_days
        num_newer_versions         = var.state_bucket_num_newer_versions
      }
    }
  }

  lifecycle {
    # 片方だけ 0 にすると、もう片方の条件だけで古い版が消える。両方 0 (全部残す) か両方正の数に限る
    precondition {
      condition     = (var.state_bucket_noncurrent_days == 0) == (var.state_bucket_num_newer_versions == 0)
      error_message = "Set both state_bucket_noncurrent_days and state_bucket_num_newer_versions to 0 (keep every version), or both to positive numbers."
    }
  }

  depends_on = [google_project_service.state_bucket]
}

resource "google_storage_bucket_iam_member" "state_terraform_sa" {
  count = var.create_state_bucket ? 1 : 0

  bucket = google_storage_bucket.state[0].name
  role   = "roles/storage.objectAdmin"
  member = "serviceAccount:${module.service_account.email}"
}

# ---------------------------------------------------------------------------
# Read-only plan SA (github_actions_plan_subjects が空でないときだけ)
#
# 承認なしで plan を見せるための、読むだけの SA。apply は承認つきのジョブが terraform の SA で行う。
# state は読むだけ (bucket の objectViewer) なので、plan は -lock=false で動かす前提。
# ---------------------------------------------------------------------------

locals {
  create_plan_sa = length(var.github_actions_plan_subjects) > 0
}

module "plan_service_account" {
  source = "./modules/service-account"
  count  = local.create_plan_sa ? 1 : 0

  project_id         = module.project.project_id
  service_account_id = var.plan_service_account_id
  display_name       = "Terraform plan (read-only) SA for ${var.plan_service_account_id}"

  depends_on = [google_project_service.bootstrap]
}

module "plan_iam" {
  source = "./modules/plan-iam"
  count  = local.create_plan_sa ? 1 : 0

  project_id                       = module.project.project_id
  service_account_email            = module.plan_service_account[0].email
  service_account_name             = module.plan_service_account[0].name
  project_roles                    = var.plan_project_roles
  bootstrap_project_number         = var.bootstrap_project_number
  workload_identity_pool_id        = var.workload_identity_pool_id
  github_actions_subjects          = var.github_actions_plan_subjects
  github_actions_subject_attribute = var.github_actions_subject_attribute
}

resource "google_storage_bucket_iam_member" "state_plan_sa" {
  count = var.create_state_bucket && local.create_plan_sa ? 1 : 0

  bucket = google_storage_bucket.state[0].name
  role   = "roles/storage.objectViewer"
  member = "serviceAccount:${module.plan_service_account[0].email}"
}
