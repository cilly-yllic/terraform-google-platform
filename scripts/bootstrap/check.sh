# shellcheck shell=bash
# `check` subcommand: 既存リソースの状態を検証する (作成は行わない)。
run_check() {
  check_commands
  check_gcloud_auth
  check_required_vars
  check_org_folder
  check_billing_account

  info "Checking Project ${BOOTSTRAP_PROJECT_ID}..."
  if project_exists; then
    info "Project ${BOOTSTRAP_PROJECT_ID} exists."
  else
    info "Project ${BOOTSTRAP_PROJECT_ID} does not exist (will be created on apply)."
  fi

  info "Checking Service Account ${TERRAFORM_PROJECT_FACTORY_SA_ID}..."
  if project_exists && sa_exists; then
    info "Service Account $(sa_email) exists."
  else
    info "Service Account $(sa_email) does not exist (will be created on apply)."
  fi

  info "Checking Workload Identity Pool ${WORKLOAD_IDENTITY_POOL_ID}..."
  if project_exists && pool_exists; then
    info "Workload Identity Pool ${WORKLOAD_IDENTITY_POOL_ID} exists."
  else
    info "Workload Identity Pool ${WORKLOAD_IDENTITY_POOL_ID} does not exist (will be created on apply)."
  fi

  if is_tfc_runner; then
    info "Checking Workload Identity Provider ${WORKLOAD_IDENTITY_PROVIDER_ID}..."
    if project_exists && pool_exists && provider_exists; then
      info "Workload Identity Provider ${WORKLOAD_IDENTITY_PROVIDER_ID} exists."
    else
      info "Workload Identity Provider ${WORKLOAD_IDENTITY_PROVIDER_ID} does not exist (will be created on apply)."
    fi
  else
    info "Checking GitHub WIF Provider $(github_provider_id) (owner: $(github_owner))..."
    if project_exists && pool_exists && github_provider_exists; then
      info "GitHub WIF Provider $(github_provider_id) exists."
    else
      info "GitHub WIF Provider $(github_provider_id) does not exist (will be created on apply)."
    fi
    info "Factory SA impersonation will be granted to: ${FACTORY_GITHUB_SUBJECTS}"
    if [[ -n "${FACTORY_PLAN_GITHUB_SUBJECTS:-}" ]]; then
      info "Read-only plan SA $(plan_sa_email) will be impersonable by: ${FACTORY_PLAN_GITHUB_SUBJECTS}"
    elif project_exists && plan_sa_exists; then
      info "Plan SA $(plan_sa_email) exists but FACTORY_PLAN_GITHUB_SUBJECTS is empty (its impersonation will be revoked on apply)."
    fi
    # tfc から移ってきた場合、TFC 用の provider が残っていることがある。このスクリプトは消さない。
    local tfc_provider="${WORKLOAD_IDENTITY_PROVIDER_ID:-terraform-cloud}"
    if project_exists && pool_exists && gcloud iam workload-identity-pools providers describe "${tfc_provider}" \
      --project="${BOOTSTRAP_PROJECT_ID}" --location="global" \
      --workload-identity-pool="${WORKLOAD_IDENTITY_POOL_ID}" &>/dev/null; then
      echo "[WARN]  Terraform Cloud provider '${tfc_provider}' still exists in pool ${WORKLOAD_IDENTITY_POOL_ID}. This script does not remove it." >&2
      echo "[WARN]  When you no longer use Terraform Cloud, disable it: gcloud iam workload-identity-pools providers update-oidc ${tfc_provider} --workload-identity-pool=${WORKLOAD_IDENTITY_POOL_ID} --location=global --project=${BOOTSTRAP_PROJECT_ID} --disabled" >&2
    fi
  fi

  if [[ -n "${BOOTSTRAP_STATE_BUCKET:-}" ]]; then
    report_state_bucket
  else
    info "BOOTSTRAP_STATE_BUCKET not set. State bucket creation will be skipped on apply."
  fi

  if [[ -n "${BUDGET_AMOUNT:-}" ]]; then
    if project_exists; then
      info "Checking Budget '$(budget_display_name)'..."
      if budget_exists; then
        info "Budget '$(budget_display_name)' already exists."
      else
        info "Budget '$(budget_display_name)' does not exist (will be created on apply)."
      fi
    else
      info "Budget check deferred: bootstrap project does not exist yet. '$(budget_display_name)' will be created on apply."
    fi
  else
    info "BUDGET_AMOUNT not set. Budget creation will be skipped on apply."
  fi

  if [[ "${ENABLE_CLOUD_RUN_DEPLOY_SETUP:-false}" == "true" ]]; then
    info "Checking Cloud Run runtime SA $(runtime_sa_id)..."
    if project_exists && runtime_sa_exists; then
      info "Runtime SA $(runtime_sa_email) exists."
    else
      info "Runtime SA $(runtime_sa_email) does not exist (will be created on apply)."
    fi

    info "Checking Cloud Run deploy SA $(deploy_sa_id)..."
    if project_exists && deploy_sa_exists; then
      info "Deploy SA $(deploy_sa_email) exists."
    else
      info "Deploy SA $(deploy_sa_email) does not exist (will be created on apply)."
    fi

    info "Checking GitHub WIF Provider $(github_provider_id)..."
    if project_exists && pool_exists && github_provider_exists; then
      info "GitHub WIF Provider $(github_provider_id) exists."
    else
      info "GitHub WIF Provider $(github_provider_id) does not exist (will be created on apply)."
    fi

    info "Checking org policy override 'iam.allowedPolicyMemberDomains' (allowAll: true)..."
    if project_exists && org_policy_allow_all_users_overridden; then
      info "Override is in place (allUsers can be bound as Cloud Run invoker)."
    else
      info "Override is NOT set on ${BOOTSTRAP_PROJECT_ID} (will be applied on apply)."
    fi

    local secret
    for secret in tfc-notification-secret github-app-private-key; do
      info "Checking runtime secret container '${secret}'..."
      if project_exists && runtime_secret_exists "${secret}"; then
        info "  Container '${secret}' exists."
      else
        info "  Container '${secret}' does not exist (will be created on apply)."
      fi
    done
  else
    info "ENABLE_CLOUD_RUN_DEPLOY_SETUP not set. Cloud Run deploy resource creation will be skipped on apply."
  fi

  info "Check completed."
}
