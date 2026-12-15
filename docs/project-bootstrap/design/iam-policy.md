# IAM Policy Design

bootstrap script (`scripts/bootstrap.sh`) および `project-bootstrap` module が付与する IAM role の設計根拠と、意図的に付与しない role の例外条件をまとめる。

設計の中心方針:

1. **per-project SA**: env ごとの terraform SA (`terraform-{service}-{env}`) は **作成したターゲット project の中**に作る (infra には作らない)。quota / 課金 / 権限 / ライフサイクルがその project に閉じ、infra に `project 数 × env 数` 分の SA が溜まる問題 (GCP は 1 project あたり SA 100 個上限) を避ける。
2. **強権 SA の利用主体を絞る**: Factory SA (`terraform-project-factory`) は org/folder レベルの project 作成・IAM 権限を持つ強権 SA。これを impersonate できるのは **factory workspace だけ**に限定する。
3. **graceful degradation**: 本リポジトリは公開モジュールのため、GCP folder を使える環境ではより強く封じ込め、folder が無い環境でも一定の security floor を確保する。

---

## 1. bootstrap script が付与する role (caller = org/folder admin が実行)

### Factory SA `terraform-project-factory` — Organization または Folder レベル

| Role | 理由 | スコープの考え方 |
|------|------|------------------|
| `roles/resourcemanager.projectCreator` | サービス用 GCP Project を作成する | **folder 推奨**。`BOOTSTRAP_FOLDER_ID` 設定時は folder に付与し、作成可能範囲をその folder 内に限定。`ORGANIZATION_ID` のみの場合は org 全体 (floor) |
| `roles/resourcemanager.projectIamAdmin` | 作成した Project の per-env SA に owner を付与する | 同上。folder 限定が望ましい |

> **folder vs org**: `projectCreator` は性質上 org か folder にしか付与できない (まだ存在しない project には付与できないため)。folder を用意できる環境では folder を指定し、Factory SA が触れる範囲をその folder 内に封じ込めること。bootstrap は `BOOTSTRAP_FOLDER_NAME` (display name) から folder を find-or-create して `BOOTSTRAP_FOLDER_ID` を解決できる (`scripts/bootstrap/_commands/ensure_folder.sh`)。folder mode では folder が org に優先する (`grant_iam.sh`)。folder 無し (org 直下) でも動くが、Factory SA の到達範囲が org 全体になる点を許容する判断が必要。いずれの場合も「Factory SA を *誰が* 使えるか」は §2 の `terraform_workspace_kind=factory` で factory workspace のみに絞られている。
>
> **重要 (folder mode の linkage)**: folder スコープの grant はその folder 内 (配下含む) の project にしか効かない。よって**サービス project も bootstrap の root folder 配下に作成する**必要がある。配置先 folder の優先順位は:
>
> 1. service repo の `settings.yml` の **`folder_id`** (service ごとに事前作成した folder。推奨)
> 2. `dispatch-project-bootstrap` action の `parent_folder_id` input (共通 fallback)
> 3. `parent_organization_id` input (org 直下運用)
>
> いずれも **bootstrap の root folder (`BOOTSTRAP_FOLDER_ID`) の配下**に置くこと (Factory SA の `projectCreator` / `projectIamAdmin` が継承で届く)。root 外 / org 直下に作るとサービス project に grant が届かず、per-env SA への owner 付与が失敗する。service 用 folder は事前作成し ID を settings.yml に書く (TF では作らない = `roles/resourcemanager.folderCreator` 不要)。

### Factory SA — Billing Account レベル

| Role | 理由 |
|------|------|
| `roles/billing.user` | Project に Billing Account を紐付ける |

`ORGANIZATION_ID` 設定時は org-level の `billing.user` も付与する (org 所有の全 billing account に inherit され、新 billing account 追加時の手動 grant が不要になる利便性のため)。最小権限を優先する場合は org-level を外し、`make grant-billing BILLING=<id>` で per-account 付与する。

### Factory SA — infra-bootstrap Project レベル

**付与なし (footprint ゼロ)。**

Factory SA が `project-bootstrap` module 実行時に行う操作はすべて「作成したターゲット project の中」に閉じる (project 作成 / API 有効化 / per-env SA 作成 / owner 付与 / per-env SA への WIF binding)。これらは上記 org/folder ロールと、作成 project への owner で充足する。

