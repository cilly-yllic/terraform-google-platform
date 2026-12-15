# scripts/

Bootstrap スクリプト群のリファレンス。メインスクリプトは [`bootstrap.sh`](bootstrap.sh)。

## bootstrap.sh

`infra-bootstrap` GCP Project / Service Account / Workload Identity Federation を構築するスクリプト。
Terraform Cloud が `terraform-project-factory` SA を OIDC 経由で impersonate できる状態を作ります。

詳細な背景・前提条件・トラブルシューティングは [docs/project-bootstrap/bootstrap.md](../docs/project-bootstrap/bootstrap.md) を参照してください。

---

## クイックスタート

```bash
# 1. .env テンプレートを生成
scripts/bootstrap.sh --init          # 対話形式で .env / .envrc を選択
scripts/bootstrap.sh --init=env      # 非対話で .env を生成
scripts/bootstrap.sh --init=envrc    # 非対話で .envrc を生成 (direnv 向け)

# 2. 生成されたファイルを編集
vi .env

# 3. 設定の自己診断 (GCP API 呼び出しなし)
scripts/bootstrap.sh --dry-run

# 4. GCP 側の事前確認 (API を呼び出してリソース状態を検証)
make bootstrap-check

# 5. リソース作成
make bootstrap

# 6. Terraform Cloud Workspace に設定する値を確認
make bootstrap-print-env

# 7. 消費側 repo (.env GITHUB_REPOSITORY) の GitHub Actions Secrets/Variables を確認・同期
make github-sync          # 差分表示のみ (書き込まない)
make github-sync-apply     # derived (project id/number, WIF provider, SA email, folder id) を set
```

---

## Subcommands

| Subcommand   | 概要 | GCP API 呼び出し |
|-------------- |------|:---------:|
| `check`      | コマンド・認証・環境変数・既存 GCP リソースの状態を検証 | あり |
| `apply`      | bootstrap リソースを作成 (冪等)。内部で `check` を先に実行 | あり |
| `print-env`  | 設定すべき値を出力 (`tfc`: Terraform Cloud Workspace の変数 / `github-actions`: GitHub Actions の値) | あり |
| `state-bucket` | Terraform の state 用バケット (`BOOTSTRAP_STATE_BUCKET`) だけを作る / 設定を合わせる (冪等)。必要な変数は `BOOTSTRAP_PROJECT_ID`・`TERRAFORM_PROJECT_FACTORY_SA_ID`・`BOOTSTRAP_STATE_BUCKET` だけ。runner によらず使える | あり |

```bash
scripts/bootstrap.sh check
scripts/bootstrap.sh apply
scripts/bootstrap.sh print-env
scripts/bootstrap.sh state-bucket
```

Makefile ターゲット経由でも実行できます:

```bash
make bootstrap-check     # -> scripts/bootstrap.sh check
make bootstrap           # -> scripts/bootstrap.sh apply
make bootstrap-print-env # -> scripts/bootstrap.sh print-env
make bootstrap-state-bucket # -> scripts/bootstrap.sh state-bucket
```

---

## Runner (誰が terraform を実行するか)

`.env` の `BOOTSTRAP_RUNNER` で選びます。既定は `tfc` で、指定しなければ従来と同じ動きです。

| | `tfc` (既定) | `github-actions` |
|---|---|---|
| terraform を実行するもの | Terraform Cloud (HCP Terraform) | GitHub Actions |
| state の置き場所 | Terraform Cloud | GCS バケット (`BOOTSTRAP_STATE_BUCKET`。必須) |
| 作る WIF provider | Terraform Cloud 用 (issuer `app.terraform.io`) | GitHub Actions 用 (issuer `token.actions.githubusercontent.com`) |
| Factory SA に成り代われるもの | 名前が `FACTORY_WORKSPACE_PREFIX` で始まる TFC workspace | `FACTORY_GITHUB_SUBJECTS` に書いた subject の job だけ |
| 必須の変数 (共通の分に加えて) | `WORKLOAD_IDENTITY_PROVIDER_ID`・`TFC_ORGANIZATION_NAME` | `FACTORY_GITHUB_SUBJECTS`・`BOOTSTRAP_STATE_BUCKET`・`GITHUB_OWNER` か `GITHUB_REPOSITORY` |
| Cloud Run router 拡張 | 使える | 使えない (TFC の通知の中継なので) |
| `print-env` の出力 | TFC Workspace の変数 | GitHub Actions の値 (provider・Factory SA・バケット・backend の例) |

### `github-actions` の成り代わりの絞り方

