# No root-level locals currently needed.
# Submodule-specific locals (e.g. project_roles, wif_principal) are
# defined in each submodule's main.tf.

locals {
  # plan 用 SA に付けてよいロール (定義済みの読むだけのもの)。variables.tf の validation から参照する
  plan_role_allowlist = [
    "roles/viewer",
    "roles/browser",
    "roles/iam.securityReviewer",
    "roles/iam.roleViewer",
    "roles/serviceusage.serviceUsageViewer",
    "roles/cloudasset.viewer",
  ]
}
