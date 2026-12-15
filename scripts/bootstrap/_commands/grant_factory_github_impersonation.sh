# shellcheck shell=bash
# BOOTSTRAP_RUNNER=github-actions のとき、FACTORY_GITHUB_SUBJECTS に書いた subject
# (GitHub Actions の OIDC token の `sub`) にだけ、Factory SA への成り代わり
# (roles/iam.workloadIdentityUser) を付ける。
#
# attribute.repository (repo 全体) では付けない: PR のジョブや任意のブランチから
# Factory SA (folder/org の projectCreator + projectIamAdmin を持つ強権 SA) に
# 成り代われてしまうため。environment の subject を使い、その environment に
# 承認者 (required reviewers) を付けるのを推奨する。
#
# provider 側の attribute-condition (repository_owner 一致) が外側のゲートとして
# 残るので、「その owner かつ指定の subject」の二重条件になる。
# FACTORY_GITHUB_SUBJECTS から消した subject の binding は消さない (手で外す)。
grant_factory_github_impersonation() {
  local project_number
  project_number="$(gcloud projects describe "${BOOTSTRAP_PROJECT_ID}" \
    --format='value(projectNumber)')"

  local subject member
  # shellcheck disable=SC2086 # 空白区切りの一覧を意図して分割する
  for subject in ${FACTORY_GITHUB_SUBJECTS}; do
    member="principal://iam.googleapis.com/projects/${project_number}/locations/global/workloadIdentityPools/${WORKLOAD_IDENTITY_POOL_ID}/subject/${subject}"
    info "Granting workloadIdentityUser on $(sa_email) to subject ${subject}..."
    gcloud iam service-accounts add-iam-policy-binding "$(sa_email)" \
      --project="${BOOTSTRAP_PROJECT_ID}" \
      --role="roles/iam.workloadIdentityUser" \
      --member="${member}" \
      --quiet > /dev/null
  done

  info "Factory SA impersonation granted to ${FACTORY_GITHUB_SUBJECTS}."
}
