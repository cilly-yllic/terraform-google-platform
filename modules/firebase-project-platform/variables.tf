# ---------------------------------------------------------------------------
# Project
# ---------------------------------------------------------------------------

variable "project_id" {
  description = "GCP / Firebase project ID."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.project_id))
    error_message = "project_id must be 6-30 lowercase letters, digits, or hyphens, starting with a letter and ending with a letter or digit."
  }
}

variable "region" {
  description = "Default GCP region for resources."
  type        = string
  default     = "asia-northeast1"

  validation {
    condition     = can(regex("^[a-z]+-[a-z]+[0-9]+$", var.region))
    error_message = "region must be a valid GCP region identifier (e.g. asia-northeast1, us-central1)."
  }
}

variable "billing_account" {
  description = "Billing account ID to associate with the project (format: XXXXXX-XXXXXX-XXXXXX). If empty, billing is not configured."
  type        = string
  default     = ""
}

variable "firebase_api_propagation_wait" {
  description = "Wait duration (Go duration string, e.g. \"120s\") inserted after API enablement before creating Firebase resources, to avoid SERVICE_DISABLED propagation races. Only applied once per API-set change (time_sleep with triggers). Tune up if 403 SERVICE_DISABLED still occurs."
  type        = string
  default     = "120s"

  validation {
    condition     = can(regex("^[0-9]+(s|m|h)$", var.firebase_api_propagation_wait))
    error_message = "firebase_api_propagation_wait must be a Go duration string like \"120s\", \"3m\", or \"1h\"."
  }
}

# ---------------------------------------------------------------------------
# Feature configuration
#
# Each feature variable accepts one of:
#   null  → disabled (no resources created)
#   true  → enabled with default settings
#   { … } → enabled with custom settings (unspecified fields use defaults)
# ---------------------------------------------------------------------------

# -- Firebase core -----------------------------------------------------------

variable "firebase" {
  description = "Firebase Project. null to disable, true for defaults."
  type        = any
  default     = true
}

variable "authentication" {
  description = <<-EOT
    Firebase Authentication / Identity Platform.
    null to disable, true for defaults, or object:
      blocking_functions.before_create  = Cloud Function URI (default: "")
      blocking_functions.before_sign_in = Cloud Function URI (default: "")
      blocking_functions.managed_by     = trigger の管理主体 (default: "terraform")
        "terraform" : 上の URI で trigger を authoritative に管理する。URI が空なら
                      trigger 無しに揃える (firebase deploy が登録した trigger も消す)
        "deploy"    : firebase deploy (beforeUserCreated / beforeUserSignedIn) の
                      自動登録に任せ、trigger を ignore_changes で温存する。URI は書かない
        ※ 作成後にモードを切り替えると state のアドレスが変わるため、
           その apply で import_existing = true が要る
           (modules/auth-deploy-managed/README.md 参照)。

      authorized_domains = OAuth リダイレクト許可ドメインの default 制御 (optional)。
        ・ドメイン自体はここに列挙しない。hosting / app_hosting の custom_domains で
          authorized_domain=true にしたものが自動集約される (二重記述を回避)。
        ・include_defaults  = <project>.firebaseapp.com + <project>.web.app を含めるか
                             (default true)
        ・include_localhost = localhost を含めるか (default true)。stg/prd で false に
                             すると localhost からの OAuth を塞げる。
        ※ このブロックを明示する or authorized=true の domain が 1 つでもあると、
           authorized_domains は terraform が authoritative に管理する (全置換)。
           どちらも無ければ attribute を触らず Firebase デフォルトを温存する。

      upgrade_to_identity_platform = Identity Platform config を作成して project を
        Identity Platform にアップグレードするか (default true)。false なら
        identitytoolkit API の有効化と IAM のみ行い、config は作らない
        (blocking_functions / authorized_domains は config が前提なので併用不可。
        hosting / app_hosting 由来の authorized domain も反映されない)。
        アップグレードは GCP 側で取り消せない。

      import_existing = Console で既にアップグレード済みの config を state に取り込むか
        (default false)。import block は root module にしか書けないため、この module
        自体は値を読まない。dispatch-firebase-platform Action の root テンプレートが
        この値で import block を有効化する。module を直接使う場合は root module に
        import block を書く (modules/auth/README.md 参照)。
  EOT
  type        = any
  default     = null

  validation {
    condition = (
      try(var.authentication.upgrade_to_identity_platform, null) == null ||
      can(tobool(var.authentication.upgrade_to_identity_platform))
      ) && (
      try(var.authentication.import_existing, null) == null ||
      can(tobool(var.authentication.import_existing))
    )
    error_message = "authentication.upgrade_to_identity_platform / authentication.import_existing must be bool."
  }

  validation {
    condition = try(contains(
      ["terraform", "deploy"],
      coalesce(try(var.authentication.blocking_functions.managed_by, null), "terraform"),
    ), false)
    error_message = "authentication.blocking_functions.managed_by must be \"terraform\" or \"deploy\"."
  }

  validation {
    condition = !(
      try(var.authentication.blocking_functions.managed_by, "terraform") == "deploy" && (
        try(length(var.authentication.blocking_functions.before_create) > 0, false) ||
        try(length(var.authentication.blocking_functions.before_sign_in) > 0, false)
      )
    )
    error_message = "authentication.blocking_functions.managed_by = \"deploy\" cannot be combined with before_create / before_sign_in URIs (firebase deploy registers the triggers)."
  }

  validation {
    condition = !(
      try(tobool(var.authentication.upgrade_to_identity_platform), true) == false && (
        try(tobool(var.authentication.import_existing), false) ||
        try(var.authentication.blocking_functions, null) != null ||
        try(var.authentication.authorized_domains, null) != null
      )
    )
    error_message = "authentication.upgrade_to_identity_platform = false cannot be combined with import_existing = true, blocking_functions, or authorized_domains (they all require the Identity Platform config)."
  }
}

