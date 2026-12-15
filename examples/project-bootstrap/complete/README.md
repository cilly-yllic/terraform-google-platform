# Complete Example

全 input を指定し、labels / WIF / folder 配置を含む完全な利用例。

## Usage

```hcl
module "project_factory" {
  source  = "cilly-yllic/platform/google//modules/project-bootstrap"
  version = "~> 1.0"

  project_id                   = "myservice-prd-001"
  project_name                 = "My Service Production"
  billing_account_id           = "XXXXXX-XXXXXX-XXXXXX"
  terraform_service_account_id = "terraform-myservice-prd"

  # --- Who can impersonate the Terraform SA (at least one) ---
  # Terraform Cloud の workspace から:
  # tfc_workspace_name = "myservice-prd"
  # GitHub Actions のジョブから (environment の subject を推奨。PR のジョブは provider 側で弾かれる):
  github_actions_subjects = ["repo:my-org/infrastructure:environment:tf-prd"]

  org_id    = "123456789012"
  folder_id = "987654321098"  # Takes precedence over org_id

  deletion_policy = "PREVENT"

  # --- Terraform state bucket in the target project ---
  create_state_bucket           = true # => "myservice-prd-001-tfstate"
  state_bucket_location         = "asia-northeast1"
  state_bucket_soft_delete_days = 30

  labels = {
    env     = "prd"
    service = "myservice"
  }

  bootstrap_project_id          = "my-infra-bootstrap"
  bootstrap_project_number      = "123456789012" # 必須: WIF principalSet パス組み立て用
  workload_identity_pool_id     = "my-terraform-pool"
  workload_identity_provider_id = "my-terraform-provider"
}
```

## Inputs

すべての variable を指定した例です。各 variable の詳細は [root README](../../README.md) を参照してください。
