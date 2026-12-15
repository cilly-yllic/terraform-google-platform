module "project_factory" {
  source = "../../../modules/project-bootstrap"

  # --- Required ---
  project_id                   = "myservice-prd-001"
  project_name                 = "My Service Production"
  billing_account_id           = "XXXXXX-XXXXXX-XXXXXX"
  terraform_service_account_id = "terraform-myservice-prd"

  # --- Who can impersonate the Terraform SA (at least one) ---
  # Terraform Cloud の workspace から:
  # tfc_workspace_name = "myservice-prd"
  # GitHub Actions のジョブから (environment の subject を推奨。PR のジョブは provider 側で弾かれる):
  github_actions_subjects = ["repo:my-org/infrastructure:environment:tf-prd"]

  # --- Project placement (at least one of org_id / folder_id is required) ---
  org_id    = "123456789012"
  folder_id = "987654321098" # Takes precedence over org_id when both are set

  # --- Optional ---
  deletion_policy = "PREVENT"

  # --- Terraform state bucket in the target project ---
  create_state_bucket           = true # => "myservice-prd-001-tfstate"
  state_bucket_location         = "asia-northeast1"
  state_bucket_soft_delete_days = 30

  labels = {
    env     = "prd"
    service = "myservice"
  }

  # infra-bootstrap project の数値 project number (WIF principalSet パス組み立て用、必須)。
  bootstrap_project_id          = "my-infra-bootstrap"
  bootstrap_project_number      = "123456789012"
  workload_identity_pool_id     = "my-terraform-pool"
  workload_identity_provider_id = "my-terraform-provider"
}