variable "firestore" {
  description = <<-EOT
    Cloud Firestore databases (1 project に複数 DB)。
    null or omitted で disable。

    List of objects:
      database_id              = 必須。"(default)" を含めるかは利用者判断。
                                 SDK の default 動作を期待するなら含める。
      location                 = optional (省略時 var.region)
      type                     = optional ("FIRESTORE_NATIVE" | "DATASTORE_MODE", default "FIRESTORE_NATIVE")
      delete_protection_state  = optional ("DELETE_PROTECTION_DISABLED" | "_ENABLED", default disabled)
      point_in_time_recovery   = optional (bool, default false)

    初期 rules (deny-all) は firestore が 1 件以上あるとき project-level で
    自動適用される。
  EOT
  type        = any
  default     = null
}

variable "rtdb" {
  description = <<-EOT
    Firebase Realtime Database.
    null to disable, true for defaults, or object:
      location = RTDB location (default: var.region)
      type     = DEFAULT_DATABASE | USER_DATABASE (default: "DEFAULT_DATABASE")
  EOT
  type        = any
  default     = null
}

variable "storage" {
  description = <<-EOT
    Cloud Storage for Firebase.
    null to disable, true for defaults (API enablement only), or object:
      default_bucket = true で事前作成済みの default bucket ({project_id}.firebasestorage.app)
                       を link し deny-all ruleset を適用 (default: false。Terraform では作成不可)
      buckets = list of additional buckets. Each bucket:
        name          = bucket name (verbatim; globally unique なので衝突注意)
        auto_prefix   = true で `{project_id}-{name}` に組み立てる (default: false)
        location      = bucket location (default: var.region)
        storage_class = storage class (default: "REGIONAL")
        iams          = list of IAM bindings (optional). Each:
          role    = IAM role
          members = list of members
        cors          = list of CORS rules (optional、省略時は CORS なし)。
                        google_storage_bucket の cors ブロックと同名・同義。Each:
          origin          = list of origins (例: ["https://$${service}-$${env}-lp.web.app"])
          method          = list of HTTP methods (例: ["GET", "HEAD"])
          response_header = list of response headers (例: ["Content-Type"])
          max_age_seconds = preflight response の cache 秒数
      firestore_backup = Firestore backup bucket config (optional):
        bucket_name     = bucket 名 (verbatim、auto_prefix=true で `{project_id}-` 付与)
        auto_prefix     = true で `{project_id}-{bucket_name}` に組み立てる (default: false)
        export_platform = "cloud_functions" | "cloud_run" (default: "cloud_functions")
  EOT
  type        = any
  default     = null
}

variable "apps" {
  description = <<-EOT
    Firebase Apps (web / iOS / Android registration)。app_id 発行用。
    null or omitted で disable。hosting / app_hosting が指定されていて apps が
    空の場合は自動で 1 件 (name="default", type="web") を auto-create する。

    List of objects (type discriminated):
      name         = 内部参照用 ID (hosting / app_hosting から `app: <name>` で指す)。
                     ※ type 跨いで unique。rename = destroy-recreate になるので
                     immutable 扱い推奨。
      type         = "web" | "ios" | "android"
      display_name = Firebase Console での表示名 (optional, 省略時は name を流用)

      # type=web 専用
      (追加 field なし)

      # type=ios 専用
      bundle_id    = iOS Bundle ID (必須)
      app_store_id = App Store ID (optional, numeric)
      team_id      = Apple Developer Team ID (optional)

      # type=android 専用
      package_name  = Android package name (必須)
      sha1_hashes   = SHA-1 cert hashes (list of strings, optional)
      sha256_hashes = SHA-256 cert hashes (list of strings, optional)

    hosting / app_hosting から参照できるのは type="web" の entry のみ。
  EOT
  type        = any
  default     = null
}

variable "hosting" {
  description = <<-EOT
    Firebase Hosting sites (複数指定可能)。
    null or omitted で disable。

    List of objects:
      site_id     = Hosting site ID (globally unique, URL の subdomain になる)
                    verbatim で扱う。auto_prefix=true の時のみ `{project_id}-` を付与。
      auto_prefix = true で `{project_id}-{site_id}` に組み立てる (default: false)
      app         = 紐付ける apps[].name (optional, type=web のみ参照可)
                    ・type=web の apps が 1 件しか無い時は省略可 (auto-default)
                    ・複数 / 0 件で省略 / 不在の名前 / 非 web type を参照 = plan-time error
      custom_domains = この site に登録する custom domain の list (optional)。
                       ・各要素は文字列 ("example.com") か object も可:
                           { domain = "example.com", authorized_domain = true }
                       ・省略 or 空 list なら作らない
                       ・DNS 登録は別レイヤ前提 (wait_dns_verification=false)。
                         必要な DNS レコードは output.hosting_sites[].custom_domains で参照
      authorized_domain = true でこの entry の custom_domains を **全て** Firebase Auth の
                       authorized_domains にも登録 (default false)。個別に絞りたいときは
                       custom_domains の object 形式で per-domain に authorized_domain 指定。
  EOT
  type        = any
  default     = null
}

