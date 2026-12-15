# terraform の SA に成り代われる相手 (Terraform Cloud / GitHub Actions) と、state 用バケットのテスト
# (mock provider のみ、認証不要)。
#   cd modules/project-bootstrap
#   terraform init -backend=false && terraform test

mock_provider "google" {
  mock_resource "google_service_account" {
    defaults = {
      email = "terraform-svc-prd@svc-prd-001.iam.gserviceaccount.com"
      name  = "projects/svc-prd-001/serviceAccounts/terraform-svc-prd@svc-prd-001.iam.gserviceaccount.com"
    }
  }
  mock_resource "google_project" {
    defaults = {
      project_id = "svc-prd-001"
    }
  }
}

variables {
  project_id                    = "svc-prd-001"
  project_name                  = "svc-prd-001"
  billing_account_id            = "000000-000000-000000"
  terraform_service_account_id  = "terraform-svc-prd"
  folder_id                     = "123456789012"
  bootstrap_project_id          = "infra-bootstrap"
  bootstrap_project_number      = "111111111111"
  workload_identity_pool_id     = "pool"
  workload_identity_provider_id = "provider"
}

# 既存の使い方 (Terraform Cloud だけ) は今までどおり 1 つの束縛になり、バケットは作らない
run "tfc_only_keeps_previous_behavior" {
  command = plan

  variables {
    tfc_workspace_name = "svc-prd"
  }

  assert {
    condition     = output.wif_principal != null
    error_message = "Terraform Cloud の束縛が無い"
  }

  assert {
    condition     = output.wif_principal == "principalSet://iam.googleapis.com/projects/111111111111/locations/global/workloadIdentityPools/pool/attribute.terraform_workspace/svc-prd"
    error_message = "Terraform Cloud の principalSet が今までと違う"
  }

  assert {
    condition     = length(output.github_wif_principals) == 0
    error_message = "指定していないのに GitHub Actions の束縛がある"
  }

  assert {
    condition     = length(google_storage_bucket.state) == 0 && length(google_project_service.state_bucket) == 0
    error_message = "既定でバケットが作られている"
  }

  assert {
    condition     = output.state_bucket_name == null
    error_message = "バケットを作らないのに state_bucket_name が null でない"
  }
}

# GitHub Actions だけ: subject ごとに束縛を作り、Terraform Cloud の束縛は作らない
run "github_actions_only" {
  command = plan

  variables {
    github_actions_subjects = [
      "repo:OWNER/infra:environment:tf-prd",
      "repo:OWNER/infra:environment:tf-prd-plan",
    ]
  }

  assert {
    condition     = output.wif_principal == null
    error_message = "tfc_workspace_name が null なのに Terraform Cloud の束縛がある"
  }

  assert {
    condition     = length(output.github_wif_principals) == 2
    error_message = "GitHub Actions の束縛が subject の数だけない"
  }

  assert {
    condition     = output.github_wif_principals["repo:OWNER/infra:environment:tf-prd"] == "principalSet://iam.googleapis.com/projects/111111111111/locations/global/workloadIdentityPools/pool/attribute.factory_subject/repo:OWNER/infra:environment:tf-prd"
    error_message = "GitHub Actions の principalSet の形が違う"
  }

  assert {
    condition     = output.wif_principal == null
    error_message = "Terraform Cloud を使わないのに wif_principal がある"
  }
}

# attribute の名前を変えられる
run "github_actions_custom_attribute" {
  command = plan

  variables {
    github_actions_subjects          = ["repo:OWNER/infra:environment:tf-dev"]
    github_actions_subject_attribute = "gha_subject"
  }

  assert {
    condition     = output.github_wif_principals["repo:OWNER/infra:environment:tf-dev"] == "principalSet://iam.googleapis.com/projects/111111111111/locations/global/workloadIdentityPools/pool/attribute.gha_subject/repo:OWNER/infra:environment:tf-dev"
    error_message = "github_actions_subject_attribute が principalSet に反映されていない"
  }
}

# 移行の途中は両方を並べられる
run "both_runners_during_migration" {
  command = plan

  variables {
    tfc_workspace_name      = "svc-prd"
    github_actions_subjects = ["repo:OWNER/infra:environment:tf-prd"]
  }

  assert {
    condition     = output.wif_principal != null && length(output.github_wif_principals) == 1
    error_message = "両方を指定したときに束縛が 1 つずつにならない"
  }
}

