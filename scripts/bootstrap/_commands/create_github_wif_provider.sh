# shellcheck shell=bash
# 既存の WIF Pool (TFC 用) に追加で GitHub Actions 用 OIDC Provider を載せる。
# - issuer は GitHub Actions 固定
# - allowed-audiences は指定しない (= provider full resource name が default audience)
# - attribute condition は **org (repository_owner) 単位**で縛る。
#
# なぜ org 単位か:
#   provider の condition は「誰が federation できるか」の入口ゲート。個々の repo
#   制限は「各 SA の workloadIdentityUser binding の principalSet
#   attribute.repository/{owner}/{repo}」で行う (provider=issuer+org のゲート /
#   binding=repo 単位の精密スコープ)。これにより、各サービス repo の GitHub Actions が
#   それぞれの firebase project の ci_service_account を impersonate して deploy できる。
#   旧実装は単一 repo (assertion.repository == "${GITHUB_REPOSITORY}") に絞っており、
#   bootstrap repo 以外のサービス repo が federation できず、ci_service_account.wif
#   (settings.yml) の repo binding が機能しなかった。
#
#   GITHUB_OWNER 未指定時は GITHUB_REPOSITORY の owner 部分 (owner/repo の owner) を使う。
#   deploy SA 側の binding (grant_github_wif_binding) は引き続き
#   attribute.repository/${GITHUB_REPOSITORY} で bootstrap repo 限定なので、
#   provider を広げても deploy SA への到達は infra repo のみに保たれる。
#
# BOOTSTRAP_RUNNER=github-actions のときは、派生属性 `attribute.factory_subject` を足す:
#   PR 系のイベント (event_name が pull_request で始まるもの: pull_request /
#   pull_request_target / pull_request_review / pull_request_review_comment) の token では
#   "pull_request"、それ以外では sub そのもの。Factory SA への binding はこの属性で付ける
#   (grant_factory_github_impersonation.sh)。environment を使う job は PR のジョブでも
#   sub が `repo:<owner>/<repo>:environment:<name>` になり sub だけでは見分けられないので、
#   イベントで PR のジョブを Factory SA から外す。tfc の runner では足さない (従来どおり)。
github_provider_attribute_mapping() {
  local mapping="google.subject=assertion.sub,\
attribute.repository=assertion.repository,\
attribute.repository_owner=assertion.repository_owner,\
attribute.ref=assertion.ref,\
attribute.actor=assertion.actor,\
attribute.workflow=assertion.workflow"
  if is_github_actions_runner; then
    mapping="${mapping},attribute.factory_subject=$(factory_subject_expression)"
  fi
  echo "${mapping}"
}

factory_subject_expression() {
  echo 'assertion.event_name.startsWith("pull_request") ? "pull_request" : assertion.sub'
}

# provider の今の attribute.factory_subject の式を返す (無ければ空)。
# 読めなければ error で止める (確かめずに Factory SA の binding を付けないため)。
current_factory_subject_expression() {
  local lines line key value
  lines="$(gcloud iam workload-identity-pools providers describe "$(github_provider_id)" \
    --project="${BOOTSTRAP_PROJECT_ID}" \
    --location="global" \
    --workload-identity-pool="${WORKLOAD_IDENTITY_POOL_ID}" \
    --format="flattened(attributeMapping)")" \
    || error "Failed to read the attribute mapping of $(github_provider_id)."
  while IFS= read -r line; do
    key="${line%%:*}"
    if [[ "${key}" == "attributeMapping.attribute.factory_subject" ]]; then
      value="${line#*:}"
      value="${value#"${value%%[![:space:]]*}"}"
      echo "${value}"
      return
    fi
  done <<< "${lines}"
}

