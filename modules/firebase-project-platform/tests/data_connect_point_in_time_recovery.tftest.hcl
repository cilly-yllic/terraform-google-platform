# data_connect[].cloud_sql.point_in_time_recovery の配線 (mock provider のみ、認証不要)。
#   cd modules/firebase-project-platform
#   terraform init -backend=false && terraform test

mock_provider "google" {}
mock_provider "google-beta" {}
mock_provider "time" {}

variables {
  project_id = "test-project"
}

run "passes_pitr_through_and_keeps_omitted_false" {
  command = plan

  variables {
    data_connect = [
      { service_id = "main", cloud_sql = { instance_id = "main-fdc", database = "main", point_in_time_recovery = true } },
      { service_id = "jobs", cloud_sql = { instance_id = "jobs-fdc", database = "jobs" } },
    ]
  }

  assert {
    condition = (
      output.data_connect_cloud_sql_instances["main-fdc"].point_in_time_recovery == true &&
      output.data_connect_cloud_sql_instances["jobs-fdc"].point_in_time_recovery == false
    )
    error_message = "point_in_time_recovery が data-connect module まで渡っていない"
  }
}