- `FACTORY_GITHUB_SUBJECTS` には、GitHub Actions の OIDC token の `sub` をそのまま空白区切りで書きます (例: `repo:your-org/your-infra-repo:environment:production`)。
- binding は、GitHub の provider に足す派生属性 `attribute.factory_subject` で、subject ごとに付けます (`principalSet://…/attribute.factory_subject/<sub>`)。repo 全体 (`attribute.repository`) には付けません。任意のブランチやワークフローから、強い権限を持つ Factory SA に成り代われないようにするためです。
- **PR のジョブは成り代われません。** environment を使う job は、PR から動いても `sub` が `repo:<owner>/<repo>:environment:<name>` になり、`sub` だけでは見分けられません。そこで `attribute.factory_subject` は、PR 系のイベント (`event_name` が `pull_request` で始まるもの) の token では `pull_request` という値になり、どの binding にも当たらないようにしています。
- `pull_request` を含む subject は拒否します。environment ではない subject (`ref:` など) には警告を出します。environment に承認者 (required reviewers) とデプロイ元のブランチの制限を付けるのを推奨します。
- org / repo で `sub` の形をカスタマイズしている場合 (例: `repo:<owner>@<id>/<repo>@<id>:environment:<name>`) は、その形で書きます。owner の部分が GitHub の provider の入口 (`GITHUB_OWNER`、未指定なら `GITHUB_REPOSITORY` の owner) と違うと止まります。
- `FACTORY_GITHUB_SUBJECTS` が正本です。`apply` のたびに、`attribute.factory_subject` の形の binding のうち一覧に無いものを外します。ほかの形の binding (Terraform Cloud の factory workspace など) には触りません。
- 既に GitHub の provider がある場合 (Cloud Run router 拡張で作ったものなど) は、`attribute.factory_subject` を mapping に足します。ほかの属性はそのままです。

### `tfc` から `github-actions` に移る場合

- `BOOTSTRAP_RUNNER="github-actions"` と上の変数を足して `make bootstrap` を流すと、GitHub Actions 用の provider・成り代わりの binding・state 用バケットが足されます (既存のリソースは skip)。
- Terraform Cloud 用の provider と、factory workspace への binding は**消しません**。`make bootstrap-check` が残っていることを知らせるので、Terraform Cloud を使わなくなったら無効にするか消してください。
- 既に bootstrap 済みで `.env` 全体を用意し直したくない場合、バケットだけなら `make bootstrap-state-bucket` で作れます。

## Terraform state bucket

`BOOTSTRAP_STATE_BUCKET` を設定すると、`apply` (または `state-bucket` 単独) で bootstrap プロジェクトに state 用の GCS バケットを作ります。`github-actions` では必須、`tfc` では任意です。

- 場所: `BOOTSTRAP_STATE_BUCKET_LOCATION` (既定 `asia-northeast1`)。作った後は変えられません (違う値のときは警告して既存のまま)
- uniform bucket-level access・公開の禁止 (public access prevention)
- 版の履歴 (object versioning)。state を前の版に戻せます
- soft delete: `BOOTSTRAP_STATE_BUCKET_SOFT_DELETE_DAYS` 日 (既定 30。`0` で無効、それ以外は 7〜90)
- 古い版の片付け (lifecycle): 現行でない版のうち、`BOOTSTRAP_STATE_BUCKET_NONCURRENT_DAYS` 日 (既定 90) 経ち、**かつ**新しい版が `BOOTSTRAP_STATE_BUCKET_NONCURRENT_VERSIONS` (既定 20) 以上あるものを消します。両方を満たすまで残るので、短時間に apply が続いても戻したい版が消えません。現行の版は消しません。`0` にした条件は付けません (両方 `0` なら消しません)
- IAM: 中身の読み書き (`roles/storage.objectAdmin`) を Factory SA にだけ付けます

何度流しても同じ結果になります (既にあれば設定を合わせ直す)。lifecycle は毎回上の内容に置き換えるので、このバケット専用で使ってください。

**注意**: bootstrap プロジェクトの Owner / Editor は、プロジェクトの権限を通して state を読めます。state には秘密の値が入ることがあるので、Owner / Editor を絞ってください。

## Options

| Option | Short | 説明 |
|--------|-------|------|
| `--help` | `-h` | Usage / subcommand / オプション / 環境変数の一覧を表示 |
| `--dry-run` | `-d` | GCP API を呼び出さず、環境変数の充足状況と設定サマリーを表示 |
| `--init` | `-i` | `.env` または `.envrc` のテンプレートを `bootstrap.example.env` から生成 |
| `--init=env` | — | 非対話で `.env` を生成 |
| `--init=envrc` | — | 非対話で `.envrc` (direnv 用 `export` 形式) を生成 |

### `--help`

```bash
scripts/bootstrap.sh --help
scripts/bootstrap.sh -h
```

### `--dry-run`

環境変数の設定状況を一覧表示します。`check` subcommand との違い:

| | `--dry-run` | `check` |
|---|---|---|
| 目的 | `.env` / シェル環境の self-check | GCP 側リソースの存在確認 |
| GCP API 呼び出し | なし | あり |
| `gcloud` 認証 | 不要 | 必要 |

```bash
scripts/bootstrap.sh --dry-run
scripts/bootstrap.sh -d
```

出力例:

```text
[INFO]  Loaded .env from /path/to/.env

============================================
 Required Variables
============================================
  BOOTSTRAP_PROJECT_ID                          in***ot
  BOOTSTRAP_PROJECT_NAME                        in***ot
  BOOTSTRAP_BILLING_ACCOUNT_ID                            XX***XX
  ...

============================================
 Organization / Folder
============================================
  ORGANIZATION_ID                               12***12

============================================
 Optional Variables
============================================
  CONFIRM_BEFORE_APPLY                          true
  ...

[INFO]  All required variables are set. Ready to run 'check' or 'apply'.
```