# 成り代われる相手が無い設定は止める
run "rejects_no_impersonator" {
  command = plan

  expect_failures = [
    google_project_service.bootstrap,
  ]
}

# PR のジョブ (pull_request に写される) や形の違う subject は受け付けない
run "rejects_pull_request_subject" {
  command = plan

  variables {
    github_actions_subjects = ["repo:OWNER/infra:pull_request"]
  }

  expect_failures = [var.github_actions_subjects]
}

run "rejects_malformed_subject" {
  command = plan

  variables {
    github_actions_subjects = ["repo:OWNER/infra environment"]
  }

  expect_failures = [var.github_actions_subjects]
}

# リポジトリで始まらない subject は、同じ owner のほかのリポジトリでも作れうるので受け付けない
run "rejects_non_repository_first_subject" {
  command = plan

  variables {
    github_actions_subjects = ["workflow:deploy:environment:tf-prd"]
  }

  expect_failures = [var.github_actions_subjects]
}

# 不変の ID 入りの subject は受け付ける
run "accepts_immutable_id_subject" {
  command = plan

  variables {
    github_actions_subjects = ["repo:OWNER@123/infra@456:environment:tf-prd"]
  }

  assert {
    condition     = length(output.github_wif_principals) == 1
    error_message = "不変の ID 入りの subject が受け付けられていない"
  }
}

run "rejects_duplicate_subjects" {
  command = plan

  variables {
    github_actions_subjects = ["repo:OWNER/infra:environment:tf-prd", "repo:OWNER/infra:environment:tf-prd"]
  }

  expect_failures = [var.github_actions_subjects]
}

# state 用バケット: 既定の名前・設定と、terraform の SA だけへの objectAdmin
run "state_bucket_defaults" {
  # SA の email は apply の後に決まるので、mock 上で apply する
  command = apply

  variables {
    github_actions_subjects = ["repo:OWNER/infra:environment:tf-prd"]
    create_state_bucket     = true
  }

  assert {
    condition     = google_storage_bucket.state[0].name == "svc-prd-001-tfstate"
    error_message = "既定のバケット名が <project_id>-tfstate でない"
  }

  assert {
    condition     = google_storage_bucket.state[0].location == "asia-northeast1" && google_storage_bucket.state[0].uniform_bucket_level_access && google_storage_bucket.state[0].public_access_prevention == "enforced" && google_storage_bucket.state[0].force_destroy == false
    error_message = "バケットの基本の設定が違う"
  }

  assert {
    condition     = google_storage_bucket.state[0].versioning[0].enabled
    error_message = "版の履歴が有効でない"
  }

  assert {
    condition     = google_storage_bucket.state[0].soft_delete_policy[0].retention_duration_seconds == 2592000
    error_message = "soft delete が 30 日でない"
  }

  assert {
    condition = (
      length(google_storage_bucket.state[0].lifecycle_rule) == 1 &&
      one([for c in one(google_storage_bucket.state[0].lifecycle_rule).condition : c.days_since_noncurrent_time]) == 90 &&
      one([for c in one(google_storage_bucket.state[0].lifecycle_rule).condition : c.num_newer_versions]) == 20 &&
      one([for c in one(google_storage_bucket.state[0].lifecycle_rule).condition : c.with_state]) == "ARCHIVED"
    )
    error_message = "古い版の片付けが 1 つの規則 (90 日 AND 20 版) になっていない"
  }

  assert {
    condition     = google_storage_bucket_iam_member.state_terraform_sa[0].role == "roles/storage.objectAdmin" && google_storage_bucket_iam_member.state_terraform_sa[0].member == "serviceAccount:terraform-svc-prd@svc-prd-001.iam.gserviceaccount.com"
    error_message = "terraform の SA に objectAdmin が付いていない"
  }

  assert {
    condition     = google_project_service.state_bucket[0].service == "storage.googleapis.com"
    error_message = "storage の API を有効にしていない"
  }
}