variable "app_hosting" {
  description = <<-EOT
    Firebase App Hosting backends (複数指定可能)。
    null or omitted で disable。

    List of objects:
      backend_id       = Backend ID (project-unique, Firebase Console title)
                         [a-z][a-z0-9-]{2,30}[a-z0-9]
      location         = Backend location (default: var.region)
      app              = 紐付ける apps[].name (type=web のみ参照可、単数なら省略可)
      app_id           = 外部 Web App ID を pin したい場合のみ指定。app と排他
                         (両方書くと plan-time error)
      service_account  = Service account email (default: 自動で project 共有の SA を作成)
      serving_locality = GLOBAL_ACCESS | REGION_LOCKED (default: "GLOBAL_ACCESS")
      environment      = 環境名 (optional)。firebase CLI が rollout 時に
                         apphosting.<environment>.yaml を選ぶためのラベル。
                         Console の backend 設定にある "environment" と同じ。
                         省略で apphosting.yaml のみ使用。
      custom_domains   = この backend に登録する custom domain の list (optional)。
                         ・各要素は文字列 ("api.example.com") か object 形式
                           { domain = "...", authorized_domain = true } も可
                         ・省略 or 空 list なら作らない
                         ・DNS 登録は別レイヤ前提。必要な DNS レコードは
                           output.app_hosting_backends[].custom_domains で参照
      authorized_domain = true でこの entry の custom_domains を全て Firebase Auth の
                         authorized_domains にも登録 (default false)。

    terraform は bare backend (箱 + compute SA) のみを作る。実際のコードのデプロイは
    firebase CLI (`firebase deploy --only apphosting`, local source) が行う
    (build/rollout は terraform 管理外)。
  EOT
  type        = any
  default     = null
}

# ---------------------------------------------------------------------------
# 実行 SA への付与 (App Hosting の共有 compute SA / Compute Engine 既定 SA)
#
# どちらも同じ形で、付与先の種類ごとに list を持つ:
#   roles        = project-level の role
#   self_roles   = その SA 自身を対象とする role (google_service_account_iam_member)
#   bucket_roles = storage.buckets のバケット単位の role (google_storage_bucket_iam_member)
# 付与はすべて non-authoritative (iam_member) で、ほかの付与を壊さない。
# ---------------------------------------------------------------------------

variable "app_hosting_compute_sa" {
  description = <<-EOT
    App Hosting の共有 compute SA (firebase-app-hosting-compute@<project>) への **追加の** 付与。
    App Hosting backend は Cloud Run 上でこの SA として実行される。既定の
    "roles/firebaseapphosting.computeRunner" は自動で付与されるので、ここには追加分だけを書く。

      roles        = project-level の role。例: Cloud Tasks への enqueue → "roles/cloudtasks.enqueuer"
      self_roles   = この SA 自身を対象とする role。例: Cloud Tasks の OIDC token に自分自身を
                     使う (actAs) → "roles/iam.serviceAccountUser"。roles に書くとプロジェクト内の
                     全 SA に actAs できてしまう
      bucket_roles = バケット単位の role。bucket は storage.buckets[].name (入力の名前) を書く。
                     例: [{ bucket = "media", roles = ["roles/storage.objectUser"] }]

    全 backend に custom service_account を指定していて共有 SA を作らない構成では no-op
    (その場合は custom SA 側で権限を管理する)。
  EOT
  type = object({
    roles      = optional(list(string), [])
    self_roles = optional(list(string), [])
    bucket_roles = optional(list(object({
      bucket = string
      roles  = list(string)
    })), [])
  })
  default  = {}
  nullable = false
}

variable "default_compute_sa" {
  description = <<-EOT
    Compute Engine 既定 SA (<project-number>-compute@developer) への **追加の** 付与。
    Gen2 Cloud Functions / 既定 Cloud Run の runtime SA (専用 SA 未分離の構成) で、
    付与は **全 Gen2 functions / 既定 Cloud Run に影響** する。既定で付与される
    run.invoker / eventarc.eventReceiver は自動なので、ここには追加分だけを書く。

      roles        = project-level の role。例: Secret Manager の値を読む →
                     "roles/secretmanager.secretAccessor" (editor に versions.access は無い)
      self_roles   = この SA 自身を対象とする role。例: Firebase Admin SDK の createCustomToken を
                     鍵ファイルなしで使う (signBlob) → "roles/iam.serviceAccountTokenCreator"。
                     roles に書くとプロジェクト内の全 SA に署名・なりすましできてしまう
      bucket_roles = バケット単位の role (app_hosting_compute_sa.bucket_roles と同じ形)

    SA email の解決に project number が要るため、いずれかが非空なら cloud_functions 無効でも
    google_project data を取得する。self_roles が非空なら iamcredentials.googleapis.com を
    自動で有効化する (signBlob はこの API 経由のため)。
  EOT
  type = object({
    roles      = optional(list(string), [])
    self_roles = optional(list(string), [])
    bucket_roles = optional(list(object({
      bucket = string
      roles  = list(string)
    })), [])
  })
  default  = {}
  nullable = false
}

variable "data_connect" {
  description = <<-EOT
    Firebase Data Connect services (1 project に複数 service)。
    null or omitted で disable。

    List of objects:
      service_id  = 必須 (project-unique)
      location    = optional (default: var.region)
      cloud_sql   = 必須 (Cloud SQL backend が必要):
        instance_id         = 必須。複数 service が同 instance_id を指せば
                              自動 dedup して 1 instance に集約 (コスト最適化)
        database            = 必須 (instance 内の logical database 名)
        tier                = optional (default "db-f1-micro"、同 instance_id を
                              共有する entries 間で一致必須)
        database_version    = optional (default "POSTGRES_15"、同様に一致必須)
        deletion_protection = optional (default false、同様に一致必須)
        location            = optional (default はその service の location、
                              同 instance_id 内で一致必須)
        maintenance_window  = optional (default null = Google が決めた時刻、
                              同 instance_id 内で一致必須。省略と指定の混在も不一致)
          day               = 必須 (1 = 月曜 〜 7 = 日曜、UTC)
          hour              = 必須 (0〜23、UTC)
          update_track      = optional ("canary" | "stable" | "week5")
        point_in_time_recovery = optional (default false。時点を指定した復元 (PITR)、同様に一致必須)
  EOT
  type        = any
  default     = null
}

