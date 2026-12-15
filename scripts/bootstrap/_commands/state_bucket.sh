# shellcheck shell=bash
# Terraform の state を置く GCS バケット (BOOTSTRAP_STATE_BUCKET) の操作。
#
# 作るバケットの形:
#   - 場所: BOOTSTRAP_STATE_BUCKET_LOCATION (既定 asia-northeast1)。作った後は変えられない
#   - アクセス: uniform bucket-level access (ACL を使わない)・公開の禁止 (public access prevention)
#   - 版の履歴 (object versioning): state を前の版に戻せるようにする
#   - 消したものを戻せる期間 (soft delete): BOOTSTRAP_STATE_BUCKET_SOFT_DELETE_DAYS (既定 30 日。0 で無効)
#   - 古い版の片付け (lifecycle): 現行でない版のうち、BOOTSTRAP_STATE_BUCKET_NONCURRENT_DAYS 日
#     (既定 90) 経ち、**かつ** 新しい版が BOOTSTRAP_STATE_BUCKET_NONCURRENT_VERSIONS (既定 20) 以上
#     あるものを消す。現行の版は消さない。0 を書いた条件は付けない (両方 0 なら消さない)
#   - IAM: 中身の読み書き (roles/storage.objectAdmin) を Factory SA にだけ付ける
#
# lifecycle はこのバケット専用の前提で、毎回上の内容に置き換える (手で足した規則は消える)。
# プロジェクトの Owner / Editor は、プロジェクトの権限を通して中身を読める点に注意
# (state には秘密の値が入ることがある)。

state_bucket_url() {
  echo "gs://${BOOTSTRAP_STATE_BUCKET}"
}

state_bucket_location() {
  echo "${BOOTSTRAP_STATE_BUCKET_LOCATION:-${STATE_BUCKET_DEFAULT_LOCATION}}"
}

state_bucket_soft_delete_days() {
  echo "${BOOTSTRAP_STATE_BUCKET_SOFT_DELETE_DAYS:-${STATE_BUCKET_DEFAULT_SOFT_DELETE_DAYS}}"
}

# バケットが BOOTSTRAP_PROJECT_ID の中にあるか。
# pipefail の下で `cmd | grep -q` は grep が先に終わると cmd が SIGPIPE で落ち、
# 偽の「無い」になりうるので、プロセス置換で渡す。
state_bucket_exists() {
  grep -qx "${BOOTSTRAP_STATE_BUCKET}" < <(gcloud storage buckets list --project="${BOOTSTRAP_PROJECT_ID}" \
    --format='value(name)' 2>/dev/null)
}

# lifecycle の JSON を出す (規則が無ければ空の rule)。
state_bucket_lifecycle_json() {
  local days="${BOOTSTRAP_STATE_BUCKET_NONCURRENT_DAYS:-${STATE_BUCKET_DEFAULT_NONCURRENT_DAYS}}"
  local versions="${BOOTSTRAP_STATE_BUCKET_NONCURRENT_VERSIONS:-${STATE_BUCKET_DEFAULT_NONCURRENT_VERSIONS}}"
  # 両方の条件を 1 つの規則に入れる (同じ規則の条件は AND)。別々の規則にすると、短時間に
  # apply が続いただけで古い版が消え、戻したい版が残らないことがある。0 にした条件は入れない。
  local conditions=""
  if [[ "${days}" -gt 0 ]]; then
    conditions=",\"daysSinceNoncurrentTime\":${days}"
  fi
  if [[ "${versions}" -gt 0 ]]; then
    conditions="${conditions},\"numNewerVersions\":${versions}"
  fi
  if [[ -z "${conditions}" ]]; then
    echo '{"rule":[]}'
    return
  fi
  local rules="{\"action\":{\"type\":\"Delete\"},\"condition\":{\"isLive\":false${conditions}}}"
  echo "{\"rule\":[${rules}]}"
}

