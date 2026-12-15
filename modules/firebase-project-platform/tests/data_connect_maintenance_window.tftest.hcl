# data_connect[].cloud_sql.maintenance_window の配線 (mock provider のみ、認証不要)。
# 値の検査・共有 instance の一致は modules/data-connect/tests で確かめる。
#   cd modules/firebase-project-platform
#   terraform init -backend=false && terraform test

mock_provider "google" {}
mock_provider "google-beta" {}

# module の time_sleep.api_propagation (既定 120s) を本当に待たないように、time も mock にする
# (apply の run ごとに 120s 待ち、CI の terraform test が 14 分かかっていた)。
mock_provider "time" {}

variables {
  project_id = "test-project"
}

# 書いた instance にだけ入り、書いていない instance は null のまま (既存の構成に差分を出さない)
run "passes_window_through_and_keeps_omitted_null" {
  command = plan

  variables {
    data_connect = [
      {
        service_id = "main"
        cloud_sql  = { instance_id = "shared-fdc", database = "main", maintenance_window = { day = 6, hour = 19 } }
      },
      {
        service_id = "analytics"
        cloud_sql  = { instance_id = "shared-fdc", database = "analytics", maintenance_window = { day = 6, hour = 19 } }
      },
      {
        service_id = "jobs"
        cloud_sql  = { instance_id = "jobs-fdc", database = "jobs" }
      },
    ]
  }

  assert {
    condition = (
      output.data_connect_cloud_sql_instances["shared-fdc"].maintenance_window.day == 6 &&
      output.data_connect_cloud_sql_instances["shared-fdc"].maintenance_window.hour == 19 &&
      output.data_connect_cloud_sql_instances["shared-fdc"].maintenance_window.update_track == null
    )
    error_message = "maintenance_window が data-connect module まで渡っていない"
  }

  assert {
    condition     = output.data_connect_cloud_sql_instances["jobs-fdc"].maintenance_window == null
    error_message = "maintenance_window を書いていない instance に時間帯が入っている"
  }
}