かつて必要だった以下は不要になった:

- `roles/iam.serviceAccountAdmin` — 旧設計は per-env SA を infra に作っていたため必要だった。per-project SA 化により SA はターゲット project 内に作るので不要
- `roles/iam.workloadIdentityPoolAdmin` — WIF pool/provider は bootstrap script (人間) が管理し、Factory SA は pool 名を**参照するだけ**で作成・変更しない
- infra project の project number 読み取り (`data.google_project`) — action が渡す `bootstrap_project_number` 変数に置き換えたため、read role すら不要

### Cloud Run Router 用 (任意 / `ENABLE_CLOUD_RUN_DEPLOY_SETUP=true` 時)

Deploy SA (`gcloud run deploy` を実行する GitHub Actions の identity):

| 付与先 | Role | 理由 |
|--------|------|------|
| infra project | `roles/run.admin` | Cloud Run deploy + `allUsers → run.invoker` の setIamPolicy (`run.developer` には含まれない) |
| infra project | `roles/artifactregistry.writer` | image push |
| infra project | `roles/cloudbuild.builds.editor` | `gcloud builds submit` |
| infra project | `roles/storage.admin` | Cloud Build の source upload bucket |
| infra project | `roles/secretmanager.secretVersionAdder` | HMAC / GitHub App key の新 version push |
| **runtime SA リソース** | `roles/iam.serviceAccountUser` | `--service-account=<runtime>` 指定 |
| **runtime SA リソース** | `roles/iam.serviceAccountTokenCreator` | runtime SA の token 発行。**runtime SA 限定** (project レベルにしない) |
| Cloud Build runner SA | `roles/iam.serviceAccountUser` | build job を runner SA として起動 |

Runtime SA (Cloud Run service の実行 identity):

| 付与先 | Role | 理由 |
|--------|------|------|
| infra project | `roles/secretmanager.secretAccessor` | runtime での secret 読み取り |

> **tokenCreator を runtime SA 限定にする理由**: project レベルに付けると Deploy SA が infra 内の**全 SA (Factory SA 含む) の token を発行**でき、GitHub 発火の Deploy SA から Factory SA へ成り代わる経路が生まれる。対象を runtime SA だけに絞ってこの横移動を遮断する。

---

## 2. bootstrap script が付与する WIF binding

### Factory SA の impersonation — factory workspace 限定

```text
roles/iam.workloadIdentityUser
member: principalSet://.../attribute.terraform_workspace_kind/factory
```

`terraform_workspace_kind` は WIF provider の attribute mapping で **workspace 名から導出する派生属性** (workspace 名が `${FACTORY_WORKSPACE_PREFIX}` = default `project-factory-` で始まれば `factory`、それ以外は `service`)。

これにより Factory SA を impersonate できるのは `project-factory-*` workspace だけになり、firebase 設定用の `{service}-{env}` workspace や実験用 workspace からの成り代わりを構造的に塞ぐ。provider 側の attribute-condition (org 一致) が外側のゲートとして残るので、実効条件は「**自 org かつ factory workspace**」。

詳細: [wif-attribute-mapping.md](./wif-attribute-mapping.md)

### Deploy SA の impersonation (任意) — repo 限定

```text
roles/iam.workloadIdentityUser
member: principalSet://.../attribute.repository/{GITHUB_REPOSITORY}
```

---

## 3. project-bootstrap module が付与する role (実行主体 = Factory SA)

### ターゲット Project の最小 API 有効化

per-env SA をターゲット project 内に作るために必要:

- `iam.googleapis.com` (SA 作成に必須)
- `serviceusage.googleapis.com` / `cloudresourcemanager.googleapis.com` (以降の API 操作の前提)

firebase 等その他 API は後段 `firebase-project-platform` 側で有効化する (二重管理を避け、ここは「SA を作るための最小限」に留める)。

### per-env SA `terraform-{service}-{env}` — ターゲット Project レベル

| Role | 理由 |
|------|------|
| `roles/owner` | この SA はそのターゲット project 専用 (1 project = 1 service-env) なので owner で閉じる |

