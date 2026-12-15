# shellcheck shell=bash
# BOOTSTRAP_RUNNER (誰が terraform を実行するか) の解決と、runner ごとの必須変数。
# 値と意味は _constants.sh の SUPPORTED_RUNNERS のコメントを参照。

# 正規化した runner 名を返す。未設定なら tfc。未知の値なら error で止める。
bootstrap_runner() {
  local runner="${BOOTSTRAP_RUNNER:-tfc}"
  local r
  for r in "${SUPPORTED_RUNNERS[@]}"; do
    if [[ "${runner}" == "${r}" ]]; then
      echo "${runner}"
      return
    fi
  done
  error "BOOTSTRAP_RUNNER must be one of: ${SUPPORTED_RUNNERS[*]} (got: ${runner})"
}

is_tfc_runner() {
  [[ "$(bootstrap_runner)" == "tfc" ]]
}

is_github_actions_runner() {
  [[ "$(bootstrap_runner)" == "github-actions" ]]
}

# runner に応じた必須変数の一覧を 1 行 1 つで出す (共通 + runner 固有)。
required_vars() {
  printf '%s\n' "${REQUIRED_VARS[@]}"
  if is_tfc_runner; then
    printf '%s\n' "${TFC_REQUIRED_VARS[@]}"
  else
    printf '%s\n' "${GITHUB_ACTIONS_REQUIRED_VARS[@]}"
  fi
}

# GitHub の provider の入口の owner (GITHUB_OWNER > GITHUB_REPOSITORY の owner 部分)。
github_owner() {
  echo "${GITHUB_OWNER:-${GITHUB_REPOSITORY%%/*}}"
}
