# shellcheck shell=bash
show_help() {
  cat <<'EOF'
Usage: scripts/bootstrap.sh [OPTIONS] <SUBCOMMAND>

Bootstrap the infra-bootstrap GCP Project, Service Account, and Workload
Identity Federation resources required by the project-bootstrap module.

Terraform can be run by Terraform Cloud (BOOTSTRAP_RUNNER=tfc, default) or by
GitHub Actions with the state in a GCS bucket (BOOTSTRAP_RUNNER=github-actions).

SUBCOMMANDS
  check       Verify prerequisites (commands, auth, env vars, existing
              GCP resources). No changes are made.
  apply       Create all bootstrap resources (idempotent). Runs check
              first, then creates missing resources.
  print-env   Print the values to configure after a successful apply
              (Terraform Cloud Workspace variables for tfc, GitHub Actions
              values for github-actions).
  state-bucket
              Create the Terraform state bucket (BOOTSTRAP_STATE_BUCKET) or
              reconcile its settings (idempotent). Needs only
              BOOTSTRAP_PROJECT_ID, TERRAFORM_PROJECT_FACTORY_SA_ID and
              BOOTSTRAP_STATE_BUCKET; the project and the SA must exist.
              Works for either runner.

OPTIONS
  -h, --help      Show this help message and exit.
  -d, --dry-run   Self-check mode: display environment variable status
                  and configuration summary without calling any GCP API.
  -i, --init      Generate a .env or .envrc template from
                  scripts/bootstrap.example.env.
                  Interactive by default; use --init=env or --init=envrc
                  to skip the prompt.

ENVIRONMENT VARIABLES (loaded from .env)
  Runner:
    BOOTSTRAP_RUNNER                     'tfc' (default) or 'github-actions'

  Required:
    BOOTSTRAP_PROJECT_ID                 GCP Project ID for bootstrap
    BOOTSTRAP_PROJECT_NAME               Display name for the project
    BOOTSTRAP_BILLING_ACCOUNT_ID         Billing Account to link
    TERRAFORM_PROJECT_FACTORY_SA_ID      Service Account ID
    WORKLOAD_IDENTITY_POOL_ID            WIF Pool ID

  Required (BOOTSTRAP_RUNNER=tfc):
    WORKLOAD_IDENTITY_PROVIDER_ID        WIF Provider ID (Terraform Cloud)
    TFC_ORGANIZATION_NAME                Terraform Cloud org name

  Required (BOOTSTRAP_RUNNER=github-actions):
    FACTORY_GITHUB_SUBJECTS              Space-separated OIDC 'sub' values
                                         allowed to impersonate the Factory
                                         SA (e.g. repo:<owner>/<repo>:
                                         environment:<name>). pull_request
                                         subjects are rejected.
    BOOTSTRAP_STATE_BUCKET               GCS bucket for Terraform state
    GITHUB_OWNER or GITHUB_REPOSITORY    Owner admitted by the GitHub WIF
                                         provider (repository_owner)

  Optional (BOOTSTRAP_RUNNER=github-actions):
    FACTORY_PLAN_GITHUB_SUBJECTS         Space-separated OIDC 'sub' values
                                         allowed to impersonate a read-only
                                         plan SA (no approval needed for
                                         plan; run plan with -lock=false)
    FACTORY_PLAN_STATE_PREFIX            Prefix (ending with /) the plan SA
                                         may read in the state bucket
    TERRAFORM_PROJECT_FACTORY_PLAN_SA_ID Plan SA ID
                                         (default: <factory SA ID>-plan)

  Required (one of):
    ORGANIZATION_ID                      Numeric org ID
    BOOTSTRAP_FOLDER_ID                            Numeric folder ID

  Optional:
    TERRAFORM_PROJECT_FACTORY_SA_DISPLAY_NAME
                                         SA display name
    WORKLOAD_IDENTITY_POOL_DISPLAY_NAME  Pool display name
    WORKLOAD_IDENTITY_PROVIDER_DISPLAY_NAME
                                         Provider display name
    CONFIRM_BEFORE_APPLY                 Prompt before apply (default: true)

  Optional (Terraform state bucket — created when BOOTSTRAP_STATE_BUCKET
   is set):
    BOOTSTRAP_STATE_BUCKET               Bucket name (optional for tfc)
    BOOTSTRAP_STATE_BUCKET_LOCATION      Location (default: asia-northeast1).
                                         Cannot be changed after creation.
    BOOTSTRAP_STATE_BUCKET_SOFT_DELETE_DAYS
                                         0 (disabled) or 7-90 (default: 30)
    BOOTSTRAP_STATE_BUCKET_NONCURRENT_DAYS
                                         Noncurrent for at least N days
                                         (default: 90; 0 drops this condition)
    BOOTSTRAP_STATE_BUCKET_NONCURRENT_VERSIONS
                                         At least N newer versions exist
                                         (default: 20; 0 drops this condition)
                                         A noncurrent version is deleted only
                                         when both conditions hold.

  Optional (Budget — created only when BUDGET_AMOUNT is set):
    BUDGET_AMOUNT                        Monthly budget amount (e.g. 1000).
                                         Budget is created only when set.
    BUDGET_CURRENCY                      Budget currency (default: USD)
    BUDGET_DISPLAY_NAME                  Budget display name
                                         (default: "${BOOTSTRAP_PROJECT_NAME} Budget")
    BUDGET_SCOPE                         'project' (default) — monitors
                                         BOOTSTRAP_PROJECT_ID only.
                                         'billing-account' — monitors entire
                                         billing account.
    BUDGET_THRESHOLDS                    Comma-separated alert thresholds as
                                         fractions (default:
                                         0.1,0.3,0.5,0.9,1.0)

  Optional (Cloud Run deploy — created only when
   ENABLE_CLOUD_RUN_DEPLOY_SETUP=true; BOOTSTRAP_RUNNER=tfc only):
    ENABLE_CLOUD_RUN_DEPLOY_SETUP        Set to 'true' to provision GitHub
                                         WIF Provider + deploy/runtime SAs
                                         for cloud-run-router. Default: false.
    GITHUB_REPOSITORY                    'owner/repo' allowed to authenticate
                                         via the GitHub WIF Provider.
                                         Required when ENABLE_CLOUD_RUN_DEPLOY_SETUP=true.
    CLOUD_RUN_DEPLOY_SA_ID               Deploy SA ID
                                         (default: cloud-run-router-deploy)
    CLOUD_RUN_DEPLOY_SA_DISPLAY_NAME     Deploy SA display name
                                         (default: Cloud Run Router Deploy)
    CLOUD_RUN_RUNTIME_SA_ID              Runtime SA ID
                                         (default: cloud-run-router-runtime)
    CLOUD_RUN_RUNTIME_SA_DISPLAY_NAME    Runtime SA display name
                                         (default: Cloud Run Router Runtime)
    GITHUB_WIF_PROVIDER_ID               GitHub OIDC Provider ID
                                         (default: github-actions)
    GITHUB_WIF_PROVIDER_DISPLAY_NAME     Provider display name
                                         (default: GitHub Actions)

EXAMPLES
  # Show this help
  scripts/bootstrap.sh --help

  # Generate .env template
  scripts/bootstrap.sh --init

  # Self-check environment variables
  scripts/bootstrap.sh --dry-run

  # Run full check (calls GCP APIs)
  scripts/bootstrap.sh check

  # Create resources
  scripts/bootstrap.sh apply

  # Print the values to configure (TFC workspace / GitHub Actions)
  scripts/bootstrap.sh print-env

  # Create or reconcile only the Terraform state bucket
  scripts/bootstrap.sh state-bucket

See also: docs/bootstrap.md, scripts/README.md
EOF
}
