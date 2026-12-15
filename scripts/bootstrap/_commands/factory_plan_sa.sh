# shellcheck shell=bash
# 読み取り専用の plan 用 SA (任意。BOOTSTRAP_RUNNER=github-actions で FACTORY_PLAN_GITHUB_SUBJECTS を書いたときだけ)。
#
# Factory SA はプロジェクトを作れる強い SA なので、それに成り代われる job には承認者を付けたい。
# 一方で plan は何も変えないので、承認なしで回したい。そのために、見るだけの SA を別に作り、
# plan の job にはこちらに成り代わらせる (apply の job だけが Factory SA を使う)。
#
# 付けるもの:
#   - folder (BOOTSTRAP_FOLDER_ID があれば) か org に、読み取りの role だけ
#       roles/browser                          プロジェクト・folder・課金の紐付けを読む
#       roles/iam.securityReviewer             IAM policy を読む
#       roles/serviceusage.serviceUsageViewer  有効な API を読む
#       roles/iam.serviceAccountViewer         SA を読む
#       roles/storage.bucketViewer             バケットの設定を読む (中身は読めない)
#     データ (Firestore・BigQuery・Storage の中身など) を読める roles/viewer は付けない
#   - state バケット (BOOTSTRAP_STATE_BUCKET) の中身の読み取り (roles/storage.objectViewer)。
#     書けないので、plan は state の lock を取らずに `terraform plan -lock=false` で動かす
#   - FACTORY_PLAN_GITHUB_SUBJECTS の subject への成り代わり (Factory SA と同じ
#     attribute.factory_subject の形。pull_request の subject は拒否する)
#
# FACTORY_PLAN_GITHUB_SUBJECTS を空に戻したら、成り代わりの binding だけを外す
# (SA と role は残す。要らなければ手で消す)。

FACTORY_PLAN_FOLDER_ROLES=(
  roles/browser
  roles/iam.securityReviewer
  roles/serviceusage.serviceUsageViewer
  roles/iam.serviceAccountViewer
  roles/storage.bucketViewer
)

plan_sa_id() {
  echo "${TERRAFORM_PROJECT_FACTORY_PLAN_SA_ID:-${TERRAFORM_PROJECT_FACTORY_SA_ID}-plan}"
}

plan_sa_email() {
  echo "$(plan_sa_id)@${BOOTSTRAP_PROJECT_ID}.iam.gserviceaccount.com"
}

plan_sa_exists() {
  gcloud iam service-accounts describe "$(plan_sa_email)" \
    --project="${BOOTSTRAP_PROJECT_ID}" &>/dev/null
}

# apply から呼ぶ。FACTORY_PLAN_GITHUB_SUBJECTS が空で SA も無ければ何もしない。
reconcile_factory_plan_sa() {
  if [[ -z "${FACTORY_PLAN_GITHUB_SUBJECTS:-}" ]]; then
    if plan_sa_exists; then
      info "FACTORY_PLAN_GITHUB_SUBJECTS is empty. Revoking impersonation of $(plan_sa_email) (the SA and its roles are kept)."
      reconcile_github_impersonation "$(plan_sa_email)" "" FACTORY_PLAN_GITHUB_SUBJECTS
    fi
    return
  fi

  if plan_sa_exists; then
    info "Plan SA $(plan_sa_email) already exists."
  else
    info "Creating read-only plan SA $(plan_sa_id)..."
    gcloud iam service-accounts create "$(plan_sa_id)" \
      --project="${BOOTSTRAP_PROJECT_ID}" \
      --display-name="${TERRAFORM_PROJECT_FACTORY_PLAN_SA_DISPLAY_NAME:-Terraform Project Factory (plan, read-only)}"
    propagate_sleep high "plan SA to be visible to IAM before adding policy bindings"
  fi

  local member role
  member="serviceAccount:$(plan_sa_email)"
  for role in "${FACTORY_PLAN_FOLDER_ROLES[@]}"; do
    if [[ -n "${BOOTSTRAP_FOLDER_ID:-}" ]]; then
      info "  Plan SA folder: ${role}"
      gcloud resource-manager folders add-iam-policy-binding "${BOOTSTRAP_FOLDER_ID}" \
        --member="${member}" --role="${role}" --condition=None --quiet > /dev/null
    else
      info "  Plan SA org: ${role}"
      gcloud organizations add-iam-policy-binding "${ORGANIZATION_ID}" \
        --member="${member}" --role="${role}" --condition=None --quiet > /dev/null
    fi
  done

  gcloud storage buckets add-iam-policy-binding "$(state_bucket_url)" \
    --member="${member}" \
    --role="roles/storage.objectViewer" > /dev/null
  info "  Plan SA state bucket: roles/storage.objectViewer on $(state_bucket_url)"

  reconcile_github_impersonation "$(plan_sa_email)" "${FACTORY_PLAN_GITHUB_SUBJECTS}" FACTORY_PLAN_GITHUB_SUBJECTS
}
