variable "project_id" {
  description = "GCP Project ID to create"
  type        = string
}

variable "project_name" {
  description = "GCP Project display name"
  type        = string
}

variable "billing_account_id" {
  description = "Billing Account ID to associate with the project"
  type        = string
}

variable "terraform_service_account_id" {
  description = "Terraform Service Account ID (e.g. terraform-example-prd)"
  type        = string
}

variable "tfc_workspace_name" {
  description = "Terraform Cloud Workspace name for direct WIF impersonation. Set to null when Terraform Cloud does not run Terraform (use github_actions_subjects instead). At least one of tfc_workspace_name or github_actions_subjects is required."
  type        = string
  default     = null
}

variable "github_actions_subjects" {
  description = <<-EOT
    GitHub Actions OIDC subjects (the `sub` claim) allowed to impersonate the Terraform SA directly via WIF,
    e.g. ["repo:OWNER/REPO:environment:prd"]. Only repository-first subjects ("repo:OWNER/REPO:..." or the
    immutable "repo:OWNER@ID/REPO@ID:...") are accepted: a customized subject that does not start with the
    repository could be reproduced by another repository of the same owner. Inspect the `sub` of a real token of
    your workflow (subject customization and immutable IDs change its shape).

    Prerequisites (the binding is a principalSet on the whole pool, keyed only by the attribute value):
    - The provider must put the subject in `attribute.<github_actions_subject_attribute>` and must map
      pull_request* events to a value that is not a subject (scripts/bootstrap.sh with
      BOOTSTRAP_RUNNER=github-actions maps them to the literal "pull_request").
    - No other provider in the same pool may map any identity into that attribute.
    Prefer environment subjects protected by required reviewers and branch policies.
  EOT
  type        = list(string)
  default     = []

  validation {
    condition = alltrue([
      for s in var.github_actions_subjects :
      can(regex("^repo:[^/:[:space:]]+/[^/:[:space:]]+:[^[:space:]]+$", s)) && length(regexall("pull_request", s)) == 0
    ])
    error_message = "Each github_actions_subjects entry must be a repository-first GitHub OIDC subject \"repo:OWNER/REPO:...\" (immutable \"repo:OWNER@ID/REPO@ID:...\" is fine) without whitespace, and must not contain \"pull_request\" (pull_request events are mapped to that literal and would let PR jobs impersonate). Subjects that do not start with the repository could be reproduced by another repository of the same owner."
  }

  validation {
    condition     = length(distinct(var.github_actions_subjects)) == length(var.github_actions_subjects)
    error_message = "github_actions_subjects must not contain duplicates."
  }
}

variable "github_actions_subject_attribute" {
  description = "Workload Identity provider attribute (without the `attribute.` prefix) that carries the GitHub OIDC subject. The default matches scripts/bootstrap.sh (github-actions runner). A custom attribute must filter pull_request* events the same way (never map it straight from assertion.sub)."
  type        = string
  default     = "factory_subject"

  validation {
    condition     = can(regex("^[a-z_][a-z0-9_]{0,99}$", var.github_actions_subject_attribute))
    error_message = "github_actions_subject_attribute must be a valid custom attribute name (lowercase letters, digits and underscores)."
  }
}

# ---------------------------------------------------------------------------
# Read-only plan SA (optional)
# ---------------------------------------------------------------------------

variable "plan_service_account_id" {
  description = "Service account ID of an optional read-only SA for `terraform plan` (e.g. tfplan-example-prd). Created in the target project only when github_actions_plan_subjects is not empty. Lets a workflow show the plan without approval and keep the approval for the apply job, which impersonates the Terraform SA."
  type        = string
  default     = null

  validation {
    condition     = var.plan_service_account_id == null || can(regex("^[a-z]([-a-z0-9]{4,28}[a-z0-9])$", var.plan_service_account_id))
    error_message = "plan_service_account_id must be a valid service account ID (6-30 characters, lowercase letters, digits and hyphens, starting with a letter)."
  }
}

variable "github_actions_plan_subjects" {
  description = "GitHub Actions OIDC subjects allowed to impersonate the read-only plan SA (same rules and prerequisites as github_actions_subjects). Use subjects that cannot reach the Terraform SA, e.g. a separate environment without reviewers: [\"repo:OWNER/REPO:environment:prd-plan\"]. Requires plan_service_account_id."
  type        = list(string)
  default     = []

  validation {
    condition = alltrue([
      for s in var.github_actions_plan_subjects :
      can(regex("^repo:[^/:[:space:]]+/[^/:[:space:]]+:[^[:space:]]+$", s)) && length(regexall("pull_request", s)) == 0
    ])
    error_message = "Each github_actions_plan_subjects entry must be a repository-first GitHub OIDC subject \"repo:OWNER/REPO:...\" without whitespace, and must not contain \"pull_request\"."
  }

  validation {
    condition     = length(distinct(var.github_actions_plan_subjects)) == length(var.github_actions_plan_subjects)
    error_message = "github_actions_plan_subjects must not contain duplicates."
  }
}

