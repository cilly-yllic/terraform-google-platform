# default_compute_sa.self_roles の回帰テスト (mock provider のみ、認証不要)。
#   cd modules/firebase-project-platform
#   terraform init -backend=false && terraform test

mock_provider "google" {}
mock_provider "google-beta" {}

# module の time_sleep.api_propagation (既定 120s) を本当に待たないように、time も mock にする
# (apply の run ごとに 120s 待ち、CI の terraform test が 14 分かかっていた)。
mock_provider "time" {}

# data.google_project は google_project_service.base に依存するため、空の state からの plan では
# 読まれず SA email が unknown になる (新規 project の作成を待つための挙動)。付与先を検証する
# run は mock 上で apply する。
override_data {
  target = data.google_project.this
  values = {
    number = "123456789012"
  }
}

variables {
  project_id = "test-project"
}

run "self_roles_omitted_creates_nothing" {
  command = plan

  assert {
    condition     = length(google_service_account_iam_member.default_compute_self) == 0
    error_message = "未指定なのに default_compute_self が作られている (既存 plan に差分が出る)"
  }

  assert {
    condition     = length(data.google_project.this) == 0
    error_message = "未指定なのに google_project data を取得している (既存 plan に差分が出る)"
  }
}

# 既存構成 (cloud_functions 有効、self roles 未指定) に新リソースが増えないこと
run "self_roles_omitted_with_cloud_functions_creates_nothing" {
  command = plan

  variables {
    cloud_functions = true
  }

  assert {
    condition     = length(google_service_account_iam_member.default_compute_self) == 0
    error_message = "cloud_functions 有効・self roles 未指定なのに default_compute_self が作られている"
  }

  assert {
    condition     = !contains(local.all_apis, "iamcredentials.googleapis.com")
    error_message = "self roles 未指定なのに iamcredentials API が有効化対象に入っている"
  }
}

run "self_roles_bind_to_compute_sa_itself" {
  command = apply

  variables {
    default_compute_sa = {
      roles      = ["roles/secretmanager.secretAccessor"]
      self_roles = ["roles/iam.serviceAccountTokenCreator"]
    }
  }

  assert {
    condition = (
      google_service_account_iam_member.default_compute_self["roles/iam.serviceAccountTokenCreator"].service_account_id
      == "projects/test-project/serviceAccounts/123456789012-compute@developer.gserviceaccount.com"
    )
    error_message = "role の付与先が既定 compute SA 自身になっていない"
  }

  assert {
    condition = (
      google_service_account_iam_member.default_compute_self["roles/iam.serviceAccountTokenCreator"].member
      == "serviceAccount:123456789012-compute@developer.gserviceaccount.com"
    )
    error_message = "member が既定 compute SA になっていない"
  }

  # project-level には付与しない (他 SA への署名権限を増やさない)
  assert {
    condition     = keys(google_project_iam_member.default_compute_extra) == ["roles/secretmanager.secretAccessor"]
    error_message = "self roles が project-level binding に混入している"
  }

  assert {
    condition     = contains(local.all_apis, "iamcredentials.googleapis.com")
    error_message = "self roles 指定時に iamcredentials API が有効化対象に入っていない"
  }
}
