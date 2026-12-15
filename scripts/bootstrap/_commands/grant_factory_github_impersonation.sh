# shellcheck shell=bash
# BOOTSTRAP_RUNNER=github-actions のとき、FACTORY_GITHUB_SUBJECTS に書いた subject
# (GitHub Actions の OIDC token の `sub`) にだけ、Factory SA への成り代わり
# (roles/iam.workloadIdentityUser) を付ける。
#
# binding は provider の派生属性 `attribute.factory_subject` で付ける
# (create_github_wif_provider.sh)。PR 系のイベントの token ではこの属性が
# "pull_request" になるので、environment の subject を使う PR のジョブも成り代われない。
#
# attribute.repository (repo 全体) では付けない: 任意のブランチ・ワークフローから
# Factory SA (folder/org の projectCreator + projectIamAdmin を持つ強権 SA) に
# 成り代われてしまうため。environment の subject を使い、その environment に
# 承認者 (required reviewers) とデプロイ元のブランチの制限を付けるのを推奨する。
#
# provider 側の attribute-condition (repository_owner 一致) が外側のゲートとして
# 残るので、「その owner かつ指定の subject かつ PR 系のイベントでない」の条件になる。
#
# FACTORY_GITHUB_SUBJECTS が正本: このスクリプトが付ける形 (attribute.factory_subject)
# の binding のうち、一覧に無いものは外す。それ以外の binding (TFC の factory
# workspace など) は触らない。
factory_subject_member() { # $1=project_number $2=subject
  echo "principalSet://iam.googleapis.com/projects/${1}/locations/global/workloadIdentityPools/${WORKLOAD_IDENTITY_POOL_ID}/attribute.factory_subject/${2}"
}

grant_factory_github_impersonation() {
  local project_number
  project_number="$(gcloud projects describe "${BOOTSTRAP_PROJECT_ID}" \
    --format='value(projectNumber)')"

  local subject member desired=()
  # shellcheck disable=SC2086 # 空白区切りの一覧を意図して分割する
  for subject in ${FACTORY_GITHUB_SUBJECTS}; do
    member="$(factory_subject_member "${project_number}" "${subject}")"
    desired+=("${member}")
    info "Granting workloadIdentityUser on $(sa_email) to subject ${subject}..."
    gcloud iam service-accounts add-iam-policy-binding "$(sa_email)" \
      --project="${BOOTSTRAP_PROJECT_ID}" \
      --role="roles/iam.workloadIdentityUser" \
      --member="${member}" \
      --quiet > /dev/null
  done

  # 一覧から消えた subject の binding を外す (このスクリプトが付ける形のものだけ)。
  # policy が読めなければ止める (読めないまま「外した」と報告しない)。
  local managed_prefix current d found members
  managed_prefix="principalSet://iam.googleapis.com/projects/${project_number}/locations/global/workloadIdentityPools/${WORKLOAD_IDENTITY_POOL_ID}/attribute.factory_subject/"
  members="$(gcloud iam service-accounts get-iam-policy "$(sa_email)" \
    --project="${BOOTSTRAP_PROJECT_ID}" \
    --flatten="bindings[].members" \
    --filter="bindings.role=roles/iam.workloadIdentityUser" \
    --format="value(bindings.members)")" \
    || error "Failed to read the IAM policy of $(sa_email). Bindings for subjects removed from FACTORY_GITHUB_SUBJECTS were NOT revoked."
  while IFS= read -r current; do
    [[ -z "${current}" ]] && continue
    [[ "${current}" == "${managed_prefix}"* ]] || continue
    found=false
    for d in "${desired[@]}"; do
      if [[ "${d}" == "${current}" ]]; then
        found=true
        break
      fi
    done
    if [[ "${found}" == "false" ]]; then
      info "Revoking workloadIdentityUser on $(sa_email) from ${current#"${managed_prefix}"} (not in FACTORY_GITHUB_SUBJECTS)..."
      gcloud iam service-accounts remove-iam-policy-binding "$(sa_email)" \
        --project="${BOOTSTRAP_PROJECT_ID}" \
        --role="roles/iam.workloadIdentityUser" \
        --member="${current}" \
        --quiet > /dev/null
    fi
  done <<< "${members}"

  info "Factory SA impersonation reconciled to: ${FACTORY_GITHUB_SUBJECTS}"
}
