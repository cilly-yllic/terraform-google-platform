variable "project" {
  description = "GCP project ID."
  type        = string
}

variable "default_location" {
  description = "Fallback location used when a service entry omits location."
  type        = string
}

variable "services" {
  description = <<-EOT
    Data Connect services (1 project に複数 service)。
    各 service は Cloud SQL Instance + Database に link する。

      service_id           = 必須 (project-unique)
      location             = optional (省略時 var.default_location)
      cloud_sql            = 必須 (Data Connect は Cloud SQL backend が必要)
        instance_id        = 必須 (Cloud SQL Instance name、複数 service が同 instance_id を
                             指せば自動 dedup されて 1 instance に集約される)
        database           = 必須 (instance 内の logical database 名)
        tier               = optional (default "db-f1-micro"、同 instance_id を共有する
                             entries 間で一致が必要、不一致は precondition error)
        database_version   = optional (default "POSTGRES_15"、同様に instance 一貫性必須)
        deletion_protection = optional (default false、同様に instance 一貫性必須)
        location           = optional (default はその service の location を採用、
                             同 instance_id 内で一貫性必須)
        maintenance_window = optional (default null = Google が決めた時刻。同様に instance 一貫性必須)
          day              = 必須 (1 = 月曜 〜 7 = 日曜、UTC)
          hour             = 必須 (0〜23、UTC)
          update_track     = optional ("canary" | "stable" | "week5"。省略時は API の既定)
        point_in_time_recovery = optional (default false。時点を指定した復元。同様に instance 一貫性必須)
  EOT
  type = list(object({
    service_id = string
    location   = optional(string, "")
    cloud_sql = object({
      instance_id         = string
      database            = string
      tier                = optional(string, "db-f1-micro")
      database_version    = optional(string, "POSTGRES_15")
      deletion_protection = optional(bool, false)
      location            = optional(string, "")
      maintenance_window = optional(object({
        day          = number
        hour         = number
        update_track = optional(string)
      }))
      point_in_time_recovery = optional(bool, false)
    })
  }))
  default = []

  validation {
    condition = alltrue([
      # day・hour は明示の null もここで止める (null のまま floor に渡すと検査の文言でなく評価の誤りになる)
      for w in [for s in var.services : s.cloud_sql.maintenance_window if s.cloud_sql.maintenance_window != null] : (
        w.day == null || w.hour == null ? false : (
          w.day == floor(w.day) && w.day >= 1 && w.day <= 7 &&
          w.hour == floor(w.hour) && w.hour >= 0 && w.hour <= 23
        )
      ) && (w.update_track == null ? true : contains(["canary", "stable", "week5"], w.update_track))
    ])
    error_message = "data_connect: cloud_sql.maintenance_window needs an integer day (1 = Monday .. 7 = Sunday, UTC) and hour (0..23, UTC); update_track must be \"canary\", \"stable\" or \"week5\" when set."
  }
}

variable "sql_users" {
  description = <<-EOT
    Cloud SQL users to create on the data_connect Cloud SQL instances。
    project の users[].cloud_sql から親モジュールが導出して渡す
    (詳細な role validation は Action 側で事前に済ませてある前提)。

      instance_id = 必須。var.services の cloud_sql.instance_id と一致必須
                    (存在しない instance を参照したら precondition error)
      name        = 必須。Postgres user 名 (BUILT_IN)、または IAM principal
                    (CLOUD_IAM_USER の場合は user の email そのもの)
      type        = optional "BUILT_IN" | "CLOUD_IAM_USER" (default CLOUD_IAM_USER)
      password    = optional。BUILT_IN のみ必須 (Cloud SQL Studio ログイン用)。
                    CLOUD_IAM_USER では null (IAM トークン認証、password 不使用)

    users が空なら google_sql_user は 1 件も作られない (= 設定が無ければ作らない)。
  EOT
  type = list(object({
    instance_id = string
    name        = string
    type        = optional(string, "CLOUD_IAM_USER")
    password    = optional(string)
  }))
  default = []
}
