# shellcheck shell=bash
# runner に応じて Terraform Cloud Workspace 用か GitHub Actions (terraform 実行) 用の値と、
# (opt-in 時) cloud-run-router の GitHub Actions 用の設定値を stdout に出力する。
# run_apply の末尾と run_print_env から呼ばれる。
print_env() {
  local project_number
  project_number="$(gcloud projects describe "${BOOTSTRAP_PROJECT_ID}" \
    --format='value(projectNumber)')"

  local provider_full_name="projects/${project_number}/locations/global/workloadIdentityPools/${WORKLOAD_IDENTITY_POOL_ID}/providers/${WORKLOAD_IDENTITY_PROVIDER_ID:-}"

  if is_tfc_runner; then
    echo "============================================"
    echo " Terraform Cloud Workspace Variables"
    echo "============================================"
    echo ""
    echo "TFC_GCP_PROVIDER_AUTH=true"
    echo "TFC_GCP_RUN_SERVICE_ACCOUNT_EMAIL=$(sa_email)"
    echo "TFC_GCP_WORKLOAD_PROVIDER_NAME=${provider_full_name}"
    echo "GOOGLE_PROJECT=${BOOTSTRAP_PROJECT_ID}"
    echo ""
  else
    local factory_provider_full_name
    factory_provider_full_name="projects/${project_number}/locations/global/workloadIdentityPools/${WORKLOAD_IDENTITY_POOL_ID}/providers/$(github_provider_id)"
    echo "============================================"
    echo " GitHub Actions (Terraform runner) Values"
    echo "============================================"
    echo ""
    echo "# Workload Identity provider and the Factory SA to impersonate:"
    echo "GCP_WORKLOAD_IDENTITY_PROVIDER=${factory_provider_full_name}"
    echo "GCP_FACTORY_SERVICE_ACCOUNT=$(sa_email)"
    echo "BOOTSTRAP_STATE_BUCKET=${BOOTSTRAP_STATE_BUCKET}"
    echo ""
    echo "# Allowed subjects (jobs must run with one of these OIDC 'sub' values):"
    local subject
    # shellcheck disable=SC2086 # 空白区切りの一覧を意図して分割する
    for subject in ${FACTORY_GITHUB_SUBJECTS}; do
      echo "#   ${subject}"
    done
    echo ""
    if [[ -n "${FACTORY_PLAN_GITHUB_SUBJECTS:-}" ]]; then
      echo "# Read-only plan SA (plan jobs; run terraform plan with -lock=false):"
      echo "GCP_FACTORY_PLAN_SERVICE_ACCOUNT=$(plan_sa_email)"
      echo "# Allowed subjects for the plan SA:"
      # shellcheck disable=SC2086 # 空白区切りの一覧を意図して分割する
      for subject in ${FACTORY_PLAN_GITHUB_SUBJECTS}; do
        echo "#   ${subject}"
      done
      echo ""
    fi
    echo "# Usage in workflow:"
    echo "#   permissions:"
    echo "#     id-token: write"
    echo "#   - uses: google-github-actions/auth@v3"
    echo "#     with:"
    echo "#       workload_identity_provider: \${{ secrets.GCP_WORKLOAD_IDENTITY_PROVIDER }}"
    echo "#       service_account: \${{ secrets.GCP_FACTORY_SERVICE_ACCOUNT }}"
    echo "#"
    echo "# Terraform backend:"
    echo "#   terraform {"
    echo "#     backend \"gcs\" {"
    echo "#       bucket = \"${BOOTSTRAP_STATE_BUCKET}\""
    echo "#       prefix = \"project-factory/<service>\""
    echo "#     }"
    echo "#   }"
    echo ""
  fi
  if is_tfc_runner && [[ -n "${BOOTSTRAP_STATE_BUCKET:-}" ]]; then
    echo "# Terraform state bucket (optional for tfc): ${BOOTSTRAP_STATE_BUCKET}"
    echo ""
  fi

  if [[ "${ENABLE_CLOUD_RUN_DEPLOY_SETUP:-false}" == "true" ]]; then
    local github_provider_full_name="projects/${project_number}/locations/global/workloadIdentityPools/${WORKLOAD_IDENTITY_POOL_ID}/providers/$(github_provider_id)"

    echo "============================================"
    echo " GitHub Actions Repository Variables / Secrets"
    echo "============================================"
    echo ""
    echo "# Set these as Repository Variables (非機微・bootstrap identity は BOOTSTRAP_ に統一):"
    echo "BOOTSTRAP_PROJECT_ID=${BOOTSTRAP_PROJECT_ID}"
    echo "BOOTSTRAP_PROJECT_NUMBER=${project_number}"
    echo "BOOTSTRAP_FOLDER_ID=${BOOTSTRAP_FOLDER_ID:-<folder mode 時のみ。サービス project の fallback 親 folder>}"
    echo "GH_APP_ID=<GitHub App 設定画面の About → App ID 数値>"
    echo ""
    echo "# Set these as Repository Secrets (deploy/WIF 用):"
    echo "GCP_WORKLOAD_IDENTITY_PROVIDER=${github_provider_full_name}"
    echo "GCP_DEPLOY_SERVICE_ACCOUNT=$(deploy_sa_email)"
    echo "GCP_RUNTIME_SERVICE_ACCOUNT=$(runtime_sa_email)"
    echo "DEPLOY_WEBHOOK=<Slack Incoming Webhook URL>"
    echo "GH_APP_PRIVATE_KEY=<GitHub App Private Key PEM 文字列>"
    echo ""
    echo "# Usage in workflow (google-github-actions/auth@v2):"
    echo "#   - uses: google-github-actions/auth@v2"
    echo "#     with:"
    echo "#       workload_identity_provider: \${{ secrets.GCP_WORKLOAD_IDENTITY_PROVIDER }}"
    echo "#       service_account: \${{ secrets.GCP_DEPLOY_SERVICE_ACCOUNT }}"
    echo ""

    # Cloud Run runtime secrets (GCP Secret Manager) の存在状態を表示。
    # 値そのものは表示しない (sensitive)。
    echo "============================================"
    echo " Runtime Secrets (GCP Secret Manager)"
    echo "============================================"
    echo ""
    print_runtime_secret_status "tfc-notification-secret" "→ deploy workflow を実行 (or make setup-router-hmac で直接投入)"
    print_runtime_secret_status "github-app-private-key"  "→ deploy workflow を実行 (or make set-github-app-private-key PEM=... で直接投入)"
    echo ""

    # TFC_NOTIFICATION_SECRET の同期対象 GitHub repo リスト。
    # `.env` の TFC_NOTIFICATION_SECRET_REPOS で管理する。
    # GH_ORG が設定されていれば org-level secret モード、なければ repo-level。
    echo "============================================"
    echo " TFC_NOTIFICATION_SECRET sync targets (.env)"
    echo "============================================"
    echo ""
    if [[ -n "${TFC_NOTIFICATION_SECRET_REPOS:-}" ]]; then
      if [[ -n "${GH_ORG:-}" ]]; then
        echo "  Mode: org-level (GH_ORG=${GH_ORG}, visibility=selected)"
      else
        echo "  Mode: repo-level  (set GH_ORG=<org> in .env for org-level sync)"
      fi
      echo ""
      local repo
      for repo in ${TFC_NOTIFICATION_SECRET_REPOS}; do
        echo "  ✓ ${repo}"
      done
    else
      echo "  (none — set TFC_NOTIFICATION_SECRET_REPOS=\"owner/repo1 owner/repo2\" in .env)"
    fi
    echo ""
  fi
}
