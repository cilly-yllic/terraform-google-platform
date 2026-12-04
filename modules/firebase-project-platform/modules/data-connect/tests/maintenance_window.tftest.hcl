# cloud_sql.maintenance_window (Cloud SQL のメンテナンスの時間帯) の回帰テスト (mock provider のみ、認証不要)。
#   cd modules/firebase-project-platform/modules/data-connect
#   terraform init -backend=false && terraform test

mock_provider "google" {}
mock_provider "google-beta" {}

variables {
  project          = "test-project"
  default_location = "asia-northeast1"
}

# 省略なら block を出さない (既存の instance に差分を出さない)
run "omitted_has_no_window" {
  command = plan

  variables {
    services = [
      { service_id = "main", cloud_sql = { instance_id = "shared-fdc", database = "main" } },
    ]
  }

  assert {
    condition     = length(google_sql_database_instance.this["shared-fdc"].settings[0].maintenance_window) == 0
    error_message = "maintenance_window を書いていないのに block が出ている"
  }
}

# 共有 instance の全 service に同じ値 → 1 instance に 1 つの時間帯
run "shared_instance_gets_window" {
  command = plan

  variables {
    services = [
      {
        service_id = "main"
        cloud_sql  = { instance_id = "shared-fdc", database = "main", maintenance_window = { day = 6, hour = 19 } }
      },
      {
        service_id = "jobs"
        cloud_sql  = { instance_id = "shared-fdc", database = "jobs", maintenance_window = { day = 6, hour = 19 } }
      },
    ]
  }

  assert {
    condition = (
      length(google_sql_database_instance.this) == 1 &&
      google_sql_database_instance.this["shared-fdc"].settings[0].maintenance_window[0].day == 6 &&
      google_sql_database_instance.this["shared-fdc"].settings[0].maintenance_window[0].hour == 19
    )
    error_message = "共有 instance に day / hour が入っていない"
  }
}

run "update_track_is_passed" {
  command = plan

  variables {
    services = [
      {
        service_id = "main"
        cloud_sql  = { instance_id = "solo-fdc", database = "main", maintenance_window = { day = 7, hour = 3, update_track = "week5" } }
      },
    ]
  }

  assert {
    condition     = google_sql_database_instance.this["solo-fdc"].settings[0].maintenance_window[0].update_track == "week5"
    error_message = "update_track が入っていない"
  }
}

# 同じ instance で時間帯が違う → precondition で止める
run "mismatch_across_shared_instance_fails" {
  command = plan

  variables {
    services = [
      {
        service_id = "main"
        cloud_sql  = { instance_id = "shared-fdc", database = "main", maintenance_window = { day = 6, hour = 19 } }
      },
      {
        service_id = "jobs"
        cloud_sql  = { instance_id = "shared-fdc", database = "jobs", maintenance_window = { day = 7, hour = 19 } }
      },
    ]
  }

  expect_failures = [terraform_data.validate_cloud_sql_instance_consistency]
}

# 片方だけ書いた (省略と指定の混在) も不一致
run "partial_window_across_shared_instance_fails" {
  command = plan

  variables {
    services = [
      {
        service_id = "main"
        cloud_sql  = { instance_id = "shared-fdc", database = "main", maintenance_window = { day = 6, hour = 19 } }
      },
      { service_id = "jobs", cloud_sql = { instance_id = "shared-fdc", database = "jobs" } },
    ]
  }

  expect_failures = [terraform_data.validate_cloud_sql_instance_consistency]
}

run "day_out_of_range_fails" {
  command = plan

  variables {
    services = [
      {
        service_id = "main"
        cloud_sql  = { instance_id = "solo-fdc", database = "main", maintenance_window = { day = 0, hour = 1 } }
      },
    ]
  }

  expect_failures = [var.services]
}

run "fractional_hour_fails" {
  command = plan

  variables {
    services = [
      {
        service_id = "main"
        cloud_sql  = { instance_id = "solo-fdc", database = "main", maintenance_window = { day = 1, hour = 1.5 } }
      },
    ]
  }

  expect_failures = [var.services]
}

run "unknown_update_track_fails" {
  command = plan

  variables {
    services = [
      {
        service_id = "main"
        cloud_sql  = { instance_id = "solo-fdc", database = "main", maintenance_window = { day = 1, hour = 1, update_track = "beta" } }
      },
    ]
  }

  expect_failures = [var.services]
}

# 明示の null は検査の文言で止まる (評価の誤りにならない)
run "null_day_fails" {
  command = plan

  variables {
    services = [
      {
        service_id = "main"
        cloud_sql  = { instance_id = "solo-fdc", database = "main", maintenance_window = { day = null, hour = 1 } }
      },
    ]
  }

  expect_failures = [var.services]
}

run "null_hour_fails" {
  command = plan

  variables {
    services = [
      {
        service_id = "main"
        cloud_sql  = { instance_id = "solo-fdc", database = "main", maintenance_window = { day = 1, hour = null } }
      },
    ]
  }

  expect_failures = [var.services]
}

run "empty_update_track_fails" {
  command = plan

  variables {
    services = [
      {
        service_id = "main"
        cloud_sql  = { instance_id = "solo-fdc", database = "main", maintenance_window = { day = 1, hour = 1, update_track = "" } }
      },
    ]
  }

  expect_failures = [var.services]
}
