# Bootstrap Guide

## 概要

この bootstrap script は、Terraform Cloud / HCP Terraform が `terraform-project-factory` Service Account を Workload Identity Federation (WIF) / OIDC 経由で impersonate できる状態を作るためのものです。

具体的には以下のリソースを作成します:

- `infra-bootstrap` GCP Project
- `terraform-project-factory` Service Account
- Workload Identity Pool / Provider (Terraform Cloud 用 OIDC)
- factory workspace (派生属性 `terraform_workspace_kind=factory`) から `terraform-project-factory` を impersonate するための IAM binding

Service Account Key JSON は一切作成しません。

Terraform Cloud を使わず、GitHub Actions で terraform を実行して state を GCS に置く運用もできます (`BOOTSTRAP_RUNNER=github-actions`)。その場合は Terraform Cloud 用の provider の代わりに、GitHub Actions 用の provider・指定した job (subject) だけの成り代わり・state 用バケットを作ります。下の「[GitHub Actions で実行する場合](#github-actions-で実行する場合-bootstrap_runnergithub-actions)」を参照してください。

## 前提条件

- `gcloud` CLI がインストール済みであること
- `gcloud auth login` で認証済みであること
- 以下の権限を持つアカウントで実行すること:
  - Organization または Folder に対する `resourcemanager.projects.create`
  - Billing Account に対する `billing.resourceAssociations.create`
  - IAM 関連の管理権限

## 実行手順

### 1. 環境変数ファイルの準備

```bash
cp scripts/bootstrap.example.env .env
vi .env
```

`.env` に組織固有の値を設定してください。

### 2. 事前確認

```bash
make bootstrap-check
```

必要なコマンド、認証状態、環境変数、既存リソースの状態を確認します。作成処理は行いません。

### 3. リソース作成

```bash
make bootstrap
```

以下を順に実行します:

1. 入力値検証 (commands / 認証 / 必須環境変数 / org・folder / billing account)
2. (folder mode 時) `BOOTSTRAP_FOLDER_NAME` から folder を find-or-create し `BOOTSTRAP_FOLDER_ID` を解決
3. `infra-bootstrap` Project 作成
4. Billing Account 紐付け
5. 必要 API 有効化
6. placement (folder/org) に org policy `compute.skipDefaultNetworkCreation` を enforce (default network を作らせない)
7. `terraform-project-factory` Service Account 作成
8. IAM role 付与
9. Workload Identity Pool 作成
10. Workload Identity Provider 作成
11. factory workspace (`terraform_workspace_kind=factory`) → `terraform-project-factory` の WIF binding 作成
12. (`BUDGET_AMOUNT` 設定時のみ) Budget 作成
13. Terraform Cloud Workspace に設定すべき値の出力

`CONFIRM_BEFORE_APPLY="true"` の場合、実行前に確認プロンプトが表示されます。

### 4. Terraform Cloud 設定値の確認

```bash
make bootstrap-print-env
```

出力例:

```text
TFC_GCP_PROVIDER_AUTH=true
TFC_GCP_RUN_SERVICE_ACCOUNT_EMAIL=terraform-project-factory@infra-bootstrap.iam.gserviceaccount.com
TFC_GCP_WORKLOAD_PROVIDER_NAME=projects/{project_number}/locations/global/workloadIdentityPools/terraform-cloud/providers/terraform-cloud
GOOGLE_PROJECT=infra-bootstrap
```

## Terraform Cloud への設定

`make bootstrap-print-env` の出力を、後続の Project Factory Workspace の Environment Variables に設定してください。

- `TFC_GCP_PROVIDER_AUTH` → `true`
- `TFC_GCP_RUN_SERVICE_ACCOUNT_EMAIL` → Service Account email
- `TFC_GCP_WORKLOAD_PROVIDER_NAME` → Workload Identity Provider の full name
- `GOOGLE_PROJECT` → bootstrap Project ID

## GitHub Actions で実行する場合 (`BOOTSTRAP_RUNNER=github-actions`)

`.env` に次を設定して `make bootstrap` を流します (値は例)。

```bash
BOOTSTRAP_RUNNER="github-actions"
GITHUB_REPOSITORY="your-org/your-infra-repo"
FACTORY_GITHUB_SUBJECTS="repo:your-org/your-infra-repo:environment:production"
BOOTSTRAP_STATE_BUCKET="your-infra-bootstrap-tfstate"
```

`TFC_ORGANIZATION_NAME`・`WORKLOAD_IDENTITY_PROVIDER_ID` は要りません。作るもの:

- GitHub Actions 用 OIDC provider (`GITHUB_WIF_PROVIDER_ID`、既定 `github-actions`。入口の条件は `repository_owner`)
- `FACTORY_GITHUB_SUBJECTS` の subject ごとに、`terraform-project-factory` への `roles/iam.workloadIdentityUser` (`principalSet://…/attribute.factory_subject/<sub>`)。PR 系のイベントの job は、environment の subject でも成り代われません。一覧から消した subject の binding は、次の `apply` で外します
- state 用バケット (版の履歴・公開の禁止・soft delete・古い版の片付け・Factory SA にだけ `roles/storage.objectAdmin`)

`make bootstrap-print-env` で、workflow に設定する値 (`GCP_WORKLOAD_IDENTITY_PROVIDER`・`GCP_FACTORY_SERVICE_ACCOUNT`・`BOOTSTRAP_STATE_BUCKET`) と、`google-github-actions/auth` と `backend "gcs"` の書き方の例が出ます。`make github-sync-apply` で、これらを消費側 repo の Secrets / Variables に同期できます。

### 任意: plan を承認なしで回す (読み取り専用の plan 用 SA)

Factory SA はプロジェクトを作れる強い SA なので、成り代われる job (environment) には承認者を付けるのが前提です。plan も同じ SA で動かすと、plan のたびに承認が要ります。`FACTORY_PLAN_GITHUB_SUBJECTS` を書くと、見るだけの SA (`<TERRAFORM_PROJECT_FACTORY_SA_ID>-plan`。`TERRAFORM_PROJECT_FACTORY_PLAN_SA_ID` で変えられる) を作り、plan の job はこちらで動かせます。承認は apply の job だけになります。

```bash
FACTORY_GITHUB_SUBJECTS="repo:your-org/your-infra-repo:environment:production"
FACTORY_PLAN_GITHUB_SUBJECTS="repo:your-org/your-infra-repo:environment:plan"
```

| 付けるもの | 範囲 |
|---|---|
| `roles/browser`・`roles/iam.securityReviewer`・`roles/serviceusage.serviceUsageViewer`・`roles/iam.serviceAccountViewer`・`roles/storage.bucketViewer` | `BOOTSTRAP_FOLDER_ID` の folder (無ければ org) |
| `roles/storage.objectViewer` | state バケット。`FACTORY_PLAN_STATE_PREFIX` (例 `project-factory/`) を書くと、その prefix の下の読み取りと一覧だけ (IAM Conditions) |
| `roles/iam.workloadIdentityUser` | `FACTORY_PLAN_GITHUB_SUBJECTS` の subject (Factory SA と同じ形。PR 系のイベントは拒否) |

- データを読める `roles/viewer` は付けません。読めるのは設定 (メタデータ) と state だけです。ただし `roles/iam.securityReviewer` で、folder (または org) の中の IAM policy は全部読めます
- 同じ state バケットにほかの state や控えを置くなら、`FACTORY_PLAN_STATE_PREFIX` で必ず絞ってください (state には秘密の値が入ることがあります)。prefix での絞り込みは、一覧の条件 `storage.googleapis.com/objectListPrefix` を使います。terraform の gcs backend の `init`・`plan` で動くことは確かめていますが、Google の文書ではこの属性は Credential Access Boundaries 向けとされ、IAM Conditions での動きは保証されていません。確実に分けたいなら、plan に読ませる state だけを置く専用のバケットにしてください
- plan 用 SA の ID を変えるときは、先に `FACTORY_PLAN_GITHUB_SUBJECTS` を空にして `apply` し (古い SA の成り代わりを外す)、それから ID を変えてください
- state を書けないので、plan は `terraform plan -lock=false` で動かします。plan のファイル (`-out`) を apply の job に渡すと、その間に state が変わっていれば terraform が apply を断ります
- plan の environment は承認なしにできますが、デプロイ元のブランチは絞ってください (state には請求アカウントの ID などが入ります)
- `FACTORY_PLAN_GITHUB_SUBJECTS` を空に戻すと、次の `apply` で成り代わりの binding だけを外します (SA と role は残ります)

この runner では Cloud Run router 拡張 (Terraform Cloud の通知の中継) は使えません。複数の apply を順につなぐときは、workflow の job の依存 (`needs`) などで行ってください。

詳しい変数・成り代わりの絞り方・`tfc` から移る手順は [scripts/README.md](../../scripts/README.md#runner-誰が-terraform-を実行するか) を参照してください。

## オプション拡張: cloud-run-router deploy リソース (`BOOTSTRAP_RUNNER=tfc` のみ)

`.env` で `ENABLE_CLOUD_RUN_DEPLOY_SETUP="true"` + `GITHUB_REPOSITORY="owner/repo"` を設定して再実行すると、cloud-run-router を GitHub Actions から Cloud Run にデプロイするためのリソースも同時に provision されます。

### 追加で作られるリソース

1. 追加 API enable
   - `run.googleapis.com` / `artifactregistry.googleapis.com` / `cloudbuild.googleapis.com` / `secretmanager.googleapis.com`
2. **Cloud Run runtime SA** (`cloud-run-router-runtime`)
   - Cloud Run service の実行 identity (最小権限)
   - 付与 role: `roles/secretmanager.secretAccessor` のみ
3. **Cloud Run deploy SA** (`cloud-run-router-deploy`)
   - GitHub Actions が impersonate する identity
   - Project レベル: `roles/run.admin` (deploy + `--allow-unauthenticated` 用の `setIamPolicy`) / `roles/artifactregistry.writer` / `roles/cloudbuild.builds.editor` / `roles/storage.admin` / `roles/secretmanager.secretVersionAdder`
   - runtime SA リソース限定: `roles/iam.serviceAccountUser` (Cloud Run `--service-account=<runtime>` のため) + `roles/iam.serviceAccountTokenCreator` (runtime SA の token 発行。project レベルにせず対象 SA に絞り、他 SA への成り代わりを防ぐ)
4. **GitHub WIF Provider** (既存 Pool 内に追加)
   - issuer: `https://token.actions.githubusercontent.com`
   - attribute condition: `assertion.repository_owner == "${GITHUB_OWNER}"` — **org 単位**のゲート (`GITHUB_OWNER` 未指定時は `GITHUB_REPOSITORY` の owner)。repo 単位の制限は各 SA の WIF binding (`attribute.repository/{owner}/{repo}`) で行う。これによりサービス repo の GitHub Actions が各 firebase project の `ci_service_account` を impersonate して deploy できる
5. **WIF binding**: GitHub principalSet → deploy SA への `roles/iam.workloadIdentityUser`

### deploy SA と runtime SA を分ける理由

最小権限の原則に基づき、deploy 時の権限と service runtime の権限を分離。`gcloud run deploy --service-account=<runtime>` で deploy することで、Cloud Run service は runtime SA の権限だけで動き、強い deploy SA は service 内には残らない。

### 既存プロジェクトへの後付け

`bootstrap.sh` は全リソースで check-then-skip パターンで構成されており**完全冪等**。既に TFC 用 WIF / SA を構築済みの環境でも、`.env` に上記 2 行を追記して `make bootstrap` を再実行するだけで、既存リソースは触らず Cloud Run deploy 用リソースだけが追加されます。

### 設定値の取り出し

`make bootstrap-print-env` の出力に、Terraform Cloud 用に加えて GitHub Actions Repository Variables 用のセクションが追加されます。`GCP_WORKLOAD_IDENTITY_PROVIDER` / `GCP_DEPLOY_SERVICE_ACCOUNT` / `GCP_RUNTIME_SERVICE_ACCOUNT` 等を GitHub repo の Variables に登録して、`google-github-actions/auth@v2` で WIF 認証する workflow を構成します。

詳しくは [scripts/README.md#cloud-run-router-deploy-拡張-opt-in](../../scripts/README.md#cloud-run-router-deploy-拡張-opt-in) を参照。

## 非対象範囲

以下はこの bootstrap script では扱いません:

- Project Factory HCL module の実行
- Firebase Project 化 / Firebase Platform HCL
- Terraform Cloud Workspace の作成・管理 (infra-orchestrator 側の責務)
- Billing Account の台帳管理
- cloud-run-router の container image build / Cloud Run service の deploy 自体 (上記の拡張で provision するのは認証 / 権限基盤のみ)

## トラブルシューティング

### Billing Account 権限不足

```text
ERROR: (gcloud.billing.projects.link) User does not have permission ...
```

`gcloud auth login` で使用しているアカウントに Billing Account の `billing.resourceAssociations.create` 権限があるか確認してください。

### Project 作成権限不足

```text
ERROR: (gcloud.projects.create) ... does not have resourcemanager.projects.create permission
```

Organization または Folder に対する `resourcemanager.projects.create` 権限が必要です。Organization Admin または適切な IAM role を確認してください。

### API 有効化失敗

```text
ERROR: (gcloud.services.enable) PERMISSION_DENIED
```

Project に Billing Account が紐付いていない可能性があります。`make bootstrap-check` で Billing Account の状態を確認してください。

### Service Account 作成失敗

```text
ERROR: (gcloud.iam.service-accounts.create) ... PERMISSION_DENIED
```

`iam.googleapis.com` API が有効化されているか確認してください。`make bootstrap` は API 有効化を先に行いますが、既存 Project に対して手動で実行する場合は API が有効でないことがあります。

### Workload Identity Pool 作成失敗

```text
ERROR: (gcloud.iam.workload-identity-pools.create) ... PERMISSION_DENIED
```

`iam.googleapis.com` および `iamcredentials.googleapis.com` API が有効化されているか確認してください。

### Workload Identity Provider 作成失敗

```text
ERROR: (gcloud.iam.workload-identity-pools.providers.create-oidc) ... ALREADY_EXISTS
```

同名の Provider が既に存在します。`make bootstrap-check` で状態を確認してください。削除済みの Pool/Provider が soft-delete 状態で残っている場合は、`gcloud iam workload-identity-pools undelete` で復元するか、別の ID を使用してください。

### Terraform Cloud から impersonation できない

Terraform Cloud の Run で以下のエラーが出る場合:

```text
Error: could not obtain access token ... PermissionDenied
```

以下を確認してください:

1. `TFC_GCP_WORKLOAD_PROVIDER_NAME` が正しいか (`make bootstrap-print-env` の出力と一致するか)
2. `TFC_GCP_RUN_SERVICE_ACCOUNT_EMAIL` が正しいか
3. Terraform Cloud Organization 名が `.env` の `TFC_ORGANIZATION_NAME` と一致するか

### Attribute Condition 不一致

Terraform Cloud の Run で認証エラーが出る場合、Workload Identity Provider の Attribute Condition を確認してください:

```bash
gcloud iam workload-identity-pools providers describe terraform-cloud \
  --project=infra-bootstrap \
  --location=global \
  --workload-identity-pool=terraform-cloud \
  --format='value(attributeCondition)'
```

出力に含まれる Organization 名が、実際の Terraform Cloud Organization 名と一致しているか確認してください。

### GitHub Actions から認証できない (Cloud Run deploy 拡張使用時)

GitHub Actions の `google-github-actions/auth@v2` で `Failed to generate Google Cloud federated token` が出る場合:

1. **`GCP_WORKLOAD_IDENTITY_PROVIDER` が正しいか** — `make bootstrap-print-env` の出力 (`projects/{number}/locations/global/workloadIdentityPools/.../providers/github-actions`) と一致するか
2. **attribute condition の owner が一致しているか** — provider の condition は `assertion.repository_owner == "<owner>"` の **org 単位**ゲート。`.env` の `GITHUB_OWNER` (未指定時は `GITHUB_REPOSITORY` の owner 部分) と、workflow を走らせている GitHub repo の owner が一致していること

```bash
gcloud iam workload-identity-pools providers describe github-actions \
  --project=infra-bootstrap \
  --location=global \
  --workload-identity-pool=terraform-cloud \
  --format='value(attributeCondition)'
```

3. **deploy SA への binding があるか**

```bash
gcloud iam service-accounts get-iam-policy \
  cloud-run-router-deploy@infra-bootstrap.iam.gserviceaccount.com \
  --format=json | jq '.bindings[] | select(.role == "roles/iam.workloadIdentityUser")'
```

`principalSet://...attribute.repository/<owner>/<repo>` が含まれていることを確認。
