# shellcheck shell=bash
# `state-bucket` subcommand: Terraform の state を置く GCS バケットだけを作る / 設定を合わせる (冪等)。
#
# apply 全体の変数 (billing・folder・WIF など) は要らない。既に bootstrap 済みの
# プロジェクトに、後からバケットだけを足すときに使う。runner によらず使える。
# 必須: BOOTSTRAP_PROJECT_ID・TERRAFORM_PROJECT_FACTORY_SA_ID・BOOTSTRAP_STATE_BUCKET
# (プロジェクトと Factory SA は既にあること)。
run_state_bucket() {
  check_commands
  check_gcloud_auth

  info "Checking required environment variables for state-bucket..."
  local missing=() var
  for var in "${STATE_BUCKET_REQUIRED_VARS[@]}"; do
    if [[ -z "${!var:-}" ]]; then
      missing+=("${var}")
    fi
  done
  if [[ ${#missing[@]} -gt 0 ]]; then
    error "Missing required environment variables: ${missing[*]}"
  fi
  check_state_bucket_vars

  if ! project_exists; then
    error "Project ${BOOTSTRAP_PROJECT_ID} does not exist. Run 'make bootstrap' first."
  fi
  if ! sa_exists; then
    error "Service Account $(sa_email) does not exist. Run 'make bootstrap' first."
  fi

  if [[ "${CONFIRM_BEFORE_APPLY:-true}" == "true" ]]; then
    echo ""
    echo "The following will be created or reconciled:"
    echo "  - Bucket: $(state_bucket_url) (project: ${BOOTSTRAP_PROJECT_ID}, location: $(state_bucket_location))"
    echo "  - Settings: versioning, uniform access, public access prevention, soft delete $(state_bucket_soft_delete_days)d, lifecycle for noncurrent versions"
    echo "  - IAM: roles/storage.objectAdmin -> $(sa_email)"
    echo ""
    read -r -p "Proceed? [y/N] " answer
    if [[ "${answer}" != "y" && "${answer}" != "Y" ]]; then
      info "Aborted."
      exit 0
    fi
  fi

  ensure_state_bucket
  info "State bucket is ready: $(state_bucket_url)"
}
