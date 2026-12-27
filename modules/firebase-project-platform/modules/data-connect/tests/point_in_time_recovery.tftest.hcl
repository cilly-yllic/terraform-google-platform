# cloud_sql.point_in_time_recovery (時点を指定した復元) の回帰テスト (mock provider のみ、認証不要)。
#   cd modules/firebase-project-platform/modules/data-connect
#   terraform init -backend=false && terraform test

mock_provider "google" {}
mock_provider "google-beta" {}

variables {
  project          = "test-project"
  default_location = "asia-northeast1"
}

# 省略なら引数を渡さない (既存の instance に差分を出さない)
run "omitted_passes_nothing" {
  command = plan

  variables {
    services = [
      { service_id = "main", cloud_sql = { instance_id = "shared-fdc", database = "main" } },
    ]
  }

  assert {
    condition     = google_sql_database_instance.this["shared-fdc"].settings[0].backup_configuration[0].point_in_time_recovery_enabled == null
    error_message = "point_in_time_recovery を書いていないのに値が入っている"
  }
}

run "shared_instance_gets_pitr" {
  command = plan

  variables {
    services = [
      { service_id = "main", cloud_sql = { instance_id = "shared-fdc", database = "main", point_in_time_recovery = true } },
      { service_id = "jobs", cloud_sql = { instance_id = "shared-fdc", database = "jobs", point_in_time_recovery = true } },
    ]
  }

  assert {
    condition = (
      google_sql_database_instance.this["shared-fdc"].settings[0].backup_configuration[0].enabled &&
      google_sql_database_instance.this["shared-fdc"].settings[0].backup_configuration[0].point_in_time_recovery_enabled
    )
    error_message = "共有 instance で PITR が有効になっていない"
  }
}

# 片方だけ有効 → どちらを採るかが順番で変わるので止める
run "partial_across_shared_instance_fails" {
  command = plan

  variables {
    services = [
      { service_id = "main", cloud_sql = { instance_id = "shared-fdc", database = "main", point_in_time_recovery = true } },
      { service_id = "jobs", cloud_sql = { instance_id = "shared-fdc", database = "jobs" } },
    ]
  }

  expect_failures = [terraform_data.validate_cloud_sql_instance_consistency]
}