variable "plan_project_roles" {
  description = "Project roles of the read-only plan SA. Only a fixed allowlist of predefined read-only roles is accepted (roles/viewer, roles/browser, roles/iam.securityReviewer, roles/iam.roleViewer, roles/serviceusage.serviceUsageViewer, roles/cloudasset.viewer, roles/firebaserules.viewer). Custom roles and anything else (token creator, service account user, workload identity user, data readers, write roles) are rejected, because the plan job runs without approval. Note that roles/viewer itself reads API key strings, logs and data in some services (e.g. Firestore, BigQuery), and roles/iam.securityReviewer reads all IAM policies: protect the plan subject accordingly. A stack whose refresh needs more (e.g. reading a secret value) cannot use the plan SA."
  type        = list(string)
  default     = ["roles/viewer", "roles/iam.securityReviewer"]

  validation {
    condition = alltrue([
      for r in var.plan_project_roles :
      # 定義済みの読むだけのロールだけ (variable の validation から local を参照すると terraform 1.9 未満で動かないので、ここに直接書く)
      contains([
        "roles/viewer",
        "roles/browser",
        "roles/iam.securityReviewer",
        "roles/iam.roleViewer",
        "roles/serviceusage.serviceUsageViewer",
        "roles/cloudasset.viewer",
        "roles/firebaserules.viewer",
      ], r)
    ])
    error_message = "plan_project_roles accepts only these predefined read-only roles: roles/viewer, roles/browser, roles/iam.securityReviewer, roles/iam.roleViewer, roles/serviceusage.serviceUsageViewer, roles/cloudasset.viewer, roles/firebaserules.viewer. Custom roles are not accepted."
  }

  validation {
    condition     = length(distinct(var.plan_project_roles)) == length(var.plan_project_roles) && length(var.plan_project_roles) > 0
    error_message = "plan_project_roles must not be empty or contain duplicates."
  }
}

# ---------------------------------------------------------------------------
# Terraform state bucket (optional)
# ---------------------------------------------------------------------------

variable "create_state_bucket" {
  description = "Create a GCS bucket in the target project to hold the Terraform state of that project (versioning, uniform access, public access prevention, soft delete, lifecycle for noncurrent versions). The Terraform SA gets roles/storage.objectAdmin on it."
  type        = bool
  default     = false
}

variable "state_bucket_name" {
  description = "Name of the state bucket. Defaults to \"<project_id>-tfstate\". Bucket names are global and cannot be changed later."
  type        = string
  default     = null
}

variable "state_bucket_location" {
  description = "Location of the state bucket"
  type        = string
  default     = "asia-northeast1"
}

variable "state_bucket_soft_delete_days" {
  description = "Soft delete retention of the state bucket in days (0 disables, otherwise 7-90)"
  type        = number
  default     = 30

  validation {
    condition     = floor(var.state_bucket_soft_delete_days) == var.state_bucket_soft_delete_days && (var.state_bucket_soft_delete_days == 0 || (var.state_bucket_soft_delete_days >= 7 && var.state_bucket_soft_delete_days <= 90))
    error_message = "state_bucket_soft_delete_days must be an integer: 0 or between 7 and 90."
  }
}

variable "state_bucket_noncurrent_days" {
  description = "Delete a noncurrent state version once it has been noncurrent this many days AND state_bucket_num_newer_versions newer versions exist. Set both to 0 to keep every version (setting only one to 0 is rejected)."
  type        = number
  default     = 90

  validation {
    condition     = var.state_bucket_noncurrent_days >= 0 && floor(var.state_bucket_noncurrent_days) == var.state_bucket_noncurrent_days
    error_message = "state_bucket_noncurrent_days must be a non-negative integer."
  }
}

variable "state_bucket_num_newer_versions" {
  description = "See state_bucket_noncurrent_days. Both conditions must hold (AND) before a noncurrent version is deleted."
  type        = number
  default     = 20

  validation {
    condition     = var.state_bucket_num_newer_versions >= 0 && floor(var.state_bucket_num_newer_versions) == var.state_bucket_num_newer_versions
    error_message = "state_bucket_num_newer_versions must be a non-negative integer."
  }
}

variable "labels" {
  description = "Labels to apply to the project"
  type        = map(string)
  default     = {}
}

variable "bootstrap_project_id" {
  description = "The project ID of the infra-bootstrap project that hosts the WIF pool"
  type        = string
  default     = "infra-bootstrap"
}

# WIF principalSet パスの組み立てに使う infra-bootstrap project の数値 project number。
# 以前は data.google_project で読み取っていたが、それには Factory SA が infra に
# 対する read role を持つ必要があった。action から直接渡すことで Factory SA の
# infra footprint をゼロにする (最小権限)。
# 関連: scripts/bootstrap/_commands/grant_iam.sh
variable "bootstrap_project_number" {
  description = "The numeric project number of the infra-bootstrap project (for WIF principalSet path)"
  type        = string
}

variable "workload_identity_pool_id" {
  description = "Workload Identity Pool ID"
  type        = string
  default     = "terraform-cloud"
}

variable "workload_identity_provider_id" {
  description = "Workload Identity Provider ID. Passed through as output for downstream modules (WIF principalSet uses pool ID only)."
  type        = string
  default     = "terraform-cloud"
}

variable "org_id" {
  description = "The numeric ID of the organization to create the project under. At least one of org_id or folder_id must be specified. If folder_id is set, org_id is ignored."
  type        = string
  default     = null
}

variable "folder_id" {
  description = "The numeric ID of the folder to create the project under. Takes precedence over org_id if both are set."
  type        = string
  default     = null
}

variable "deletion_policy" {
  description = "The deletion policy for the project. PREVENT (default), ABANDON, or DELETE."
  type        = string
  default     = "PREVENT"

  validation {
    condition     = contains(["PREVENT", "ABANDON", "DELETE"], var.deletion_policy)
    error_message = "deletion_policy must be one of: PREVENT, ABANDON, DELETE."
  }
}