run "state_bucket_custom_without_lifecycle" {
  # SA の email は apply の後に決まるので、mock 上で apply する
  command = apply

  variables {
    github_actions_subjects         = ["repo:OWNER/infra:environment:tf-prd"]
    create_state_bucket             = true
    state_bucket_name               = "custom-state"
    state_bucket_location           = "US"
    state_bucket_soft_delete_days   = 0
    state_bucket_noncurrent_days    = 0
    state_bucket_num_newer_versions = 0
  }

  assert {
    condition     = google_storage_bucket.state[0].name == "custom-state" && google_storage_bucket.state[0].location == "US"
    error_message = "名前・場所の指定が反映されていない"
  }

  assert {
    condition     = length(google_storage_bucket.state[0].lifecycle_rule) == 0
    error_message = "両方 0 なのに片付けの規則がある"
  }

  assert {
    condition     = google_storage_bucket.state[0].soft_delete_policy[0].retention_duration_seconds == 0
    error_message = "soft delete を 0 にできていない"
  }
}

run "rejects_invalid_soft_delete_days" {
  command = plan

  variables {
    github_actions_subjects       = ["repo:OWNER/infra:environment:tf-prd"]
    create_state_bucket           = true
    state_bucket_soft_delete_days = 3
  }

  expect_failures = [var.state_bucket_soft_delete_days]
}

run "rejects_only_one_lifecycle_zero" {
  command = plan

  variables {
    github_actions_subjects      = ["repo:OWNER/infra:environment:tf-prd"]
    create_state_bucket          = true
    state_bucket_noncurrent_days = 0
  }

  expect_failures = [google_storage_bucket.state]
}

run "rejects_fractional_lifecycle" {
  command = plan

  variables {
    github_actions_subjects         = ["repo:OWNER/infra:environment:tf-prd"]
    create_state_bucket             = true
    state_bucket_num_newer_versions = 2.5
  }

  expect_failures = [var.state_bucket_num_newer_versions]
}

# 出力は入力だけで決まり、plan の時点で分かる (使う側が plan 中の式に使える)
run "outputs_known_at_plan" {
  command = plan

  variables {
    tfc_workspace_name      = "svc-prd"
    github_actions_subjects = ["repo:OWNER/infra:environment:tf-prd"]
  }

  assert {
    condition     = output.wif_principal == "principalSet://iam.googleapis.com/projects/111111111111/locations/global/workloadIdentityPools/pool/attribute.terraform_workspace/svc-prd" && length(output.github_wif_principals) == 1
    error_message = "出力が plan の時点で決まっていない"
  }
}

# 読むだけの plan 用 SA (github_actions_plan_subjects を書いたときだけ)
run "no_plan_sa_by_default" {
  command = plan

  variables {
    github_actions_subjects = ["repo:OWNER/infra:environment:tf-prd"]
    create_state_bucket     = true
  }

  assert {
    condition     = length(module.plan_service_account) == 0 && length(module.plan_iam) == 0 && length(google_storage_bucket_iam_member.state_plan_sa) == 0
    error_message = "指定していないのに plan 用の SA ができる"
  }

  assert {
    condition     = output.plan_service_account_email == null && length(output.github_plan_wif_principals) == 0
    error_message = "plan 用の SA の出力が空でない"
  }
}

run "plan_sa_with_state_bucket" {
  command = plan

  variables {
    github_actions_subjects      = ["repo:OWNER/infra:environment:tf-prd"]
    github_actions_plan_subjects = ["repo:OWNER/infra:environment:tf-prd-plan"]
    plan_service_account_id      = "tfplan-svc-prd"
    create_state_bucket          = true
  }

  assert {
    condition     = length(module.plan_service_account) == 1 && length(module.plan_iam) == 1
    error_message = "plan 用の SA ができていない"
  }

  assert {
    condition     = toset(keys(module.plan_iam[0].github_wif_principals)) == toset(["repo:OWNER/infra:environment:tf-prd-plan"])
    error_message = "plan 用の SA の成り代わりの相手が違う"
  }

  assert {
    condition     = module.plan_iam[0].github_wif_principals["repo:OWNER/infra:environment:tf-prd-plan"] == "principalSet://iam.googleapis.com/projects/111111111111/locations/global/workloadIdentityPools/pool/attribute.factory_subject/repo:OWNER/infra:environment:tf-prd-plan"
    error_message = "plan 用の SA の principalSet が違う"
  }

  assert {
    condition     = length(google_storage_bucket_iam_member.state_plan_sa) == 1 && google_storage_bucket_iam_member.state_plan_sa[0].role == "roles/storage.objectViewer"
    error_message = "plan 用の SA が state を読むだけの権限になっていない"
  }

  assert {
    condition     = toset(keys(module.iam.github_wif_principals)) == toset(["repo:OWNER/infra:environment:tf-prd"])
    error_message = "terraform の SA の成り代わりの相手が変わった"
  }

  assert {
    condition     = toset(keys(module.plan_iam[0].project_iam_members)) == toset(["roles/viewer", "roles/iam.securityReviewer"])
    error_message = "plan 用の SA の既定のロールが違う"
  }
}