> **owner にした理由**: `firebase-project-platform` module は `google_firebase_project` / Firestore / Storage / Hosting 等を作成し、これには `firebase.admin` 等が必要。個別列挙だと機能追加のたびに権限漏れを起こす。project 単位で隔離されている前提なので owner が素直 (旧 `projectIamAdmin` / `serviceUsageAdmin` / `serviceAccountAdmin` の 3 ロールは owner に内包される)。最小権限を厳格化したい場合は curated set への移行余地あり。

### per-env SA の impersonation (WIF binding) — workspace 限定

```text
roles/iam.workloadIdentityUser
member: principalSet://.../attribute.terraform_workspace/{tfc_workspace_name}
```

`{tfc_workspace_name}` は firebase-platform 側の workspace (`{service}-{env}`)。TFC Workspace から per-env SA を **直接 WIF** で impersonate する (二段 impersonation は使わない)。

GitHub Actions で terraform を動かす場合は、`tfc_workspace_name` の代わりに (または移行の間は併せて) `github_actions_subjects` を指定する。subject ごとに次の束縛ができる。

```text
roles/iam.workloadIdentityUser
member: principalSet://.../attribute.{github_actions_subject_attribute}/{subject}
```

- `{github_actions_subject_attribute}` の既定は `factory_subject`。`scripts/bootstrap.sh` の github-actions モードが作る provider は、この attribute に OIDC の `sub` を入れ、`event_name` が `pull_request` で始まるイベント (`pull_request`・`pull_request_target` など) では `sub` の代わりに `"pull_request"` を入れる。そのため、それらのイベントのジョブは、ここに並べた subject に一致しない ([wif-attribute-mapping.md](./wif-attribute-mapping.md))。
- **前提 (重要)**: principalSet は「pool 全体のうち、この attribute がこの値のもの」を指し、provider を指定しない。同じ pool のほかの provider が、どの ID もこの attribute に写さないこと。別の attribute を使う場合も、`pull_request*` を同じように弾くこと (`assertion.sub` をそのまま写さない)。
- `pull_request*` 以外のイベント (`workflow_run`・`issue_comment` など) は弾かない。信頼できないコードを動かしうるイベントは、承認者・ブランチを絞った GitHub の environment の subject (`repo:OWNER/REPO:environment:NAME`) で防ぐことを推奨する。
- subject は、リポジトリで始まる形 (`repo:OWNER/REPO:...`、不変の ID 入りの `repo:OWNER@ID/REPO@ID:...`) だけを受け付ける。リポジトリで始まらないカスタマイズの subject は、同じ owner のほかのリポジトリでも作れうるため。形は組織・リポジトリの設定 (subject のカスタマイズ、2026-07-15 以降に作られたリポジトリの不変の ID など) で変わるので、実際のトークンの `sub` を確かめて並べる。`pull_request` を含むもの・重複も拒む。`google.subject` に写す provider では 127 バイトの上限もある (bootstrap.sh が検証する)。
- `tfc_workspace_name` と `github_actions_subjects` の少なくとも一方が必要。`tfc_workspace_name` を外すと Terraform Cloud の束縛は消える (既存の state の束縛は `moved` で `workload_identity_user[0]` に移るので、指定したままなら差分は出ない)。

### 読むだけの plan 用 SA (`github_actions_plan_subjects` を書いたときだけ)

承認なしで plan を見せ、apply だけを承認つきにするための SA を、対象のプロジェクトに作る (`plan_service_account_id`)。

```text
roles/viewer, roles/iam.securityReviewer            (plan_project_roles。既定)
roles/storage.objectViewer on <state bucket>        (create_state_bucket = true のときだけ)
roles/iam.workloadIdentityUser
member: principalSet://.../attribute.{github_actions_subject_attribute}/{plan subject}
```

