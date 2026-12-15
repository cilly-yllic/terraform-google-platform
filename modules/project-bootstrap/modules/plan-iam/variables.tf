variable "project_id" {
  description = "The target GCP project ID"
  type        = string
}

variable "service_account_email" {
  description = "Email of the read-only plan SA"
  type        = string
}

variable "service_account_name" {
  description = "Fully-qualified name of the read-only plan SA (projects/{project}/serviceAccounts/{email})"
  type        = string
}

variable "project_roles" {
  description = "Project roles of the read-only plan SA"
  type        = list(string)
}

variable "bootstrap_project_number" {
  description = "The numeric project number of the bootstrap project"
  type        = string
}

variable "workload_identity_pool_id" {
  description = "The Workload Identity Pool ID"
  type        = string
}

variable "github_actions_subjects" {
  description = "GitHub Actions OIDC subjects allowed to impersonate the plan SA"
  type        = list(string)
}

variable "github_actions_subject_attribute" {
  description = "Workload Identity provider attribute that carries the GitHub OIDC subject"
  type        = string
}