run "plan_sa_without_state_bucket" {
  command = plan

  variables {
    github_actions_subjects      = ["repo:OWNER/infra:environment:tf-prd"]
    github_actions_plan_subjects = ["repo:OWNER/infra:environment:tf-prd-plan"]
    plan_service_account_id      = "tfplan-svc-prd"
  }

  assert {
    condition     = length(google_storage_bucket_iam_member.state_plan_sa) == 0
    error_message = "バケットが無いのに state を読む権限がある"
  }
}

run "rejects_plan_subjects_without_sa_id" {
  command = plan

  variables {
    github_actions_subjects      = ["repo:OWNER/infra:environment:tf-prd"]
    github_actions_plan_subjects = ["repo:OWNER/infra:environment:tf-prd-plan"]
  }

  expect_failures = [google_project_service.bootstrap]
}

run "rejects_subject_in_both_lists" {
  command = plan

  variables {
    github_actions_subjects      = ["repo:OWNER/infra:environment:tf-prd"]
    github_actions_plan_subjects = ["repo:OWNER/infra:environment:tf-prd"]
    plan_service_account_id      = "tfplan-svc-prd"
  }

  expect_failures = [google_project_service.bootstrap]
}

run "rejects_plan_sa_same_as_terraform_sa" {
  command = plan

  variables {
    github_actions_subjects      = ["repo:OWNER/infra:environment:tf-prd"]
    github_actions_plan_subjects = ["repo:OWNER/infra:environment:tf-prd-plan"]
    plan_service_account_id      = "terraform-svc-prd"
  }

  expect_failures = [google_project_service.bootstrap]
}

run "rejects_write_roles_for_plan_sa" {
  command = plan

  variables {
    github_actions_subjects      = ["repo:OWNER/infra:environment:tf-prd"]
    github_actions_plan_subjects = ["repo:OWNER/infra:environment:tf-prd-plan"]
    plan_service_account_id      = "tfplan-svc-prd"
    plan_project_roles           = ["roles/viewer", "roles/storage.objectAdmin"]
  }

  expect_failures = [var.plan_project_roles]
}

run "rejects_editor_for_plan_sa" {
  command = plan

  variables {
    github_actions_subjects      = ["repo:OWNER/infra:environment:tf-prd"]
    github_actions_plan_subjects = ["repo:OWNER/infra:environment:tf-prd-plan"]
    plan_service_account_id      = "tfplan-svc-prd"
    plan_project_roles           = ["roles/editor"]
  }

  expect_failures = [var.plan_project_roles]
}

run "rejects_pull_request_plan_subject" {
  command = plan

  variables {
    github_actions_subjects      = ["repo:OWNER/infra:environment:tf-prd"]
    github_actions_plan_subjects = ["repo:OWNER/infra:pull_request"]
    plan_service_account_id      = "tfplan-svc-prd"
  }

  expect_failures = [var.github_actions_plan_subjects]
}

run "rejects_plan_role_token_creator" {
  command = plan

  variables {
    github_actions_subjects      = ["repo:OWNER/infra:environment:tf-prd"]
    github_actions_plan_subjects = ["repo:OWNER/infra:environment:tf-prd-plan"]
    plan_service_account_id      = "tfplan-svc-prd"
    plan_project_roles           = ["roles/iam.serviceAccountTokenCreator"]
  }

  expect_failures = [var.plan_project_roles]
}

run "rejects_plan_role_wif_user" {
  command = plan

  variables {
    github_actions_subjects      = ["repo:OWNER/infra:environment:tf-prd"]
    github_actions_plan_subjects = ["repo:OWNER/infra:environment:tf-prd-plan"]
    plan_service_account_id      = "tfplan-svc-prd"
    plan_project_roles           = ["roles/iam.workloadIdentityUser"]
  }

  expect_failures = [var.plan_project_roles]
}

