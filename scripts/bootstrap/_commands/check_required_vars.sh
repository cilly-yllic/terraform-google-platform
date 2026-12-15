# shellcheck shell=bash
check_required_vars() {
  info "Checking required environment variables..."

  # runner の値を先に確かめる (未知の値ならここで止まる)。subshell の中では
  # error の exit が呼び出し元に伝わらないので、ここでは直接呼ぶ。
  local runner
  bootstrap_runner > /dev/null
  runner="$(bootstrap_runner)"
  info "Runner: ${runner}"

  local missing=() var
  while IFS= read -r var; do
    if [[ -z "${!var:-}" ]]; then
      missing+=("${var}")
    fi
  done < <(required_vars)
  if [[ ${#missing[@]} -gt 0 ]]; then
    error "Missing required environment variables (runner=${runner}): ${missing[*]}"
  fi

  # Cloud Run deploy opt-in には GITHUB_REPOSITORY が必須
  # (WIF Provider の attribute condition で repo を絞り込むため)。
  if [[ "${ENABLE_CLOUD_RUN_DEPLOY_SETUP:-false}" == "true" ]]; then
    if [[ "${runner}" != "tfc" ]]; then
      # cloud-run-router は TFC の Notification を受けて次の Run を起動する中継。
      # TFC を使わない runner では受け取る通知が無い。
      error "ENABLE_CLOUD_RUN_DEPLOY_SETUP=true is only for BOOTSTRAP_RUNNER=tfc (cloud-run-router relays Terraform Cloud notifications). Unset it for runner=${runner}."
    fi
    if [[ -z "${GITHUB_REPOSITORY:-}" ]]; then
      error "GITHUB_REPOSITORY is required when ENABLE_CLOUD_RUN_DEPLOY_SETUP=true (format: owner/repo)"
    fi
    if [[ ! "${GITHUB_REPOSITORY}" =~ ^[^/]+/[^/]+$ ]]; then
      error "GITHUB_REPOSITORY must be in 'owner/repo' format, got: ${GITHUB_REPOSITORY}"
    fi
  fi

  if [[ "${runner}" == "github-actions" ]]; then
    if [[ -z "${GITHUB_OWNER:-}" && -z "${GITHUB_REPOSITORY:-}" ]]; then
      error "GITHUB_OWNER or GITHUB_REPOSITORY is required when BOOTSTRAP_RUNNER=github-actions (the GitHub WIF provider admits tokens of this owner only)"
    fi
    if [[ -z "${GITHUB_OWNER:-}" && ! "${GITHUB_REPOSITORY}" =~ ^[^/]+/[^/]+$ ]]; then
      error "GITHUB_REPOSITORY must be in 'owner/repo' format, got: ${GITHUB_REPOSITORY}"
    fi
    check_github_subjects FACTORY_GITHUB_SUBJECTS true
  fi

  if [[ -n "${FACTORY_PLAN_GITHUB_SUBJECTS:-}" ]]; then
    if [[ "${runner}" != "github-actions" ]]; then
      error "FACTORY_PLAN_GITHUB_SUBJECTS is only for BOOTSTRAP_RUNNER=github-actions."
    fi
    if [[ -z "${BOOTSTRAP_STATE_BUCKET:-}" ]]; then
      error "FACTORY_PLAN_GITHUB_SUBJECTS needs BOOTSTRAP_STATE_BUCKET (the plan SA reads state from it)."
    fi
    check_github_subjects FACTORY_PLAN_GITHUB_SUBJECTS false
  fi
  if [[ "${runner}" == "github-actions" && ( -n "${FACTORY_PLAN_GITHUB_SUBJECTS:-}" || -n "${TERRAFORM_PROJECT_FACTORY_PLAN_SA_ID:-}" ) ]]; then
    check_factory_plan_sa_id
  fi
  if [[ -n "${FACTORY_PLAN_STATE_PREFIX:-}" && ! "${FACTORY_PLAN_STATE_PREFIX}" =~ ^[A-Za-z0-9._/-]+/$ ]]; then
    error "FACTORY_PLAN_STATE_PREFIX must be an object prefix ending with '/' (letters, digits, '.', '_', '-', '/'), e.g. project-factory/"
  fi

  if [[ -n "${BOOTSTRAP_STATE_BUCKET:-}" ]]; then
    check_state_bucket_vars
  fi

  info "All required environment variables are set."
}

# FACTORY_GITHUB_SUBJECTS (空白区切り) の各値を確かめる。
# (後方互換の名前。中身は check_github_subjects)
check_factory_github_subjects() {
  check_github_subjects FACTORY_GITHUB_SUBJECTS true
}

# FACTORY_GITHUB_SUBJECTS / FACTORY_PLAN_GITHUB_SUBJECTS (空白区切り) の各値を確かめる。
# 値は GitHub Actions の OIDC token の `sub` そのもの (WIF の google.subject)。
# 既定の形は `repo:<owner>/<repo>:environment:<name>` や
# `repo:<owner>/<repo>:ref:refs/heads/<branch>`。org / repo で sub の形を
# カスタマイズしている場合 (例: `repo:<owner>@<id>/<repo>@<id>:environment:<name>`)
# もあるので、形は緩く見て、次だけを止める:
#   - `repo:` で始まらない
#   - pull_request の subject (PR のジョブから Factory SA に成り代われてしまう)
#     (environment の subject でも PR のジョブは同じ sub になりうる。それは provider の
#      派生属性 factory_subject で塞ぐ。create_github_wif_provider.sh 参照)
#   - owner が provider の入口 (GITHUB_OWNER / GITHUB_REPOSITORY の owner) と違う
#   - リポジトリで始まる形 (repo:<owner>/<repo>:...) でない。カンマを含む (区切りは空白。カンマで
#     つなぐと 1 つの subject として登録され、どのジョブとも一致しない)
#   - 同じ subject が 2 度ある
#
# FACTORY_PLAN_GITHUB_SUBJECTS (読み取り専用の plan 用 SA) も同じ規則で見る。plan 用は
# 承認なしの job から使う前提なので、environment でない subject でも警告しない。
# $1=変数の名前 $2=environment でない subject を警告するか (true/false)
check_github_subjects() {
  local var_name="$1" warn_non_env="$2"
  local subjects="${!var_name}"
  local owner subject subject_owner seen=" "
  owner="$(github_owner)"
  # shellcheck disable=SC2086 # 空白区切りの一覧を意図して分割する
  for subject in ${subjects}; do
    if [[ "${subject}" == *,* ]]; then
      error "${var_name}: '${subject}' contains ','. Separate subjects with spaces, not commas."
    fi
    if [[ "${subject}" != repo:* ]]; then
      error "${var_name}: '${subject}' must start with 'repo:' (the OIDC 'sub' claim, e.g. repo:<owner>/<repo>:environment:<name>)"
    fi
    if [[ ! "${subject}" =~ ^repo:[^/:]+/[^/:]+:.+$ ]]; then
      error "${var_name}: '${subject}' must look like repo:<owner>/<repo>:<context> (e.g. repo:<owner>/<repo>:environment:<name>)."
    fi
    if [[ "${seen}" == *" ${subject} "* ]]; then
      error "${var_name}: '${subject}' is listed twice."
    fi
    seen="${seen}${subject} "
    if [[ ${#subject} -gt 127 ]]; then
      error "${var_name}: '${subject}' is longer than 127 bytes (the limit of google.subject)."
    fi
    if [[ "${subject}" == *pull_request* ]]; then
      error "${var_name}: '${subject}' is a pull_request subject. Do not let PR jobs impersonate the Factory SA."
    fi
    subject_owner="${subject#repo:}"
    subject_owner="${subject_owner%%/*}"
    subject_owner="${subject_owner%%@*}"
    if [[ "${subject_owner}" != "${owner}" ]]; then
      error "${var_name}: owner of '${subject}' (${subject_owner}) differs from the GitHub WIF provider owner (${owner})."
    fi
    if [[ "${warn_non_env}" == "true" && "${subject}" != *:environment:* ]]; then
      echo "[WARN]  FACTORY_GITHUB_SUBJECTS: '${subject}' is not an environment subject. An environment with required reviewers is recommended for the Factory SA." >&2
    fi
  done
}

# BOOTSTRAP_STATE_BUCKET* の値を確かめる (GCP API は呼ばない)。
check_state_bucket_vars() {
  local bucket="${BOOTSTRAP_STATE_BUCKET}"
  # バケット名の規則のうち、よく踏むもの (3〜63 文字・小文字英数と - _ .・先頭末尾は英数)。
  # ドットを含む名前はドメインの所有確認が要るので止める。
  if [[ ! "${bucket}" =~ ^[a-z0-9][a-z0-9_-]{1,61}[a-z0-9]$ ]]; then
    error "BOOTSTRAP_STATE_BUCKET '${bucket}' is not a valid bucket name (3-63 chars, lowercase letters, digits, '-' and '_', start/end with a letter or digit; dots are not supported here)."
  fi
  if [[ "${bucket}" == goog* || "${bucket}" == *google* ]]; then
    error "BOOTSTRAP_STATE_BUCKET '${bucket}' must not start with 'goog' or contain 'google'."
  fi
  local name
  for name in BOOTSTRAP_STATE_BUCKET_SOFT_DELETE_DAYS BOOTSTRAP_STATE_BUCKET_NONCURRENT_DAYS BOOTSTRAP_STATE_BUCKET_NONCURRENT_VERSIONS; do
    if [[ -n "${!name:-}" && ! "${!name}" =~ ^[0-9]+$ ]]; then
      error "${name} must be a non-negative integer, got: ${!name}"
    fi
  done
  local soft_delete="${BOOTSTRAP_STATE_BUCKET_SOFT_DELETE_DAYS:-${STATE_BUCKET_DEFAULT_SOFT_DELETE_DAYS}}"
  if [[ "${soft_delete}" -ne 0 && ( "${soft_delete}" -lt 7 || "${soft_delete}" -gt 90 ) ]]; then
    error "BOOTSTRAP_STATE_BUCKET_SOFT_DELETE_DAYS must be 0 (disabled) or 7-90, got: ${soft_delete}"
  fi
}

# plan 用 SA の ID (既定 <TERRAFORM_PROJECT_FACTORY_SA_ID>-plan) が SA の ID の規則 (6〜30 文字) に合うか。
check_factory_plan_sa_id() {
  local id
  id="$(plan_sa_id)"
  if [[ ! "${id}" =~ ^[a-z][a-z0-9-]{4,28}[a-z0-9]$ ]]; then
    error "Plan SA ID '${id}' is not a valid service account ID (6-30 chars, lowercase letters, digits and '-'). Set TERRAFORM_PROJECT_FACTORY_PLAN_SA_ID."
  fi
  if [[ "${id}" == "${TERRAFORM_PROJECT_FACTORY_SA_ID}" ]]; then
    error "TERRAFORM_PROJECT_FACTORY_PLAN_SA_ID must differ from TERRAFORM_PROJECT_FACTORY_SA_ID."
  fi
}