# -- Firebase extensions -----------------------------------------------------

variable "fcm" {
  description = "Firebase Cloud Messaging. null to disable, true for defaults."
  type        = any
  default     = null
}

variable "remote_config" {
  description = "Firebase Remote Config. null to disable, true for defaults."
  type        = any
  default     = null
}

variable "app_check" {
  description = "Firebase App Check. null to disable, true for defaults."
  type        = any
  default     = null
}

variable "crashlytics" {
  description = "Firebase Crashlytics. null to disable, true for defaults."
  type        = any
  default     = null
}

variable "performance" {
  description = "Firebase Performance Monitoring. null to disable, true for defaults."
  type        = any
  default     = null
}

variable "analytics" {
  description = "Google Analytics for Firebase. null to disable, true for defaults."
  type        = any
  default     = null
}

variable "extensions" {
  description = "Firebase Extensions. null to disable, true for defaults."
  type        = any
  default     = null
}

# -- GCP services ------------------------------------------------------------

variable "secret_manager" {
  description = "Secret Manager. null to disable, true for defaults."
  type        = any
  default     = null
}

variable "cloud_tasks" {
  description = <<-EOT
    Cloud Tasks.
    null to disable, true for defaults, or object:
      location = Cloud Tasks location (default: var.region)
  EOT
  type        = any
  default     = null
}

variable "cloud_scheduler" {
  description = <<-EOT
    Cloud Scheduler.
    null to disable, true for defaults, or object:
      location = Cloud Scheduler location (default: var.region)
  EOT
  type        = any
  default     = null
}

variable "pubsub" {
  description = "Pub/Sub. null to disable, true for defaults."
  type        = any
  default     = null
}

variable "eventarc" {
  description = <<-EOT
    Eventarc.
    null to disable, true for defaults, or object:
      location = Eventarc location (default: var.region)
  EOT
  type        = any
  default     = null
}

variable "cloud_run" {
  description = "Cloud Run IAM configuration. null to disable, true to enable."
  type        = any
  default     = null
}

variable "cloud_functions" {
  description = "Cloud Functions IAM configuration. null to disable, true to enable."
  type        = any
  default     = null
}

# ---------------------------------------------------------------------------
# API management
# ---------------------------------------------------------------------------

variable "additional_apis" {
  description = "Additional GCP APIs to enable beyond those auto-determined by feature flags."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for s in var.additional_apis : can(regex("\\.googleapis\\.com$", s))])
    error_message = "Each additional_apis entry must end with '.googleapis.com'."
  }
}

# ---------------------------------------------------------------------------
# IAM – Users
# ---------------------------------------------------------------------------

variable "users" {
  description = <<-EOT
    Project IAM members to grant roles to.
      email  = user email address (required)
      role   = viewer | editor | owner (default: "viewer")
      deploy = grant Cloud Functions / Artifact Registry deploy roles (default: false)
      cloud_sql = optional。指定するとこの IAM member に Cloud SQL の
                  CLOUD_IAM_USER (IAM DB 認証、password 無し) を作り、DB ログイン用
                  の roles/cloudsql.instanceUser も project に付与する。
                  DB user 名は email そのもの。data_connect の instance が前提。
                  role による許可 validation は Action 側で事前に済ませてある
                  (viewer 等に DB access を渡さない)。指定は `cloud_sql: {}` でよい。
        instance_id = optional。data_connect の instance が 1 つだけならそれを
                      自動採用。複数ある時だけどの instance か明示する。
                      (data_connect[].cloud_sql.instance_id と一致必須)

    ※ password ログインの BUILT_IN ユーザーは IAM 非連動の別物なので、ここでは
      なく data_connect[].cloud_sql.users で宣言する (name + password)。BUILT_IN は
      instance にネストするので instance_id 不要。
  EOT
  type = list(object({
    email  = string
    role   = optional(string, "viewer")
    deploy = optional(bool, false)
    cloud_sql = optional(object({
      instance_id = optional(string, "")
    }))
  }))
  default = []

  validation {
    condition     = alltrue([for u in var.users : contains(["viewer", "editor", "owner"], u.role)])
    error_message = "users[*].role must be one of: viewer, editor, owner."
  }
}

# ---------------------------------------------------------------------------
# CI Service Account (auto-determined roles from enabled features)
# ---------------------------------------------------------------------------

variable "ci_service_account" {
  description = <<-EOT
    CI deploy service account. Roles are auto-determined from enabled features.
    null to disable, true for defaults, or object:
      account_id       = SA ID (default: "ci-deploy")
      display_name     = display name (default: "CI/CD Deployment")
      additional_roles = extra roles to grant beyond auto-determined (default: [])
      wif              = optional WIF binding (default: null = no binding).
                         指定すると CI SA に roles/iam.workloadIdentityUser を
                         attribute-based principalSet で bind する。
                         project-bootstrap が用意済みの WIF Pool を参照する想定:
        pool_resource_name = "projects/{bootstrap_pn}/locations/global/workloadIdentityPools/{pool}"
        principals = [
          { attribute = "repository",          value = "myorg/myrepo" },     # GitHub Actions
          { attribute = "terraform_workspace", value = "svc-prd-001" },      # Terraform Cloud
          { attribute = "project_path",        value = "mygroup/myproject" } # GitLab CI
        ]
        # attribute 名は WIF Provider 側の attribute mapping (assertion.xxx → attribute.xxx)
        # に揃える。同じ (attribute, value) は自動 dedup される。
  EOT
  type        = any
  default     = null
}