run "rejects_plan_role_sa_user" {
  command = plan

  variables {
    github_actions_subjects      = ["repo:OWNER/infra:environment:tf-prd"]
    github_actions_plan_subjects = ["repo:OWNER/infra:environment:tf-prd-plan"]
    plan_service_account_id      = "tfplan-svc-prd"
    plan_project_roles           = ["roles/iam.serviceAccountUser"]
  }

  expect_failures = [var.plan_project_roles]
}

run "rejects_plan_role_non_admin_write" {
  command = plan

  variables {
    github_actions_subjects      = ["repo:OWNER/infra:environment:tf-prd"]
    github_actions_plan_subjects = ["repo:OWNER/infra:environment:tf-prd-plan"]
    plan_service_account_id      = "tfplan-svc-prd"
    plan_project_roles           = ["roles/run.developer"]
  }

  expect_failures = [var.plan_project_roles]
}

run "rejects_plan_role_project_custom" {
  command = plan

  variables {
    github_actions_subjects      = ["repo:OWNER/infra:environment:tf-prd"]
    github_actions_plan_subjects = ["repo:OWNER/infra:environment:tf-prd-plan"]
    plan_service_account_id      = "tfplan-svc-prd"
    plan_project_roles           = ["projects/p/roles/myViewer"]
  }

  expect_failures = [var.plan_project_roles]
}

run "rejects_plan_role_org_custom" {
  command = plan

  variables {
    github_actions_subjects      = ["repo:OWNER/infra:environment:tf-prd"]
    github_actions_plan_subjects = ["repo:OWNER/infra:environment:tf-prd-plan"]
    plan_service_account_id      = "tfplan-svc-prd"
    plan_project_roles           = ["organizations/123/roles/viewer"]
  }

  expect_failures = [var.plan_project_roles]
}

run "rejects_plan_role_empty" {
  command = plan

  variables {
    github_actions_subjects      = ["repo:OWNER/infra:environment:tf-prd"]
    github_actions_plan_subjects = ["repo:OWNER/infra:environment:tf-prd-plan"]
    plan_service_account_id      = "tfplan-svc-prd"
    plan_project_roles           = []
  }

  expect_failures = [var.plan_project_roles]
}

run "accepts_predefined_viewer_roles" {
  command = plan

  variables {
    github_actions_subjects      = ["repo:OWNER/infra:environment:tf-prd"]
    github_actions_plan_subjects = ["repo:OWNER/infra:environment:tf-prd-plan"]
    plan_service_account_id      = "tfplan-svc-prd"
    plan_project_roles           = ["roles/viewer", "roles/serviceusage.serviceUsageViewer", "roles/cloudasset.viewer"]
  }

  assert {
    condition     = length(module.plan_iam[0].project_iam_members) == 3
    error_message = "読むだけのロールが付いていない"
  }
}

run "rejects_plan_role_data_reader" {
  command = plan

  variables {
    github_actions_subjects      = ["repo:OWNER/infra:environment:tf-prd"]
    github_actions_plan_subjects = ["repo:OWNER/infra:environment:tf-prd-plan"]
    plan_service_account_id      = "tfplan-svc-prd"
    plan_project_roles           = ["roles/storage.objectViewer"]
  }

  expect_failures = [var.plan_project_roles]
}

run "accepts_firebaserules_viewer" {
  command = plan

  variables {
    github_actions_subjects      = ["repo:OWNER/infra:environment:tf-prd"]
    github_actions_plan_subjects = ["repo:OWNER/infra:environment:tf-prd-plan"]
    plan_service_account_id      = "tfplan-svc-prd"
    plan_project_roles           = ["roles/viewer", "roles/firebaserules.viewer"]
  }

  assert {
    condition     = length(module.plan_iam[0].project_iam_members) == 2
    error_message = "firebaserules.viewer が付いていない"
  }
}

run "rejects_duplicate_plan_roles" {
  command = plan

  variables {
    github_actions_subjects      = ["repo:OWNER/infra:environment:tf-prd"]
    github_actions_plan_subjects = ["repo:OWNER/infra:environment:tf-prd-plan"]
    plan_service_account_id      = "tfplan-svc-prd"
    plan_project_roles           = ["roles/viewer", "roles/viewer"]
  }

  expect_failures = [var.plan_project_roles]
}