ensure_state_bucket() {
  local url location soft_delete
  url="$(state_bucket_url)"
  location="$(state_bucket_location)"
  soft_delete="$(state_bucket_soft_delete_days)"

  info "Enabling APIs for the state bucket: ${STATE_BUCKET_APIS[*]}..."
  gcloud services enable "${STATE_BUCKET_APIS[@]}" --project="${BOOTSTRAP_PROJECT_ID}"

  info "Ensuring Terraform state bucket ${url}..."
  if state_bucket_exists; then
    local current_location
    current_location="$(gcloud storage buckets describe "${url}" --format='value(location)')"
    if [[ "$(to_lower "${current_location}")" != "$(to_lower "${location}")" ]]; then
      echo "[WARN]  ${url} already exists in ${current_location} (BOOTSTRAP_STATE_BUCKET_LOCATION=${location}). The location cannot be changed; keeping it." >&2
    fi
    info "State bucket ${url} already exists. Reconciling its settings..."
  else
    # 他のプロジェクト (他人のものを含む) に同じ名前があると create が 409 で失敗する。
    gcloud storage buckets create "${url}" \
      --project="${BOOTSTRAP_PROJECT_ID}" \
      --location="${location}" \
      --default-storage-class=STANDARD \
      --uniform-bucket-level-access \
      --public-access-prevention
    info "State bucket ${url} created."
  fi

  local soft_delete_flag
  if [[ "${soft_delete}" -eq 0 ]]; then
    soft_delete_flag="--clear-soft-delete"
  else
    soft_delete_flag="--soft-delete-duration=${soft_delete}d"
  fi

  # 規則が 1 つも無い (両方 0) ときは lifecycle を外す (空の rule は受け付けられない)。
  local lifecycle_json lifecycle_file="" lifecycle_flag
  lifecycle_json="$(state_bucket_lifecycle_json)"
  if [[ "${lifecycle_json}" == '{"rule":[]}' ]]; then
    lifecycle_flag="--clear-lifecycle"
  else
    lifecycle_file="$(mktemp)"
    echo "${lifecycle_json}" > "${lifecycle_file}"
    lifecycle_flag="--lifecycle-file=${lifecycle_file}"
  fi

  if ! gcloud storage buckets update "${url}" \
    --uniform-bucket-level-access \
    --public-access-prevention \
    --versioning \
    "${soft_delete_flag}" \
    "${lifecycle_flag}" > /dev/null; then
    [[ -n "${lifecycle_file}" ]] && rm -f "${lifecycle_file}"
    error "Failed to update settings of ${url}."
  fi
  [[ -n "${lifecycle_file}" ]] && rm -f "${lifecycle_file}"
  info "State bucket settings applied (versioning, public access prevention, uniform access, soft delete=${soft_delete}d, lifecycle)."

  gcloud storage buckets add-iam-policy-binding "${url}" \
    --member="serviceAccount:$(sa_email)" \
    --role="roles/storage.objectAdmin" --condition=None > /dev/null
  info "Granted roles/storage.objectAdmin on ${url} to $(sa_email)."
}

# check 用: バケットの有無と、設定が期待どおりかを表示する (変更はしない)。
report_state_bucket() {
  local url
  url="$(state_bucket_url)"
  info "Checking Terraform state bucket ${url}..."
  if ! project_exists || ! state_bucket_exists; then
    info "State bucket ${url} does not exist in ${BOOTSTRAP_PROJECT_ID} (will be created on apply / state-bucket)."
    return
  fi
  local versioning pap ubla
  versioning="$(gcloud storage buckets describe "${url}" --format='value(versioning_enabled)')"
  pap="$(gcloud storage buckets describe "${url}" --format='value(public_access_prevention)')"
  ubla="$(gcloud storage buckets describe "${url}" --format='value(uniform_bucket_level_access)')"
  info "State bucket ${url} exists (versioning=${versioning:-false}, public_access_prevention=${pap:-unset}, uniform_bucket_level_access=${ubla:-false})."
  if [[ "$(to_lower "${versioning}")" != "true" || "${pap}" != "enforced" || "$(to_lower "${ubla}")" != "true" ]]; then
    info "  Some settings differ from the expected ones (will be reconciled on apply / state-bucket)."
  fi
}

# bash 3.2 (macOS の既定) でも動くように ${var,,} を使わない。
to_lower() {
  echo "$1" | tr '[:upper:]' '[:lower:]'
}