# ---------------------------------------------------------------------------
# Service Accounts (manual)
# ---------------------------------------------------------------------------

variable "service_accounts" {
  description = <<-EOT
    Additional service accounts to create with explicit role assignment.
      account_id   = SA ID (required)
      display_name = display name (optional)
      type         = "deploy" (args の sugar を効かせたい場合) / それ以外 (例 "reader")
                     なら roles だけを付与
      roles        = additional custom IAM roles (optional, project-level)
      self_roles   = この SA 自身を対象とする role (optional。google_service_account_iam_member)
      bucket_roles = バケット単位の role (optional。google_storage_bucket_iam_member)。
                     [{ bucket = storage.buckets[].name (入力の名前), roles = [...] }]
                     付与の形は app_hosting_compute_sa / default_compute_sa と同じ
      args         = feature flags for deploy type:
        hosting   = true/false (roles/firebasehosting.admin)
        functions = true/false (roles/cloudfunctions.admin, roles/iam.serviceAccountUser, roles/artifactregistry.admin)
        firestore = true/false (roles/datastore.indexAdmin, roles/firebaserules.admin)
        storage   = true/false (roles/firebasestorage.viewer, roles/storage.objectAdmin, roles/storage.admin)
        scheduler = true/false (roles/cloudscheduler.admin)
        tasks     = true/false (roles/cloudtasks.queueAdmin)
        blocking  = true/false (roles/firebaseauth.admin)
      wif          = optional。外部 CI (GitHub Actions 等) から OIDC + Workload Identity
                     Federation でこの SA を keyless に impersonate させる場合に指定。
                     ci_service_account.wif と同形式。
                       pool_resource_name = 参照する WIF Pool (project-bootstrap が用意)
                       principals = [{ attribute, value }] (例 github: repository / org/repo)
                     ※ deploy SA に強い権限を持たせず、read-only SA (例 type="reader" +
                       roles=[firebasehosting.viewer, firebaseapphosting.viewer]) を別途
                       切って DNS 同期等に使うユースケース向け。
  EOT
  type = list(object({
    account_id   = string
    display_name = optional(string, "")
    type         = string
    roles        = optional(list(string), [])
    self_roles   = optional(list(string), [])
    bucket_roles = optional(list(object({
      bucket = string
      roles  = list(string)
    })), [])
    args = optional(any, {})
    wif = optional(object({
      pool_resource_name = string
      principals = list(object({
        attribute = string
        value     = string
      }))
    }), null)
  }))
  default = []
}

# ---------------------------------------------------------------------------
# IAM – project の汎用の付与 (任意の member)
# ---------------------------------------------------------------------------