### `--init`

`scripts/bootstrap.example.env` をベースに `.env` または `.envrc` テンプレートを生成します。

- 既存ファイルが存在する場合は上書きせず、エラーで終了します
- `.envrc` を選択した場合は各変数行の先頭に `export ` が付与されます

```bash
# 対話形式 (1: .env / 2: .envrc を選択)
scripts/bootstrap.sh --init

# 非対話形式
scripts/bootstrap.sh --init=env
scripts/bootstrap.sh --init=envrc
```

---

## 環境変数

テンプレート: [`bootstrap.example.env`](bootstrap.example.env)

### 必須

| 変数名 | 説明 |
|--------|------|
| `BOOTSTRAP_PROJECT_ID` | Bootstrap 用 GCP Project ID |
| `BOOTSTRAP_PROJECT_NAME` | Project の表示名 |
| `BOOTSTRAP_BILLING_ACCOUNT_ID` | 紐付ける Billing Account ID |
| `TERRAFORM_PROJECT_FACTORY_SA_ID` | Terraform 用 Service Account ID |
| `WORKLOAD_IDENTITY_POOL_ID` | WIF Pool ID |

### 必須 (`BOOTSTRAP_RUNNER=tfc`、既定)

| 変数名 | 説明 |
|--------|------|
| `WORKLOAD_IDENTITY_PROVIDER_ID` | Terraform Cloud 用 WIF Provider ID |
| `TFC_ORGANIZATION_NAME` | Terraform Cloud Organization 名 |

### 必須 (`BOOTSTRAP_RUNNER=github-actions`)

| 変数名 | 説明 |
|--------|------|
| `FACTORY_GITHUB_SUBJECTS` | Factory SA に成り代われる job の OIDC `sub` (空白区切り) |
| `BOOTSTRAP_STATE_BUCKET` | Terraform の state 用 GCS バケット名 |
| `GITHUB_OWNER` または `GITHUB_REPOSITORY` | GitHub の provider が受け付ける owner (`GITHUB_OWNER` 未指定なら `GITHUB_REPOSITORY` の owner) |

### 必須 (いずれか一方)

| 変数名 | 説明 |
|--------|------|
| `ORGANIZATION_ID` | GCP 組織の数値 ID |
| `BOOTSTRAP_FOLDER_ID` | GCP フォルダの数値 ID |

両方同時に指定するとエラーになります。いずれか一方のみを設定してください。

### オプション

| 変数名 | デフォルト | 説明 |
|--------|-----------|------|
| `TERRAFORM_PROJECT_FACTORY_SA_DISPLAY_NAME` | `Terraform Project Factory` | SA の表示名 |
| `WORKLOAD_IDENTITY_POOL_DISPLAY_NAME` | `Terraform Cloud` | Pool の表示名 |
| `WORKLOAD_IDENTITY_PROVIDER_DISPLAY_NAME` | `Terraform Cloud` | Provider の表示名 |
| `CONFIRM_BEFORE_APPLY` | `true` | `apply` 実行前に確認プロンプトを表示するか |
| `BOOTSTRAP_RUNNER` | `tfc` | 誰が terraform を実行するか (`tfc` / `github-actions`) |

### オプション (Terraform state bucket)

| 変数名 | デフォルト | 説明 |
|--------|-----------|------|
| `BOOTSTRAP_STATE_BUCKET` | (なし) | 設定するとバケットを作る (`github-actions` では必須) |
| `BOOTSTRAP_STATE_BUCKET_LOCATION` | `asia-northeast1` | 場所。作った後は変えられない |
| `BOOTSTRAP_STATE_BUCKET_SOFT_DELETE_DAYS` | `30` | soft delete の日数 (`0` で無効、それ以外は 7〜90) |
| `BOOTSTRAP_STATE_BUCKET_NONCURRENT_DAYS` | `90` | 現行でない版を消すまでの日数 (`0` でこの条件を付けない) |
| `BOOTSTRAP_STATE_BUCKET_NONCURRENT_VERSIONS` | `20` | これ以上新しい版がある古い版を消す (`0` でこの条件を付けない)。日数と両方を満たしたものだけ消す |

### オプション (Budget)

`BUDGET_AMOUNT` を設定した場合のみ Budget が作成されます。

| 変数名 | デフォルト | 説明 |
|--------|-----------|------|
| `BUDGET_AMOUNT` | — | 月次予算額 (例 `1000`)。未設定なら Budget は作成しない |
| `BUDGET_CURRENCY` | `USD` | 通貨 |
| `BUDGET_DISPLAY_NAME` | `${BOOTSTRAP_PROJECT_NAME} Budget` | Budget の表示名 |
| `BUDGET_SCOPE` | `project` | `project` (Bootstrap Project のみ監視) / `billing-account` (Billing Account 全体) |
| `BUDGET_THRESHOLDS` | `0.1,0.3,0.5,0.9,1.0` | アラート閾値 (カンマ区切り、0.0〜1.0) |