# github-actions の runner で、既存の provider の mapping に attribute.factory_subject を
# 正しい式で入れる。ほかの属性は今の式のまま残す (update-oidc は mapping 全体を置き換えるので、
# 今の mapping を読んで組み立て直す)。最後に読み直して、正しい式でなければ止める。
reconcile_factory_subject_mapping() {
  local expected current
  expected="$(factory_subject_expression)"
  current="$(current_factory_subject_expression)"
  if [[ "${current}" == "${expected}" ]]; then
    info "  attribute.factory_subject of $(github_provider_id) is up to date."
    return
  fi

  if [[ -n "${current}" ]]; then
    info "  attribute.factory_subject of $(github_provider_id) differs (${current}). Replacing it..."
  else
    info "  Adding attribute.factory_subject to the attribute mapping of $(github_provider_id)..."
  fi

  local lines line key value rebuilt=""
  lines="$(gcloud iam workload-identity-pools providers describe "$(github_provider_id)" \
    --project="${BOOTSTRAP_PROJECT_ID}" \
    --location="global" \
    --workload-identity-pool="${WORKLOAD_IDENTITY_POOL_ID}" \
    --format="flattened(attributeMapping)")" \
    || error "Failed to read the attribute mapping of $(github_provider_id)."
  while IFS= read -r line; do
    [[ -z "${line}" ]] && continue
    key="${line%%:*}"
    key="${key#attributeMapping.}"
    value="${line#*:}"
    value="${value#"${value%%[![:space:]]*}"}"
    [[ "${key}" == "attribute.factory_subject" ]] && continue
    if [[ "${value}" == *,* ]]; then
      error "Cannot rebuild the attribute mapping of $(github_provider_id): '${key}' contains a comma. Add attribute.factory_subject=$(factory_subject_expression) manually."
    fi
    rebuilt="${rebuilt:+${rebuilt},}${key}=${value}"
  done <<< "${lines}"

  gcloud iam workload-identity-pools providers update-oidc "$(github_provider_id)" \
    --project="${BOOTSTRAP_PROJECT_ID}" \
    --location="global" \
    --workload-identity-pool="${WORKLOAD_IDENTITY_POOL_ID}" \
    --attribute-mapping="${rebuilt},attribute.factory_subject=${expected}" > /dev/null

  current="$(current_factory_subject_expression)"
  if [[ "${current}" != "${expected}" ]]; then
    error "attribute.factory_subject of $(github_provider_id) is still '${current}' after the update. Not granting Factory SA access."
  fi
  info "  Attribute mapping updated."
  propagate_sleep low "WIF provider mapping to be visible before SA binding"
}

create_github_wif_provider() {
  local github_owner expected_condition
  github_owner="$(github_owner)"
  expected_condition="assertion.repository_owner == \"${github_owner}\""

  info "Creating GitHub WIF Provider $(github_provider_id) (org-scoped: ${github_owner})..."
  if github_provider_exists; then
    # 既存 provider が legacy (単一 repo condition) の場合、org 単位 condition に
    # 張り替える migration。
    local current_condition
    current_condition="$(gcloud iam workload-identity-pools providers describe "$(github_provider_id)" \
      --project="${BOOTSTRAP_PROJECT_ID}" \
      --location="global" \
      --workload-identity-pool="${WORKLOAD_IDENTITY_POOL_ID}" \
      --format="value(attributeCondition)" 2>/dev/null || true)"
    if [[ "${current_condition}" != "${expected_condition}" ]]; then
      info "  Existing provider condition differs (${current_condition}). Updating to org-scoped: ${expected_condition}..."
      gcloud iam workload-identity-pools providers update-oidc "$(github_provider_id)" \
        --project="${BOOTSTRAP_PROJECT_ID}" \
        --location="global" \
        --workload-identity-pool="${WORKLOAD_IDENTITY_POOL_ID}" \
        --attribute-condition="${expected_condition}" > /dev/null
      info "  Attribute-condition updated."
    else
      info "GitHub WIF Provider $(github_provider_id) already exists with expected condition."
    fi
    # github-actions の runner では、派生属性 factory_subject を正しい式にそろえる。
    if is_github_actions_runner; then
      reconcile_factory_subject_mapping
    fi
    return
  fi

  gcloud iam workload-identity-pools providers create-oidc "$(github_provider_id)" \
    --project="${BOOTSTRAP_PROJECT_ID}" \
    --location="global" \
    --workload-identity-pool="${WORKLOAD_IDENTITY_POOL_ID}" \
    --display-name="${GITHUB_WIF_PROVIDER_DISPLAY_NAME:-GitHub Actions}" \
    --issuer-uri="${GITHUB_OIDC_ISSUER_URI}" \
    --attribute-mapping="$(github_provider_attribute_mapping)" \
    --attribute-condition="${expected_condition}"

  info "GitHub WIF Provider created (org-scoped: ${github_owner})."
  propagate_sleep low "WIF provider to be visible before SA binding"
}
