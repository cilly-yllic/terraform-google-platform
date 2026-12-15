.PHONY: bootstrap bootstrap-check bootstrap-print-env bootstrap-state-bucket grant-billing
.PHONY: create-billing-account create-billing-account-check create-billing-account-print-env
.PHONY: setup-router-hmac rotate-router-hmac sync-router-hmac set-github-app-private-key
.PHONY: github-sync github-sync-apply

bootstrap:
	bash scripts/bootstrap.sh apply

bootstrap-check:
	bash scripts/bootstrap.sh check

bootstrap-print-env:
	bash scripts/bootstrap.sh print-env

# Terraform の state を置く GCS バケットだけを作る / 設定を合わせる (冪等)。
# bootstrap 済みのプロジェクトに後からバケットを足すときに使う。runner によらず使える。
# 必須: .env の BOOTSTRAP_PROJECT_ID・TERRAFORM_PROJECT_FACTORY_SA_ID・BOOTSTRAP_STATE_BUCKET
bootstrap-state-bucket:
	bash scripts/bootstrap.sh state-bucket

# Grant `roles/billing.user` on billing account(s) to the Terraform Project
# Factory SA. folder mode では bootstrap が org-level billing.user を付けないため、
# 各サービスが使う billing account を `.env` の SERVICE_BILLING_ACCOUNT_IDS に
# 列挙しておき、この target で一括付与する。
# usage:
#   make grant-billing                              # .env の SERVICE_BILLING_ACCOUNT_IDS 全件
#   make grant-billing BILLING=01XXXX-XXXXXX-XXXXXX  # 単一 account のみ
grant-billing:
	bash scripts/grant-billing.sh $(BILLING)

create-billing-account:
	bash scripts/create-billing-account.sh apply

create-billing-account-check:
	bash scripts/create-billing-account.sh check

create-billing-account-print-env:
	bash scripts/create-billing-account.sh print-env

# --- Cloud Run router runtime secrets ---

# Initial setup: generate HMAC, register in Secret Manager,
# sync to TFC_NOTIFICATION_SECRET_REPOS GitHub repos.
setup-router-hmac:
	bash scripts/router-hmac.sh setup

# Rotate: generate new HMAC, add new version, re-sync to all repos.
# Cloud Run service の revision を更新 (再 deploy) しないと latest version
# が読み込まれない点に注意。
rotate-router-hmac:
	bash scripts/router-hmac.sh rotate

# Sync existing latest value to TFC_NOTIFICATION_SECRET_REPOS GitHub repos
# (useful after adding a new repo to the list without rotating the secret).
sync-router-hmac:
	bash scripts/router-hmac.sh sync

# Add GitHub App private key (PEM) to Secret Manager as new version.
# usage: make set-github-app-private-key PEM=path/to/key.pem
set-github-app-private-key:
	@[ -n "$(PEM)" ] || (echo "Usage: make set-github-app-private-key PEM=path/to/key.pem" >&2; exit 1)
	bash scripts/router-pem.sh add "$(PEM)"

# bootstrap 済み infra の値を消費側 repo (.env GITHUB_REPOSITORY) の
# GitHub Actions Secrets / Variables に確認・同期する。
#   make github-sync          # check (差分表示のみ、書き込まない)
#   make github-sync-apply     # derived を set (manual は同名 env を export していれば set)
github-sync:
	bash scripts/github-sync.sh check

github-sync-apply:
	bash scripts/github-sync.sh apply $(if $(YES),--yes)