- subject の決まり・前提は `github_actions_subjects` と同じ。同じ subject を両方に書くことはできない (plan のジョブから terraform の SA に届かないようにするため)。plan のジョブは、承認者のいない別の environment (例 `prd-plan`) にし、apply のジョブは承認者のいる environment にする。
- state は読むだけなので、plan は `-lock=false` で動かす。plan と apply の間に state が変わったら、保存した plan の apply は terraform が断る。
- `plan_project_roles` に書けるのは、決まった読むだけの定義済みロールだけ (`roles/viewer`・`roles/browser`・`roles/iam.securityReviewer`・`roles/iam.roleViewer`・`roles/serviceusage.serviceUsageViewer`・`roles/cloudasset.viewer`・`roles/firebaserules.viewer`)。カスタムロール・トークンを作れるロール・SA を使えるロール・データを読むロール・書くロールは断る。refresh にこれより多くの権限が要る stack (例: 読むと秘密の値が返る資源) では plan 用 SA を使えない。
- **読める範囲に気を付ける**: plan の subject を使えるジョブは、承認なしで次を読める。plan の environment は、ブランチを絞り (main だけなど)、信頼できないコードが動かないようにする。
  - state のバケットの中身全部 (ほかの prefix の state・古い版も)。state には秘密の値が入りうる。このバケットを、その stack の state 専用にする (`create_state_bucket` で作るバケットはそのプロジェクトの state 用)
  - `roles/viewer` で読めるもの。**API キーの文字列** (`apikeys.keys.getKeyString`)・**ログ** (アプリが秘密を書いていればそれも)・一部のサービスのデータ (Firestore・BigQuery など) を含む。Secret Manager の値は読めない
  - `roles/iam.securityReviewer` で読める、プロジェクトの IAM のポリシー全部 (変えることはできない)
  - `roles/firebaserules.viewer` を付けたなら、Firebase の rules の中身

### state 用バケット (`create_state_bucket = true` のときだけ)

そのプロジェクトの terraform の state を、そのプロジェクトの中に置くためのバケット `<project_id>-tfstate` (`state_bucket_name` で変更可) を作る。設定は `scripts/bootstrap.sh state-bucket` と同じ。

| 設定 | 値 |
|---|---|
| アクセス | uniform bucket-level access・public access prevention `enforced` |
| 版 | versioning 有効。古い版は「noncurrent になって 90 日たち、かつ新しい版が 20 以上ある」ものだけ消す (1 つの規則の AND。`state_bucket_noncurrent_days`・`state_bucket_num_newer_versions`。両方 0 で全部残す。片方だけ 0 は不可) |
| soft delete | 30 日 (`state_bucket_soft_delete_days`。0 か 7〜90) |
| 削除 | `force_destroy = false`。state が残っている間はバケットを消せない |
| IAM | per-env SA に `roles/storage.objectAdmin` |

モジュールの google provider の下限は 5.41 (もともと `google_project.deletion_policy` が 5.41 以降を必要としていたので、書いてある下限 5.0 を実態に合わせた。`soft_delete_policy` は 5.22 以降なので下限は変わらない。google 5.40.0 では validate が通らず、5.41.0 では通ることを確かめた)。

---

## 4. セキュリティモデル要約

| 軸 | 制御 | 効果 |
|----|------|------|
| **WHO** (誰が強権 SA を使えるか) | `terraform_workspace_kind=factory` (全 consumer 共通の floor) | factory workspace のみが Factory SA を impersonate 可。無関係 workspace を遮断 |
| **WHAT** (強権 SA が触れる範囲) | folder スコープ grant (folder がある環境のみ) | Factory SA の到達範囲を folder 内に封じ込め |
| **per-env の隔離** | SA をターゲット project 内に作成 + owner | quota / 課金 / 権限がその project に閉じる |

folder 無しの floor: Factory SA の到達は org 全体になるが、WHO は factory workspace に限定済み。残留リスクは「compromise された factory workspace が org 全体に影響しうる」ことだが、factory workspace は数が少なく action 経由でのみ作成される統制下にある。folder ありならこのリスクも folder 内に封じ込められる。

---

## 5. 意図的に付与しない role と再付与条件

### Factory SA: infra project レベルのロール全般

**不付与の理由:** §1 の通り、Factory SA の操作はターゲット project 内に閉じ、project number も変数で渡すため infra への standing role は一切不要。

**再付与が必要になる条件:** project-bootstrap module が infra project 自体のリソースを操作する設計に変わった場合。その場合も最小スコープ (必要な read/write role のみ) を infra project レベルで付与する。

### per-env SA → 二段 impersonation 用の token 系ロール

**不付与の理由:** TFC → 各 SA への impersonation は直接 WIF で行い、二段 impersonation 経路を持たない。

**再付与時のスコープ:** 直接 WIF が使えない事情が生じた場合のみ、対象 SA リソース限定で付与 (project レベルにはしない)。設計レビュー必須。