variable "iam_bindings" {
  description = <<-EOT
    任意の member に project-level の role を付ける汎用の付与。users / ci_service_account /
    service_accounts / 実行 SA の付与で表せない member (別の project の SA、group、Workload
    Identity の principal / principalSet など) に使う。付与は non-authoritative
    (google_project_iam_member) で、ほかの付与を壊さない。
      name      = 付与の一意な名前 (必須)。resource のキーになるので、並べ替え・追加で既存の付与は
                  作り直されない。変えると付け直しになる
      role      = 付ける role (必須)。"roles/..." か custom role
                  ("projects/<id>/roles/..." / "organizations/<id>/roles/...")
      members   = { <label> = <member> } (必須)。label は付与の中で一意な名前で、resource のキーになる
                  (member の値ではなく label をキーにするので、値を変えてもその 1 件だけが付け直しになる)。
                  member は次のいずれかで始まる:
                    user: / serviceAccount: / group: /
                    principal://iam.googleapis.com/ / principalSet://iam.googleapis.com/
                  domain: は非対応。allUsers / allAuthenticatedUsers (公開) は対象外
      condition = IAM の条件 (任意。null は省略と同じ)。{ title, expression, description }
                  基本ロール (roles/viewer / roles/editor / roles/owner) には付けられない (GCP が拒否する)。
                  ※ 条件は、同じ member・同じ role の条件なしの付与 (モジュールの外の付与) を狭めない
    resource のキーは "<name>|<label>"。

    例: CI のワークフロー (Workload Identity の principalSet) に project の状態を読ませる
      [{
        name    = "ci-project-viewer"
        role    = "roles/browser"
        members = {
          github = "principalSet://iam.googleapis.com/projects/123456789012/locations/global/workloadIdentityPools/example-pool/attribute.repository/your-org/example-service"
        }
      }]

    重なりの検査 (user: / serviceAccount: / group: のメールは大文字・小文字を区別せずに比べる):
      - iam_bindings の中で、同じ role・同じ member・同じ condition (なしを含む) を二重に持てない。
        condition が違えば別の付与として扱う (provider も condition を含めて識別する)
      - 条件なしの付与は、このモジュールのほかの project 単位の付与 (users・CI SA・service_accounts・
        実行 SA など) と同じ role・同じ member にできない。non-authoritative な付与は同じ組を 1 つの
        binding として共有するので、片方を外すともう片方の付与も外れる。
        入力だけで決まる付与との重なりは plan で止める。project number が要る付与 (既定 compute SA・
        Pub/Sub の service agent) との重なりは、project number が plan で決まらないとき (初回作成や
        API の構成が変わる plan) は plan で止められず、apply で止まることがある
  EOT
  type = list(object({
    name    = string
    role    = string
    members = map(string)
    condition = optional(object({
      title       = string
      expression  = string
      description = optional(string, "")
    }))
  }))
  default  = []
  nullable = false

  validation {
    condition     = length(distinct([for b in var.iam_bindings : b.name])) == length(var.iam_bindings)
    error_message = "iam_bindings[*].name must be unique."
  }

  validation {
    condition = alltrue(flatten([
      for b in var.iam_bindings : concat(
        [can(regex("^[A-Za-z0-9_.-]{1,63}$", b.name))],
        [for label in keys(b.members) : can(regex("^[A-Za-z0-9_.-]{1,63}$", label))],
      )
    ]))
    error_message = "iam_bindings[*].name and the labels of iam_bindings[*].members must be 1-63 characters of letters, digits, '_', '.' or '-'."
  }

  validation {
    condition = alltrue([
      for b in var.iam_bindings : can(regex("^(roles/[A-Za-z0-9_.]+|(projects|organizations)/[^/]+/roles/[A-Za-z0-9_.]+)$", b.role))
    ])
    error_message = "iam_bindings[*].role must be \"roles/...\", \"projects/<id>/roles/...\" or \"organizations/<id>/roles/...\"."
  }

  validation {
    condition     = alltrue([for b in var.iam_bindings : b.condition == null || !contains(["roles/viewer", "roles/editor", "roles/owner"], b.role)])
    error_message = "iam_bindings[*].condition cannot be set on the basic roles (roles/viewer, roles/editor, roles/owner); GCP rejects conditional basic-role bindings."
  }

  validation {
    condition     = alltrue([for b in var.iam_bindings : length(b.members) > 0])
    error_message = "iam_bindings[*].members must have at least one member."
  }

  validation {
    condition = alltrue(flatten([
      for b in var.iam_bindings : [
        for m in values(b.members) : can(regex("^((user|serviceAccount|group):|(principal|principalSet)://iam\\.googleapis\\.com/)[^\\s]+$", m))
      ]
    ]))
    error_message = "iam_bindings[*].members values must start with user:, serviceAccount:, group:, principal://iam.googleapis.com/ or principalSet://iam.googleapis.com/ (no whitespace). domain:, allUsers and allAuthenticatedUsers are not supported."
  }

  # 同じ role・同じ member・同じ condition を iam_bindings の中で二重に持たない (片方を外すと、もう片方の
  # 付与まで消える)。メール形式の member は provider が小文字に正規化するので小文字で比べる。
  # principal:// / principalSet:// は大文字・小文字を区別するのでそのまま比べる。
  validation {
    condition = length(flatten([
      for b in var.iam_bindings : [
        for m in values(b.members) : "${b.role}|${startswith(m, "principal") ? m : lower(m)}|${b.condition == null ? "" : jsonencode(b.condition)}"
      ]
      ])) == length(distinct(flatten([
        for b in var.iam_bindings : [
          for m in values(b.members) : "${b.role}|${startswith(m, "principal") ? m : lower(m)}|${b.condition == null ? "" : jsonencode(b.condition)}"
        ]
    ])))
    error_message = "iam_bindings grants the same role to the same member (with the same condition) more than once. Emails in user:/serviceAccount:/group: are compared case-insensitively."
  }
}

# ---------------------------------------------------------------------------
# Monitoring – 通知先・log-based metric・alert policy
# ---------------------------------------------------------------------------