### オプション (Cloud Run router deploy 拡張、`BOOTSTRAP_RUNNER=tfc` のみ)

`ENABLE_CLOUD_RUN_DEPLOY_SETUP="true"` を設定した場合のみ、cloud-run-router を GitHub Actions から Cloud Run にデプロイするための SA / WIF Provider を追加作成します。
詳細は [Cloud Run router deploy 拡張](#cloud-run-router-deploy-拡張-opt-in) セクション参照。

| 変数名 | デフォルト | 説明 |
|--------|-----------|------|
| `ENABLE_CLOUD_RUN_DEPLOY_SETUP` | `false` | `true` で拡張機能を有効化 (opt-in) |
| `GITHUB_REPOSITORY` | — | `owner/repo`。deploy SA の WIF binding (`attribute.repository/<owner>/<repo>`) で deploy を許可する repo (拡張機能有効時は必須) |
| `GITHUB_OWNER` | `GITHUB_REPOSITORY` の owner | GitHub WIF Provider の attribute condition (`assertion.repository_owner == "<owner>"`) で使う **org 単位**のゲート。サービス repo が別 owner の場合のみ明示 |
| `CLOUD_RUN_DEPLOY_SA_ID` | `cloud-run-router-deploy` | deploy SA ID |
| `CLOUD_RUN_DEPLOY_SA_DISPLAY_NAME` | `Cloud Run Router Deploy` | deploy SA 表示名 |
| `CLOUD_RUN_RUNTIME_SA_ID` | `cloud-run-router-runtime` | runtime SA ID (Cloud Run service の実行 identity) |
| `CLOUD_RUN_RUNTIME_SA_DISPLAY_NAME` | `Cloud Run Router Runtime` | runtime SA 表示名 |
| `GITHUB_WIF_PROVIDER_ID` | `github-actions` | GitHub OIDC Provider ID (既存 Pool 内) |
| `GITHUB_WIF_PROVIDER_DISPLAY_NAME` | `GitHub Actions` | GitHub Provider 表示名 |

---

## Cloud Run router deploy 拡張 (opt-in)

`scripts/bootstrap.sh` は、デフォルトでは Terraform Cloud → GCP 用の WIF / SA だけを構成します。`.env` で以下 2 行を有効化することで、**cloud-run-router を GitHub Actions から Cloud Run にデプロイするための追加リソース**も同時に provision できます。

```bash
ENABLE_CLOUD_RUN_DEPLOY_SETUP="true"
GITHUB_REPOSITORY="owner/repo"
```

### 何が追加で作られるか

| リソース | 内容 |
|---------|------|
| API enable | `run.googleapis.com` / `artifactregistry.googleapis.com` / `cloudbuild.googleapis.com` / `secretmanager.googleapis.com` / `orgpolicy.googleapis.com` |
| **runtime SA** (`cloud-run-router-runtime`) | Cloud Run service の実行 identity。`roles/secretmanager.secretAccessor` のみ付与 (TFC_NOTIFICATION_SECRET 等を読む) |
| **deploy SA** (`cloud-run-router-deploy`) | GitHub Actions が impersonate する identity。project 全体に `roles/run.admin` (deploy + `--allow-unauthenticated` 用の `setIamPolicy`) / `roles/artifactregistry.writer` / `roles/cloudbuild.builds.editor` / `roles/storage.admin` / `roles/secretmanager.secretVersionAdder` を付与。**runtime SA リソース限定**で `roles/iam.serviceAccountUser` (`--service-account=<runtime>` 用) + `roles/iam.serviceAccountTokenCreator` (token 発行) を付与 (tokenCreator を project レベルにしないことで、deploy SA が infra 内の他 SA を impersonate する経路を塞ぐ) |
| **GitHub WIF Provider** | 既存 WIF Pool に追加。issuer = `https://token.actions.githubusercontent.com`、attribute condition = `assertion.repository_owner == "${GITHUB_OWNER}"`（**org 単位**ゲート。`GITHUB_OWNER` 未指定時は `GITHUB_REPOSITORY` の owner）。個々の repo 制限は各 SA の WIF binding (`attribute.repository/{owner}/{repo}`) で行う設計 — これにより各サービス repo の GitHub Actions が自分の firebase project の `ci_service_account` を impersonate して deploy できる |
| **WIF binding** | GitHub principalSet → deploy SA への `roles/iam.workloadIdentityUser` |
| **org policy override** (`iam.allowedPolicyMemberDomains` → `allowAll: true`) | bootstrap project スコープに override を set-policy。Cloud Run Router の deploy workflow が `--allow-unauthenticated` で `allUsers → roles/run.invoker` を付けられるようにするため (Domain Restricted Sharing が enforce されていると silent fail する)。アプリ層で HMAC-SHA512 を必ず検証するので IAM 層を public にしても安全 ([`cloud-run-router/src/routes/webhook/index.ts`](../cloud-run-router/src/routes/webhook/index.ts) 参照) |

### 事前権限 (caller 側)

bootstrap を回す principal (例: `user:you@example.com`) には **`roles/orgpolicy.policyAdmin` が必要** です（org または folder スコープ。project スコープには付与不可）。

理由は 2 つ:

1. **常時 (core)**: `set_skip_default_network_policy` が placement (folder/org) に `compute.skipDefaultNetworkCreation` を enforce する。service project は `auto_create_network=false` で作られるため、これを設定しないと作成時に default network 削除で Compute API を要求して 403 になる。
2. **`ENABLE_CLOUD_RUN_DEPLOY_SETUP=true` 時**: `override_org_policy_allow_all_users` が `iam.allowedPolicyMemberDomains` を override する。

加えて folder を `BOOTSTRAP_FOLDER_NAME` で find-or-create する場合は **`roles/resourcemanager.folderCreator`**、project 作成に **`roles/resourcemanager.projectCreator`**、folder への IAM 付与に folder 管理権限が必要（要は org/folder 管理者相当）。

```bash
# org 直下の project の場合
gcloud organizations add-iam-policy-binding <ORG_ID> \
  --member="user:you@example.com" \
  --role="roles/orgpolicy.policyAdmin"

# folder 配下の project の場合
gcloud resource-manager folders add-iam-policy-binding <BOOTSTRAP_FOLDER_ID> \
  --member="user:you@example.com" \
  --role="roles/orgpolicy.policyAdmin"
```

権限が無いと `override_org_policy_allow_all_users` の `set-policy` で:

```
ERROR: (gcloud.org-policies.set-policy) ... Permission 'orgpolicy.policies.create' denied on resource '//cloudresourcemanager.googleapis.com/projects/<bootstrap project>'
```

で abort します。grant 後の IAM propagation は数秒〜2 分。

> Note: bootstrap script は caller 自身に対する IAM grant は行いません (script に self-escalation 経路を埋めると security 上の懸念があるため)。

### deploy SA と runtime SA を分ける理由

最小権限の原則に基づき、**deploy 時に必要な権限** (image push / service deploy 等) と **service の runtime に必要な権限** (Secret 読み取り) を別 SA に分離。`--service-account=<runtime SA>` で deploy することで、Cloud Run service は runtime SA の権限だけで動き、deploy SA の強い権限は service の runtime には残らない。

### セットアップフロー

```bash
# 1. .env に opt-in 設定を追加
echo 'ENABLE_CLOUD_RUN_DEPLOY_SETUP="true"' >> .env
echo 'GITHUB_REPOSITORY="owner/repo"' >> .env

# 2. 事前確認 (新リソースが "does not exist" 表示になるはず)
make bootstrap-check

# 3. 再 apply (既存リソースは skip、新リソースだけ作成される)
make bootstrap

# 4. GitHub Actions に設定すべき値を出力
make bootstrap-print-env
```

`make bootstrap-print-env` の出力には、Terraform Cloud 用の値に加えて GitHub Repository Variables 用の値も含まれます:

```text
============================================
 GitHub Actions Repository Variables / Secrets
============================================

# Variables (非機微・bootstrap identity は BOOTSTRAP_ に統一)
BOOTSTRAP_PROJECT_ID=infra-bootstrap
BOOTSTRAP_PROJECT_NUMBER={number}
BOOTSTRAP_FOLDER_ID={folder mode 時のみ}
# Secrets (deploy/WIF 用)
GCP_WORKLOAD_IDENTITY_PROVIDER=projects/{number}/locations/global/workloadIdentityPools/terraform-cloud/providers/github-actions
GCP_DEPLOY_SERVICE_ACCOUNT=cloud-run-router-deploy@infra-bootstrap.iam.gserviceaccount.com
GCP_RUNTIME_SERVICE_ACCOUNT=cloud-run-router-runtime@infra-bootstrap.iam.gserviceaccount.com
```

これらを GitHub repository の **Settings → Secrets and variables → Actions → Variables** に登録すれば、`google-github-actions/auth@v2` で WIF 認証して `gcloud run deploy` する workflow が組めます (workflow 自体は [cloud-run-router/README.md](../cloud-run-router/README.md) 参照)。

### 既存プロジェクトに後から追加する場合

`bootstrap.sh` は **完全冪等** (全リソースで check-then-skip パターン)。既に `make bootstrap` で TFC 用 WIF / SA を作成済みの環境でも、`.env` に上記 2 行を追加して `make bootstrap` を再実行するだけで、既存リソースは触らず Cloud Run deploy 用リソースだけが追加されます。

---

## Billing IAM 設計

Terraform Project Factory SA が新規 project を作るとき、`billing.resourceAssociations.create` を **対象 billing account に対して** 持っている必要があります (= `roles/billing.user` 相当)。

`make bootstrap` は以下の挙動でこれを満たします:

| 設定パス | 挙動 | カバーされる billing account |
|---|---|---|
| `ORGANIZATION_ID` set | **org-level に `roles/billing.user` を grant** | その org が所有する **全 billing account** (inherit) |
| `BOOTSTRAP_FOLDER_ID` only | folder には billing IAM の親子関係が無いので、`.env` の `BOOTSTRAP_BILLING_ACCOUNT_ID` のみ per-account grant | 指定の 1 件 |

加えて bootstrap project 本体用 (`.env` の `BOOTSTRAP_BILLING_ACCOUNT_ID`) は常に per-account でも grant します (ORG_ID set 時は冗長だが冪等なので no-op、BOOTSTRAP_FOLDER_ID-only setup でもブートストラップが回る保険)。

### なぜ org-level grant を推奨するか

サービス側の `settings.yml` には `environments.<env>.billing_account_id` が env ごとに書かれており、開発の進行に合わせて新しい billing account が追加されることがあります。org-level に `roles/billing.user` を上げておけば、**新規 billing account 追加時に再 grant 操作が不要** で運用負担が下がります。

### セキュリティ面

`roles/billing.user` を org-level に grant しても、増える権限は以下に限定されます:

- ✅ `billing.resourceAssociations.create` / delete (project ↔ billing 紐付け)
- ✅ billing.accounts.get / budgets / credits の **読み取り**
- ❌ billing account 自体の **作成・削除・更新 不可** (`billing.creator` / `billing.admin` の領分)
- ❌ payment info の **書き換え不可** (読み取りのみ)
- ❌ billing account の IAM policy **変更不可**

つまり「project と billing の紐付け」と「読み取り系」のみで、金銭的な操作 (支払い先変更・billing account 自体の削除など) はできません。

加えて、本 SA は元から org-level で `projectCreator` + `projectIamAdmin` を持つ powerful な identity なので、billing.user を追加しても **blast radius は実質的に同等** (project を作れる SA が、付随する billing 連携もできるようになる、というだけ)。

#### 認証バリア (実際の防御線)

- WIF + attribute_condition で `TFC_ORGANIZATION_NAME` で指定した TFC org の workspace 経由しか SA impersonation 不可
- TFC RBAC で workspace 実行ユーザーを絞れる
- Cloud Audit Logs で全 billing API call が記録される

外部攻撃者が直接 SA を握ることはほぼ不可能 (TFC 経由必須)。

### 外部 (別 org) billing account を追加する場合

別 org が所有する reseller billing 等は org-level grant では届かないので、`make grant-billing` で個別に付与します:

```bash
make grant-billing BILLING=01XXXX-XXXXXX-XXXXXX
```

`scripts/grant-billing.sh` が `.env` の SA email を解決して `roles/billing.user` を per-account 付与します (冪等、何度実行しても安全)。

---

## Cloud Run router runtime secrets

Cloud Run service が runtime で読む 2 つの secret (GCP Secret Manager の `tfc-notification-secret` と `github-app-private-key`) は **deploy workflow が GitHub Secrets から自動 sync** する設計です。GitHub Secrets が **single source of truth**。

### データフロー (推奨)

```
[GitHub Org-level Secrets]
   TFC_NOTIFICATION_SECRET        (= TFC HMAC shared secret)
   GH_APP_PRIVATE_KEY    (= GitHub App PEM)
        │ visibility=selected
        ├─ deploy repo (your-org/<deploy-repo>)
        │     ↓ deploy workflow の sync step
        │ [Secret Manager] tfc-notification-secret / github-app-private-key
        │     ↓ Cloud Run --set-secrets
        │ [Cloud Run service] TFC_NOTIFICATION_SECRET / GITHUB_APP_PRIVATE_KEY env
        │
        └─ project repos (your-org/service1, /service2, ...)
              ↓ Action A が secrets.TFC_NOTIFICATION_SECRET を TFC Notification Token として登録
          [TFC Workspace] Notification (HMAC で webhook 署名)
```

### 必要な事前セットアップ

| 作業 | 場所 | 方法 |
|------|------|------|
| 1. `TFC_NOTIFICATION_SECRET` を GitHub Secrets に登録 | org-level (推奨) | `openssl rand -hex 32` で値生成 → GitHub UI / `gh secret set --org <org> --visibility selected --repos <deploy-repo>,<svc1>,<svc2>` |
| 2. `GH_APP_PRIVATE_KEY` を GitHub Secrets に登録 | org-level (推奨) | GitHub App 設定で生成した `.pem` の内容を GitHub Secret に貼り付け |
| 3. bootstrap.sh で Secret Manager container を作成 (opt-in 経由で自動) | GCP | `make bootstrap` (`ENABLE_CLOUD_RUN_DEPLOY_SETUP=true`) |
| 4. deploy SA に `secretVersionAdder` 付与 (opt-in 経由で自動) | GCP | 上記と同じく `make bootstrap` |

3 と 4 は `make bootstrap` opt-in セットアップに既に含まれています。1 と 2 は手動 (org-level secret 設定は単一ポイントなので 1 回だけ)。

### Deploy 時の自動 sync

deploy workflow ([`examples/cloud-run-router-deploy/deploy-cloud-run-router.yml`](../examples/cloud-run-router-deploy/deploy-cloud-run-router.yml) 参照) は Cloud Run deploy 直前に:

```yaml
- name: Sync runtime secrets to Secret Manager
  env:
    TFC_NOTIFICATION_SECRET: ${{ secrets.TFC_NOTIFICATION_SECRET }}
    GH_APP_PRIVATE_KEY: ${{ secrets.GH_APP_PRIVATE_KEY }}
  run: |
    printf '%s' "${TFC_NOTIFICATION_SECRET}"      | gcloud secrets versions add tfc-notification-secret \
      --project="${{ vars.BOOTSTRAP_PROJECT_ID }}" --data-file=-
    printf '%s' "${GH_APP_PRIVATE_KEY}"  | gcloud secrets versions add github-app-private-key \
      --project="${{ vars.BOOTSTRAP_PROJECT_ID }}" --data-file=-
```

を実行し、各 secret に新 version を追加してから Cloud Run の新 revision を deploy。新 revision は最新 version を読むので、**deploy ごとに最新 GitHub Secret 値が確実に runtime に反映** されます。

### Rotation フロー

| Secret | Rotation 手順 |
|--------|-------------|
| **GH_APP_PRIVATE_KEY (PEM)** | (a) GitHub App 設定で新 private key 生成 → `.pem` ダウンロード → (b) GitHub Secret `GH_APP_PRIVATE_KEY` を新値に更新 → (c) deploy を実行 (revision 更新) → 完了 ✓ |
| **TFC_NOTIFICATION_SECRET (HMAC)** | (a) `openssl rand -hex 32` で新値生成 → (b) GitHub Secret `TFC_NOTIFICATION_SECRET` を新値に更新 → (c) deploy を実行 → Cloud Run runtime は新値で動く ✓ ※ ただし **既存 TFC Notification の Token は古い値のまま** なので、Action A を各 project repo で再実行して Notification を上書きする必要がある (現状の Action A は idempotent create のみで Token update path 未対応 — TFC UI で手動更新 or Action A 拡張が必要) |

### 検証 (`make bootstrap-print-env`)

`ENABLE_CLOUD_RUN_DEPLOY_SETUP=true` のとき、`make bootstrap-print-env` の出力に以下 2 セクションが追加され、**全インフラ設定値の状態を一望できる** 設計です:

```text
============================================
 Runtime Secrets (GCP Secret Manager)
============================================

  tfc-notification-secret        ✓ configured (versions: 1)
  github-app-private-key         ✗ 未設定  → deploy workflow を一度実行すれば版が追加される

============================================
 TFC_NOTIFICATION_SECRET sync targets (.env)
============================================

  Mode: org-level (GH_ORG=your-org, visibility=selected)

  ✓ your-org/service1
  ✓ your-org/service2
```

> Note: `(versions: 0)` 状態でも container 自体は bootstrap 完了で作成済み。最初の deploy で version 1 が追加されます。

---

### Fallback: `make` ターゲット (DEPRECATED)

> ⚠️ 以下の make ターゲット (`setup-router-hmac` / `rotate-router-hmac` / `sync-router-hmac` / `set-github-app-private-key`) は **deprecated** です。実行時に警告が出ます。
>
> 通常運用では使用しないでください。GitHub Secrets が source of truth で、deploy workflow が同期します。

これらは以下のケースの fallback として残してあります:

- ローカル開発 / debug 用に直接 Secret Manager を触りたい
- deploy pipeline が動かない緊急時に PEM / HMAC を Secret Manager に直接投入したい
- 初回 bootstrap 完了直後、まだ deploy を一度も走らせていない時の事前検証

```bash
# 直接 HMAC を生成して Secret Manager + GitHub Secret に push
make setup-router-hmac

# 既存値を rotate
make rotate-router-hmac

# 新規 repo に既存値を同期
make sync-router-hmac

# PEM を Secret Manager に直接投入
make set-github-app-private-key PEM=path/to/key.pem
```

`.env` 設定 (org-level / repo-level の切り替え):

```bash
# (推奨) org-level secret: visibility=selected で対象 repo を限定
GH_ORG="your-org"
TFC_NOTIFICATION_SECRET_REPOS="your-org/service1 your-org/service2"

# (fallback) repo-level secret: GH_ORG を未設定にすると各 repo に個別 set
# TFC_NOTIFICATION_SECRET_REPOS="your-org/service1 your-org/service2"
```

---

## `.env` と `.envrc` の使い分け

| ファイル | ロード方法 | 用途 |
|---------|-----------|------|
| `.env` | `source .env` (bootstrap.sh が自動で読む) | 通常利用 |
| `.envrc` | `direnv allow` (シェル進入時に自動ロード) | [direnv](https://direnv.net/) 利用者向け |

`bootstrap.sh` は `.env` を自動で読み込みます。`.envrc` を使う場合は、`direnv allow` でシェルに変数をロードした状態でスクリプトを実行してください (`.env` が存在しない場合はシェル環境の変数を参照します)。

---

## create-billing-account.sh

GCP Billing Account を master billing account 配下に新規作成するスクリプト。
作成した Billing Account ID は `bootstrap.sh` の `.env` (`BOOTSTRAP_BILLING_ACCOUNT_ID`) に設定して使用します。

詳細な背景・前提条件・トラブルシューティングは [docs/project-bootstrap/create-billing-account.md](../docs/project-bootstrap/create-billing-account.md) を参照してください。

> **注意**: master billing account (Reseller / Channel Partner) を持つ場合のみ利用可能です。

### クイックスタート

```bash
# 1. .env.billing テンプレートを生成
scripts/create-billing-account.sh --init          # 対話形式
scripts/create-billing-account.sh --init=env      # 非対話で .env.billing を生成
scripts/create-billing-account.sh --init=envrc    # 非対話で .envrc.billing を生成

# 2. 生成されたファイルを編集
vi .env.billing

# 3. 設定の自己診断 (GCP API 呼び出しなし)
scripts/create-billing-account.sh --dry-run

# 4. GCP 側の事前確認
make create-billing-account-check

# 5. Billing Account 作成
make create-billing-account

# 6. 作成された Billing Account ID を確認
make create-billing-account-print-env
```

### Subcommands

| Subcommand   | 概要 | GCP API 呼び出し |
|-------------- |------|:---------:|
| `check`      | コマンド・認証・環境変数・master billing account の状態を検証 | あり |
| `apply`      | Billing Account を作成 (冪等)。内部で `check` を先に実行 | あり |
| `print-env`  | 作成された Billing Account ID と bootstrap 連携値を出力 | あり |

```bash
make create-billing-account-check     # -> scripts/create-billing-account.sh check
make create-billing-account           # -> scripts/create-billing-account.sh apply
make create-billing-account-print-env # -> scripts/create-billing-account.sh print-env
```

### 環境変数

テンプレート: [`create-billing-account.example.env`](create-billing-account.example.env)

| 変数名 | 必須 | 説明 |
|--------|:---:|------|
| `BILLING_DISPLAY_NAME` | ✓ | 新規 Billing Account の表示名 |
| `MASTER_BILLING_ACCOUNT_ID` | ✓ | 親となる Master Billing Account ID |
| `ORGANIZATION_ID` | — | 紐付ける GCP Organization の数値 ID |
| `CONFIRM_BEFORE_APPLY` | — | `apply` 前の確認プロンプト (default: `true`) |

---

## GitHub Actions Secrets/Variables の同期 (`github-sync`)

`make bootstrap` で infra プロジェクトを作成・設定した後、消費側 repo
(`.env` の `GITHUB_REPOSITORY`) の workflow が参照する Secrets/Variables を
`gh` CLI で確認・同期するヘルパー ([`github-sync.sh`](./github-sync.sh))。

```bash
make github-sync          # check: 現状と desired の差分を表示 (書き込まない)
make github-sync-apply     # apply: derived を set (確認プロンプトあり)
make github-sync-apply YES=1
```

前提: `gh auth login` 済み / `.env` に `GITHUB_REPOSITORY` (owner/repo) 設定済み。

分類 (どこから値が来るか):

| 分類 | 対象 | 挙動 |
|------|------|------|
| **derived** | **vars**: `BOOTSTRAP_PROJECT_ID` / `BOOTSTRAP_PROJECT_NUMBER` / `BOOTSTRAP_FOLDER_ID`、**secrets**: `GCP_WORKLOAD_IDENTITY_PROVIDER` / `GCP_DEPLOY_SERVICE_ACCOUNT` / `GCP_RUNTIME_SERVICE_ACCOUNT` | `.env` + `gcloud` から決定的に導出。`apply` で set。bootstrap identity (project id/number/folder) は非機微なので **Variable** に統一 (旧 `GCP_PROJECT_ID`/`GCP_PROJECT_NUMBER`/`PARENT_FOLDER_ID` の重複を廃止)。SA / WIF provider 系は `ENABLE_CLOUD_RUN_DEPLOY_SETUP=true` の時のみ導出 (それ以外 SKIP) |
| **service** | 各サービス repo (`SERVICE_GITHUB_REPOS`) の `BOOTSTRAP_PROJECT_NUMBER` (var) | サービス repo の deploy.yml が WIF で使う。`apply` で各 repo に set (再作成時の再設定を1コマンドに) |
| **manual** | `GH_APP_ID` (var) / `GH_APP_PRIVATE_KEY` / `DEPLOY_WEBHOOK` / `TFC_TOKEN` (secrets) | 外部から取得する値。存在チェックのみ。同名で `export` していれば `apply` で set |
| **workflow** | `CLOUD_RUN_WEBHOOK_URL` / `TFC_NOTIFICATION_SECRET` (secrets) | 他 workflow (deploy / init-router-hmac) が自動登録。存在チェックのみ |

注意: GitHub Secret は値を読めない (存在のみ判定) ため、derived secret の値ドリフトは
検出できず `apply` で常に上書きになります。Variable は値を比較して DRIFT を表示します。

---

## 関連ドキュメント

- [docs/project-bootstrap/bootstrap.md](../docs/project-bootstrap/bootstrap.md) — 前提条件・実行手順の詳細・トラブルシューティング
- [docs/project-bootstrap/create-billing-account.md](../docs/project-bootstrap/create-billing-account.md) — Billing Account 作成ガイド
- [docs/project-bootstrap/design/iam-policy.md](../docs/project-bootstrap/design/iam-policy.md) — IAM role 付与の設計根拠
- [docs/project-bootstrap/design/wif-attribute-mapping.md](../docs/project-bootstrap/design/wif-attribute-mapping.md) — WIF Attribute Mapping の詳細
