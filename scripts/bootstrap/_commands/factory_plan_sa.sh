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
#     FACTORY_PLAN_STATE_PREFIX (例: project-factory/) を書くと、その prefix の下だけに絞る (IAM Conditions。
#     object の名前と、一覧の prefix (storage.googleapis.com/objectListPrefix) の条件。terraform の gcs backend の
#     init (一覧) と plan で動くことを確かめているが、objectListPrefix は Google の文書では Credential Access
#     Boundaries 向けとされ、IAM Conditions での動きは保証されていない。確実に分けたいなら、plan に読ませる
#     state だけを置く専用のバケットにする)。
#     同じバケットにほかの state や控えを置くなら必ず絞る。state には秘密の値が入ることがある)。
#     書けないので、plan は state の lock を取らずに `terraform plan -lock=false` で動かす
#   - FACTORY_PLAN_GITHUB_SUBJECTS の subject への成り代わり (Factory SA と同じ
#     attribute.factory_subject の形。pull_request の subject は拒否する)
#
# plan 用 SA はこのスクリプト専用で、state バケットでのこの SA の objectViewer はこのスクリプトが持ち主として
# 付け直す (ほかで付けた分も外す)。読み直しの後に別の人が IAM を変えた場合までは防げない。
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

# 有ると 0、無い (NOT_FOUND) と 1。それ以外の失敗 (権限・API) は止める (無いと見なして外し損ねない)。
plan_sa_exists() {
  local out
  if out="$(gcloud iam service-accounts describe "$(plan_sa_email)" \
    --project="${BOOTSTRAP_PROJECT_ID}" --format='value(email)' 2>&1)"; then
    return 0
  fi
  if [[ "${out}" == *NOT_FOUND* || "${out}" == *"does not exist"* ]]; then
    return 1
  fi
  error "Failed to check the plan SA $(plan_sa_email): ${out}"
}

# apply から呼ぶ。FACTORY_PLAN_GITHUB_SUBJECTS が空で SA も無ければ何もしない。
# TERRAFORM_PROJECT_FACTORY_PLAN_SA_ID を変えるときは、先に FACTORY_PLAN_GITHUB_SUBJECTS を空にして apply し
# (古い SA の成り代わりを外す)、それから ID を変える。
reconcile_factory_plan_sa() {
  if [[ -z "${FACTORY_PLAN_GITHUB_SUBJECTS:-}" && -z "${TERRAFORM_PROJECT_FACTORY_PLAN_SA_ID:-}" ]] \
    && ! plan_sa_id_valid; then
    return # 使っていない。既定の ID が SA の規則に合わない (Factory SA の ID が長い) なら、その SA は有りえない
  fi
  # ID は一覧が空でも確かめる (Factory SA と同じ ID なら、Factory SA の binding を外してしまう)
  check_factory_plan_sa_id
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

  grant_factory_plan_state_read "${member}"

  reconcile_github_impersonation "$(plan_sa_email)" "${FACTORY_PLAN_GITHUB_SUBJECTS}" FACTORY_PLAN_GITHUB_SUBJECTS
}

# state バケットの読み取りを付け直す。prefix があれば、その下の object の読み取りと、その prefix での一覧だけ。
# 前に付けた binding (条件の有無・違う prefix) は外してから付ける (FACTORY_PLAN_STATE_PREFIX を正本にする)。
grant_factory_plan_state_read() {
  local member="$1" url prefix
  url="$(state_bucket_url)"
  prefix="${FACTORY_PLAN_STATE_PREFIX:-}"
  # 前の binding (条件の有無・違う prefix) を外す。今の policy を読み、有るときだけ外す (gcloud の文言に頼らない)
  local policy
  policy="$(plan_state_read_bindings "${url}" "${member}")"
  if [[ -n "${policy}" ]]; then
    gcloud storage buckets remove-iam-policy-binding "${url}" \
      --member="${member}" --role="roles/storage.objectViewer" --all > /dev/null \
      || error "Failed to remove the plan SA's previous read access on ${url}."
  fi
  if [[ -z "${prefix}" ]]; then
    gcloud storage buckets add-iam-policy-binding "${url}" \
      --member="${member}" --role="roles/storage.objectViewer" --condition=None > /dev/null
    echo "[WARN]  Plan SA can read every object in ${url}. Set FACTORY_PLAN_STATE_PREFIX if the bucket holds other state or backups." >&2
    info "  Plan SA state bucket: roles/storage.objectViewer on ${url}"
    return
  fi
  # 式にカンマを含むので --condition ではなく、ファイルで渡す
  local cond_file
  cond_file="$(mktemp)"
  cat > "${cond_file}" <<EOF_COND
title: plan-state-read
description: read state under ${prefix} only
expression: >-
  resource.name.startsWith("projects/_/buckets/${BOOTSTRAP_STATE_BUCKET}/objects/${prefix}")
  || api.getAttribute("storage.googleapis.com/objectListPrefix", "").startsWith("${prefix}")
EOF_COND
  if ! gcloud storage buckets add-iam-policy-binding "${url}" \
    --member="${member}" --role="roles/storage.objectViewer" \
    --condition-from-file="${cond_file}" > /dev/null; then
    rm -f "${cond_file}"
    error "Failed to grant the plan SA read access on ${url} (under ${prefix})."
  fi
  rm -f "${cond_file}"
  # 読み直して、条件なしの読み取りが残っていないかを確かめる
  # 読み直して、この SA の読み取りが今付けた 1 つ (条件 plan-state-read) だけかを確かめる
  policy="$(plan_state_read_bindings "${url}" "${member}")"
  if [[ "$(printf '%s\n' "${policy}" | grep -c .)" != "1" || "${policy}" != "plan-state-read" ]]; then
    error "The plan SA has unexpected read access on ${url} (conditions: ${policy//$'\n'/, }). Fix it by hand."
  fi
  info "  Plan SA state bucket: roles/storage.objectViewer on ${url} (only under ${prefix})"
}

# この SA の state バケットの objectViewer の binding の条件の title を 1 行ずつ出す (条件なしは NO_CONDITION)。
plan_state_read_bindings() { # $1=bucket url $2=member
  local rows
  rows="$(gcloud storage buckets get-iam-policy "$1" --flatten='bindings[].members' \
    --format="csv[no-heading,separator='|'](bindings.role,bindings.members,bindings.condition.title)")" \
    || error "Failed to read the IAM policy of $1."
  local row
  while IFS= read -r row; do
    if [[ "${row}" == "roles/storage.objectViewer|$2|"* ]]; then
      local title="${row##*|}"
      echo "${title:-NO_CONDITION}"
    fi
  done <<< "${rows}"
  return 0
}

plan_sa_id_valid() {
  [[ "$(plan_sa_id)" =~ ^[a-z][a-z0-9-]{4,28}[a-z0-9]$ ]]
}