variable "monitoring" {
  description = <<-EOT
    Cloud Monitoring の通知先・log-based metric・alert policy。未指定 (既定の {}) なら何も作らない。
    各 map の key は resource のキーになるので、並べ替え・追加でほかの resource は作り直されない。

      notification_channels = { <name> = { type, display_name?, labels } }
        type         = "email" | "pubsub"
        display_name = 表示名 (省略時は key)
        labels       = email:  { email_address = "ops@example.com" }
                       pubsub: { topic = "alerts" } (名前なら同じ project の topic。
                               "projects/<id>/topics/<name>" なら別の project の topic も指せる)
                       pubsub の topic はこのモジュールでは作らない。Monitoring の通知用 service agent
                       (service-<number>@gcp-sa-monitoring-notification.iam.gserviceaccount.com) に
                       topic 単位で roles/pubsub.publisher を付ける

      log_metrics = { <metric name> = { filter, description?, label_extractors?, labels? } }
        log-based の counter (DELTA / INT64)。metric type は logging.googleapis.com/user/<metric name>
        metric name は 100 文字まで、英数字と _-.,+!*'()%/ ("/" は階層の区切りで、先頭には置けない)
        label_extractors = { <label> = "EXTRACT(jsonPayload.code)" など }。label は STRING で宣言する
        labels           = { <label> = <説明> }。label_extractors にある label の説明 (任意)

      alert_policies = { <name> = { display_name, channels, conditions, documentation?, severity?,
                                    combiner?, notification_rate_limit?, auto_close? } }
        channels   = notification_channels の key のリスト
        severity   = "CRITICAL" | "ERROR" | "WARNING" (任意)
        combiner   = "OR" (既定) | "AND" | "AND_WITH_MATCHING_RESOURCE"
        conditions = [{ display_name, log_match? | threshold? | absent? }] (各 condition に 1 つだけ)
          log_match = { filter, label_extractors? }  ログが一致したら通知 (policy の condition は 1 つだけ)
          threshold = { filter, comparison, threshold_value, duration, alignment_period?,
                        per_series_aligner?, cross_series_reducer?, group_by_fields? }
                      comparison は "COMPARISON_GT" | "COMPARISON_LT"。duration は 60 秒の倍数 ("0s" 可)
          absent    = { filter, duration, alignment_period?, per_series_aligner?,
                        cross_series_reducer?, group_by_fields? }
                      duration は 120 秒以上かつ 60 秒の倍数
          集計 (aggregations) はどれか 1 つでも書けば付ける。alignment_period は 60 秒以上。
          ALIGN_NONE 以外の aligner には alignment_period、REDUCE_NONE 以外の reducer には aligner
          (ALIGN_NONE 以外) と alignment_period、group_by_fields には reducer が要る
        notification_rate_limit = log_match の policy の通知の間隔 (既定 "300s")。log_match の policy にだけ書ける
        auto_close              = incident を自動で閉じるまでの時間 (例 "1800s"。任意)
        filter がこのモジュールの log_metrics を参照する場合も、metric を先に作る

    例:
      {
        notification_channels = {
          ops    = { type = "email", labels = { email_address = "ops@example.com" } }
          alerts = { type = "pubsub", labels = { topic = "alerts" } }
        }
        log_metrics = {
          app-error-events = { filter = "severity>=ERROR AND resource.type=\"cloud_run_revision\"" }
        }
        alert_policies = {
          app-errors = {
            display_name = "App errors"
            channels     = ["ops", "alerts"]
            conditions = [{
              display_name = "error events > 0"
              threshold = {
                filter             = "metric.type=\"logging.googleapis.com/user/app-error-events\" AND resource.type=\"cloud_run_revision\""
                comparison         = "COMPARISON_GT"
                threshold_value    = 0
                duration           = "0s"
                alignment_period   = "300s"
                per_series_aligner = "ALIGN_SUM"
              }
            }]
          }
        }
      }
  EOT
  type = object({
    notification_channels = optional(map(object({
      type         = string
      display_name = optional(string)
      labels       = map(string)
    })), {})
    log_metrics = optional(map(object({
      filter           = string
      description      = optional(string)
      label_extractors = optional(map(string), {})
      labels           = optional(map(string), {})
    })), {})
    alert_policies = optional(map(object({
      display_name            = string
      channels                = list(string)
      documentation           = optional(string)
      severity                = optional(string)
      combiner                = optional(string, "OR")
      notification_rate_limit = optional(string)
      auto_close              = optional(string)
      conditions = list(object({
        display_name = string
        log_match = optional(object({
          filter           = string
          label_extractors = optional(map(string), {})
        }))
        threshold = optional(object({
          filter               = string
          comparison           = string
          threshold_value      = number
          duration             = string
          alignment_period     = optional(string)
          per_series_aligner   = optional(string)
          cross_series_reducer = optional(string)
          group_by_fields      = optional(list(string), [])
        }))
        absent = optional(object({
          filter               = string
          duration             = string
          alignment_period     = optional(string)
          per_series_aligner   = optional(string)
          cross_series_reducer = optional(string)
          group_by_fields      = optional(list(string), [])
        }))
      }))
    })), {})
  })
  default  = {}
  nullable = false

  validation {
    condition = alltrue(concat(
      [for k in keys(var.monitoring.notification_channels) : can(regex("^[A-Za-z0-9_.-]{1,63}$", k))],
      [for k in keys(var.monitoring.alert_policies) : can(regex("^[A-Za-z0-9_.-]{1,63}$", k))],
      # Logging の metric 名の規則: 100 文字まで、A-Z a-z 0-9 と _-.,+!*'()%/。"/" は階層の区切りで先頭に置けない
      [for k in keys(var.monitoring.log_metrics) : can(regex("^[A-Za-z0-9_.,+!*'()%-][A-Za-z0-9_.,+!*'()%/-]{0,99}$", k))],
    ))
    error_message = "monitoring: the keys of notification_channels / alert_policies must be 1-63 characters of letters, digits, '_', '.' or '-'. log_metrics names must be 1-100 characters of letters, digits and _-.,+!*'()%/ (not starting with '/')."
  }

  validation {
    condition = alltrue([
      for c in values(var.monitoring.notification_channels) : (
        c.type == "email" ? (length(c.labels) == 1 && contains(keys(c.labels), "email_address") && can(regex("^[^@\\s]+@[^@\\s]+$", c.labels["email_address"]))) :
        c.type == "pubsub" ? (length(c.labels) == 1 && contains(keys(c.labels), "topic") && can(regex("^(projects/[^/]+/topics/)?[A-Za-z][A-Za-z0-9._~+%-]{2,254}$", c.labels["topic"]))) :
        false
      )
    ])
    error_message = "monitoring.notification_channels[*]: type must be \"email\" (labels = { email_address = \"...\" }) or \"pubsub\" (labels = { topic = \"<name>\" or \"projects/<id>/topics/<name>\" })."
  }

  validation {
    condition = alltrue(flatten([
      for m in values(var.monitoring.log_metrics) : [
        for l in keys(m.labels) : contains(keys(m.label_extractors), l)
      ]
    ]))
    error_message = "monitoring.log_metrics[*].labels may only describe labels that are in label_extractors."
  }

  validation {
    condition = alltrue(flatten([
      for p in values(var.monitoring.alert_policies) : [
        for ch in p.channels : contains(keys(var.monitoring.notification_channels), ch)
      ]
    ]))
    error_message = "monitoring.alert_policies[*].channels must be keys of monitoring.notification_channels."
  }

  validation {
    condition = alltrue(flatten([
      for p in values(var.monitoring.alert_policies) : concat(
        [length(p.conditions) > 0],
        [for c in p.conditions : length([for x in [c.log_match, c.threshold, c.absent] : x if x != null]) == 1],
      )
    ]))
    error_message = "monitoring.alert_policies[*].conditions must be non-empty, and each condition must set exactly one of log_match / threshold / absent."
  }

  validation {
    condition = alltrue([
      for p in values(var.monitoring.alert_policies) : (
        anytrue([for c in p.conditions : c.log_match != null]) ? length(p.conditions) == 1 : p.notification_rate_limit == null
      )
    ])
    error_message = "monitoring.alert_policies[*]: a policy with a log_match condition must have only that condition, and notification_rate_limit can only be set on such a policy."
  }

  validation {
    condition = alltrue([
      for p in values(var.monitoring.alert_policies) : (
        (p.severity == null || contains(["CRITICAL", "ERROR", "WARNING"], coalesce(p.severity, "-"))) &&
        contains(["OR", "AND", "AND_WITH_MATCHING_RESOURCE"], p.combiner)
      )
    ])
    error_message = "monitoring.alert_policies[*]: severity must be CRITICAL, ERROR or WARNING, and combiner must be OR, AND or AND_WITH_MATCHING_RESOURCE."
  }

  validation {
    condition = alltrue(flatten([
      for p in values(var.monitoring.alert_policies) : concat(
        [for d in [p.notification_rate_limit, p.auto_close] : d == null || can(regex("^[0-9]+s$", coalesce(d, "-")))],
        flatten([
          for c in p.conditions : [
            for d in [try(c.threshold.duration, null), try(c.threshold.alignment_period, null), try(c.absent.duration, null), try(c.absent.alignment_period, null)] :
            d == null || can(regex("^[0-9]+s$", coalesce(d, "-")))
          ]
        ]),
      )
    ]))
    error_message = "monitoring.alert_policies[*]: durations (duration / alignment_period / notification_rate_limit / auto_close) must be seconds like \"300s\"."
  }

  # MetricThreshold.comparison は GT / LT だけを受け付ける (API の仕様)。
  validation {
    condition = alltrue(flatten([
      for p in values(var.monitoring.alert_policies) : [
        for c in p.conditions : c.threshold == null || contains(["COMPARISON_GT", "COMPARISON_LT"], try(c.threshold.comparison, ""))
      ]
    ]))
    error_message = "monitoring.alert_policies[*].conditions[*].threshold.comparison must be COMPARISON_GT or COMPARISON_LT (the only comparisons Cloud Monitoring supports for metric thresholds)."
  }

  # API の範囲: threshold.duration は 60 秒の倍数 (0 を含む)、absent.duration は 120 秒以上かつ 60 秒の倍数、
  # alignment_period は 60 秒以上 90000 秒（25 時間）以下。書式の誤りは上の validation が出すので、ここでは try で通す。
  validation {
    condition = alltrue(flatten([
      for p in values(var.monitoring.alert_policies) : [
        for c in p.conditions : [
          c.threshold == null || try(tonumber(trimsuffix(c.threshold.duration, "s")) % 60 == 0, true),
          c.absent == null || try(tonumber(trimsuffix(c.absent.duration, "s")) >= 120 && tonumber(trimsuffix(c.absent.duration, "s")) % 60 == 0, true),
          try(c.threshold.alignment_period, null) == null || try(tonumber(trimsuffix(c.threshold.alignment_period, "s")) >= 60 && tonumber(trimsuffix(c.threshold.alignment_period, "s")) <= 90000, true),
          try(c.absent.alignment_period, null) == null || try(tonumber(trimsuffix(c.absent.alignment_period, "s")) >= 60 && tonumber(trimsuffix(c.absent.alignment_period, "s")) <= 90000, true),
        ]
      ]
    ]))
    error_message = "monitoring.alert_policies[*].conditions[*]: threshold.duration must be a multiple of 60s (e.g. \"0s\", \"300s\"), absent.duration must be at least 120s and a multiple of 60s, and alignment_period must be between 60s and 90000s."
  }

  # aggregations は API が受け付ける組み合わせだけを通す (黙って捨てたり、apply で失敗したりしないように):
  #   - ALIGN_NONE 以外の per_series_aligner には alignment_period が要る
  #   - REDUCE_NONE 以外の cross_series_reducer には、ALIGN_NONE 以外の per_series_aligner と alignment_period が要る
  #   - group_by_fields は REDUCE_NONE 以外の cross_series_reducer と一緒にだけ意味を持つ
  validation {
    condition = alltrue(flatten([
      for p in values(var.monitoring.alert_policies) : [
        for c in p.conditions : [
          for a in [c.threshold, c.absent] : (
            (a.per_series_aligner == null || a.per_series_aligner == "ALIGN_NONE" || a.alignment_period != null) &&
            (a.cross_series_reducer == null || a.cross_series_reducer == "REDUCE_NONE" || (
              a.per_series_aligner != null && a.per_series_aligner != "ALIGN_NONE" && a.alignment_period != null
            )) &&
            (length(a.group_by_fields) == 0 || (a.cross_series_reducer != null && a.cross_series_reducer != "REDUCE_NONE"))
          ) if a != null
        ]
      ]
    ]))
    error_message = "monitoring.alert_policies[*].conditions[*] aggregation: a per_series_aligner other than ALIGN_NONE needs alignment_period; a cross_series_reducer other than REDUCE_NONE needs a per_series_aligner other than ALIGN_NONE and alignment_period; group_by_fields needs a cross_series_reducer other than REDUCE_NONE."
  }
}
