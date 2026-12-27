# Variables reference

Complete reference for each feature variable's nested structure and defaults. For the raw type definitions, see [`variables.tf`](../variables.tf).

<details><summary>Ja</summary>

各機能変数のネスト構造とデフォルト値の完全リファレンス。型定義そのものは [`variables.tf`](../variables.tf) を参照。

</details>

---

## settings.yml placeholders (`${service}` / `${env}` / `${BOOTSTRAP_*}`)

dispatch-firebase-platform Action は settings.yml を読んだ後、`firebase_platform` 配下の **全 string 値**を再帰走査して以下の placeholder を展開する:

| placeholder | 展開される値 | 由来 |
|-------------|------------|------|
| `${service}` | settings.yml の top-level `service:` 値 | yml-internal (lowercase = service repo SoT) |
| `${env}` | 現在 dispatch 中の env key (例: `dev-001`) | yml-internal |
| `${BOOTSTRAP_PROJECT_NUMBER}` | Action input `bootstrap_project_number` の値 | external 注入 (UPPERCASE prefix = orchestrator Secret) |

**命名規約**: lowercase = yml 内由来 / UPPERCASE prefix = orchestrator から Action input 経由で注入されるインフラ識別子。yml を読んだ瞬間に「どこから来る値か」が分かるようにしている。

**fail-fast**: `${BOOTSTRAP_PROJECT_NUMBER}` を参照しているのに Action input が空 / 未指定の場合は展開段階で throw (壊れた literal を後段に流さない)。詳細は [action README](../../actions/dispatch-firebase-platform/README.md#settingsyml-placeholder-expansion) を参照。

### よく使う展開箇所

**globally unique 制約があるフィールド** (env / service prefix を入れないと衝突する):

| field | 使い方 |
|-------|--------|
| `hosting[].site_id` | `${service}-${env}-web` (Firebase Hosting site は globally unique) |
| `storage.buckets[].name` | `${service}-${env}-cdn-assets` (GCS bucket は globally unique) |
| `storage.firestore_backup.bucket_name` | `${service}-${env}-firestore-backup` |
| `storage.buckets[].cors[].origin` | `https://${service}-${env}-lp.web.app` (Hosting site 名と揃える。globally unique ではないが env ごとに値が変わる) |

`auto_prefix = true` を指定すると、自動で `{project_id}-` が付与される (= 短い base name で衝突しない命名を作る用途)。逆に `${service}` / `${env}` 展開で衝突回避済みの場合は `auto_prefix` 指定不要 (default `false`)。

**project-unique 制約があるフィールド** (区別のため env を入れたい):

| field | 使い方 |
|-------|--------|
| `app_hosting[].backend_id` | `${service}-${env}-api` |
| `firestore[].database_id` | `${env}-analytics` (`"(default)"` は固定文字列なのでそのまま) |
| `data_connect[].service_id` | `main` (固定でも可) |
| `data_connect[].cloud_sql.instance_id` | `${service}-${env}-shared-fdc` |
| `data_connect[].cloud_sql.database` | `${env}-main` |

**cosmetic フィールド** (Firebase Console での見分け用):

| field | 使い方 |
|-------|--------|
| `apps[].display_name` | `"${service} ${env} Main"` (App Store / Play Store とは別、Firebase Console 表示のみ) |

**インフラ識別子** (bootstrap project 由来の値):

| field | 使い方 |
|-------|--------|
| `ci_service_account.wif.pool_resource_name` / `service_accounts[].wif.pool_resource_name` | `projects/${BOOTSTRAP_PROJECT_NUMBER}/locations/global/workloadIdentityPools/terraform-cloud` |
| `iam_bindings[].members.<label>` | `principalSet://iam.googleapis.com/projects/${BOOTSTRAP_PROJECT_NUMBER}/locations/global/workloadIdentityPools/terraform-cloud/attribute.repository/my-org/${service}` |

### 主用途

YAML anchor で env を跨いで config を共有しつつ、env 固有の値 (Cloud SQL `instance_id` 等) だけ env-prefix で分離するパターン:

```yaml
service: graphql-svc

_anchors:
  dc_main_cloud_sql: &dc_main_cloud_sql
    instance_id: ${service}-${env}-shared-fdc   # ← Action で展開
    database: main
    tier: db-custom-2-4096

environments:
  dev-001:
    firebase_platform:
      data_connect:
        - service_id: main
          cloud_sql:
            <<: *dc_main_cloud_sql
            tier: db-f1-micro             # dev は小さく override
  prd-001:
    firebase_platform:
      data_connect:
        - service_id: main
          cloud_sql:
            <<: *dc_main_cloud_sql        # 同 anchor を共有
            deletion_protection: true     # prd は protect
```

→ 展開結果:
- dev-001 の `instance_id` = `graphql-svc-dev-001-shared-fdc`
- prd-001 の `instance_id` = `graphql-svc-prd-001-shared-fdc`

### 仕様

- 展開対象は **string 値のみ**。object のキー / number / boolean / null はそのまま
- 未知の placeholder (例: `${unknown}`) はそのまま残る → 後段の HCL render で terraform 用に `$${...}` にエスケープされる (terraform interpolation との混同なし)
- 入力 object は不変 (新オブジェクトを返す)

<details><summary>Ja</summary>

env 跨いで anchor を共有しながら env-specific な値 (instance_id 等) だけ分けたい時に使う placeholder 機構。`${service}` / `${env}` のみサポート、他の `${...}` は terraform 用にスルー & エスケープ。

</details>

---

## Three-pattern values

Every feature variable accepts one of:

| Value | Behavior |
|-------|----------|
| `null` (= omitted) | **Disabled.** No resources / APIs / IAM are created. |
| `true` | Enabled with default settings. |
| `{ ... }` (object) | Enabled with custom values; unspecified fields use defaults. |

Only the `firebase` variable defaults to `true` (always Firebase-enable). Everything else defaults to `null`.

<details><summary>Ja</summary>

すべての機能変数は次の 3 パターンを受け付ける:

- `null` (= 省略) → 無効。関連リソース / API / IAM は一切作成しない
- `true` → デフォルト設定で有効化
- `{ ... }` (object) → 指定した項目をカスタム値で有効化、未指定項目はデフォルト値

`firebase` 変数のみデフォルト値が `true` (= 常に Firebase 化される)。それ以外はすべて `null` がデフォルト。

</details>

---

## Project settings

| Name | Type | Default | Description |
|------|------|---------|-------------|
| `project_id` | `string` | (required) | GCP / Firebase project ID. Validated against `^[a-z][a-z0-9-]{4,28}[a-z0-9]$`. |
| `region` | `string` | `"asia-northeast1"` | Default location for each feature. Validated against `^[a-z]+-[a-z]+[0-9]+$`. |
| `billing_account` | `string` | `""` | Billing account ID (`XXXXXX-XXXXXX-XXXXXX`). Empty string skips billing association. |

<details><summary>Ja</summary>

- `project_id` (string, required): GCP / Firebase project ID。`^[a-z][a-z0-9-]{4,28}[a-z0-9]$` のバリデーションあり
- `region` (string, default `"asia-northeast1"`): 各機能のデフォルト location。`^[a-z]+-[a-z]+[0-9]+$` のバリデーションあり
- `billing_account` (string, default `""`): Billing account ID (`XXXXXX-XXXXXX-XXXXXX`)。空文字なら billing 関連付けを行わない

</details>

---

## Firebase core

### `firebase`

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| (root) | `null / true` | `true` | Firebase-enable the Project. Recommended to leave on. |

<details><summary>Ja</summary>

Firebase Project 化。常に有効推奨。

</details>

### `authentication`

Identity Platform configuration.

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `blocking_functions.before_create` | `string` | `""` | Cloud Function URI for the `beforeCreate` Identity Platform trigger |
| `blocking_functions.before_sign_in` | `string` | `""` | Cloud Function URI for the `beforeSignIn` Identity Platform trigger |
| `blocking_functions.managed_by` | `string` | `"terraform"` | Who owns the triggers. `"terraform"`: set from the URIs above (empty → no triggers; triggers registered by `firebase deploy` are removed). `"deploy"`: keep the triggers registered by `firebase deploy` (`beforeUserCreated` / `beforeUserSignedIn`); URIs cannot be set. Switching an existing config needs `import_existing = true` (see [`modules/auth-deploy-managed`](../../modules/firebase-project-platform/modules/auth-deploy-managed/README.md#switching-the-mode-of-an-existing-config)) |
| `authorized_domains.include_defaults` | `bool` | `true` | OAuth 許可ドメインに `<project>.firebaseapp.com` + `<project>.web.app` を含めるか |
| `authorized_domains.include_localhost` | `bool` | `true` | OAuth 許可ドメインに `localhost` を含めるか。stg/prd では `false` 推奨 |
| `upgrade_to_identity_platform` | `bool` | `true` | Create the Identity Platform config, i.e. upgrade the project to Identity Platform. `false` only enables `identitytoolkit.googleapis.com` and IAM; cannot be combined with `import_existing` / `blocking_functions` / `authorized_domains`. The upgrade cannot be undone on the GCP side |
| `import_existing` | `bool` | `false` | Import a config that already exists (upgraded from the Console) instead of creating it. Handled by the dispatch Action's root template; when calling the module directly, write the `import` block in your root module (see [`modules/auth`](../../modules/firebase-project-platform/modules/auth/README.md#upgrading-to-identity-platform)) |

Providing just `{}` (= equivalent to defaults) is enough to create the Identity Platform config.

**Authorized domains（OAuth リダイレクト許可ドメイン）**: ドメイン名そのものは `authentication` には書かない。`hosting[]` / `app_hosting[]` の `custom_domains` で `authorized_domain: true` にしたものが自動集約される（二重記述の回避）。`authentication.authorized_domains` は default の取り扱い（`include_defaults` / `include_localhost`）だけを制御する。`authorized_domains` ブロックを明示する、または `authorized_domain: true` の custom domain が 1 つでもあると、`authorized_domains` は terraform が **authoritative に全置換**して管理する（どちらも無ければ attribute を触らず Firebase デフォルトを温存）。

<details><summary>Ja</summary>

Identity Platform 設定。

- `blocking_functions.before_create` (string, default `""`): Cloud Function URI (Identity Platform `beforeCreate` トリガー)
- `blocking_functions.before_sign_in` (string, default `""`): Cloud Function URI (Identity Platform `beforeSignIn` トリガー)
- `blocking_functions.managed_by` (string, default `"terraform"`): trigger の管理主体。`"terraform"` は上の URI で設定する (空なら trigger 無し。`firebase deploy` が登録した trigger は消える)。`"deploy"` は `firebase deploy` (`beforeUserCreated` / `beforeUserSignedIn`) が登録した trigger を温存する (URI は指定不可)。既存 config で切り替えるときは `import_existing = true` が要る（[`modules/auth-deploy-managed`](../../modules/firebase-project-platform/modules/auth-deploy-managed/README.md#switching-the-mode-of-an-existing-config) 参照）
- `authorized_domains.include_defaults` (bool, default `true`): `<project>.firebaseapp.com` + `<project>.web.app` を含めるか
- `authorized_domains.include_localhost` (bool, default `true`): `localhost` を含めるか（stg/prd で `false` にして塞ぐ）
- `upgrade_to_identity_platform` (bool, default `true`): Identity Platform config を作成する (= project を Identity Platform にアップグレードする) か。`false` なら `identitytoolkit.googleapis.com` の有効化と IAM のみ行う。`import_existing` / `blocking_functions` / `authorized_domains` とは併用不可。アップグレードは GCP 側で取り消せない
- `import_existing` (bool, default `false`): Console でアップグレード済みの config を作成せず import する。dispatch Action の root テンプレートが処理する。module を直接使う場合は root module に `import` block を書く（[`modules/auth`](../../modules/firebase-project-platform/modules/auth/README.md#upgrading-to-identity-platform) 参照）

`{}` のみ指定 (=デフォルト相当) で Identity Platform config が作成される。

許可ドメインは `hosting[]` / `app_hosting[]` の `custom_domains`（`authorized_domain: true`）から集約される。env で localhost を判定するプロパティはモジュールに無いため、`include_localhost: false` を明示して制御する。

</details>

### `firestore`

List of Firestore databases (1 project に複数 DB)。各 entry が `google_firestore_database` を作る。`"(default)"` を含めるかは利用者判断 (Firebase SDK の default 動作を期待するなら含める)。

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `database_id` | `string` | (required) | Database ID。`"(default)"` か任意の名前 |
| `location` | `string` | `var.region` | DB location (region / multi-region どちらも可) |
| `type` | `string` | `"FIRESTORE_NATIVE"` | `FIRESTORE_NATIVE` / `DATASTORE_MODE` |
| `delete_protection_state` | `string` | `"DELETE_PROTECTION_DISABLED"` | `DELETE_PROTECTION_DISABLED` / `DELETE_PROTECTION_ENABLED` |
| `point_in_time_recovery` | `bool` | `false` | PITR |

`firestore` が 1 件以上ある場合、project-level の **deny-all** initial ruleset が `cloud.firestore` に自動適用される (本番ルールは Firebase CLI で更新する前提)。

<details><summary>Ja</summary>

複数 Firestore database を 1 project に登録できる array。各 entry は対等で、`(default)` も他の DB と同列に扱われる (auto-create はしない、必要なら明示する)。

</details>

### `rtdb`

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `location` | `string` | `var.region` | RTDB instance location |
| `type` | `string` | `"DEFAULT_DATABASE"` | `DEFAULT_DATABASE` / `USER_DATABASE` |

The instance ID is fixed at `{project_id}-default-rtdb`.

<details><summary>Ja</summary>

instance ID は `{project_id}-default-rtdb` 固定。

</details>

### `storage`

The default bucket (`{project_id}.firebasestorage.app`) is **opt-in** (`default_bucket = true`). It must be pre-created via the Firebase Console (Terraform cannot provision it since 2024-09); once linked, a **deny-all** initial ruleset is applied.

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `default_bucket` | `bool` | `false` | Link the pre-created default bucket and apply the deny-all ruleset |
| `buckets` | `list(object)` | `[]` | Additional buckets |
| `buckets[].name` | `string` | (required) | bucket name (verbatim、globally unique なので呼び出し側で衝突回避を保証) |
| `buckets[].auto_prefix` | `bool` | `false` | `true` で `{project_id}-{name}` に組み立てる |
| `buckets[].location` | `string` | `var.region` | bucket location |
| `buckets[].storage_class` | `string` | `"REGIONAL"` | storage class |
| `buckets[].iams` | `list(object)` | `[]` | IAM bindings (`role`, `members`) |
| `buckets[].cors` | `list(object)` | `[]` | CORS rules. Same names/semantics as the `google_storage_bucket` `cors` block. Omit for no CORS |
| `buckets[].cors[].origin` | `list(string)` | `null` | Allowed origins (`${service}` / `${env}` are expanded when passed via the dispatch Action's settings.yml) |
| `buckets[].cors[].method` | `list(string)` | `null` | Allowed HTTP methods (e.g. `["GET", "HEAD"]`) |
| `buckets[].cors[].response_header` | `list(string)` | `null` | Response headers exposed to the browser |
| `buckets[].cors[].max_age_seconds` | `number` | `null` | Preflight response cache seconds |
| `firestore_backup` | `object \| null` | `null` | Firestore backup bucket config |
| `firestore_backup.bucket_name` | `string` | `"firestore-backups"` | bucket 名 (verbatim、`auto_prefix=true` で `{project_id}-` 付与) |
| `firestore_backup.auto_prefix` | `bool` | `false` | `true` で `{project_id}-{bucket_name}` に組み立てる |
| `firestore_backup.export_platform` | `string` | `"cloud_functions"` | `cloud_functions` / `cloud_run`. Selects which SA receives Firestore-export IAM. |
| `firestore_backup.soft_delete_policy.retention_duration_seconds` | `number` | `0` | Soft-delete retention seconds (0 disables) |

<details><summary>Ja</summary>

デフォルト bucket (`{project_id}.firebasestorage.app`) は **opt-in** (`default_bucket = true`)。2024-09 以降 Terraform では作成できないため Firebase Console で事前作成が必要で、link 時に初期 ruleset として **deny-all** が書き込まれる。

`buckets[].cors` は `google_storage_bucket` の `cors` ブロックと同じ名前・同じ意味。省略時は CORS なし (既存バケットに差分は出ない)。別オリジン (例: Firebase Hosting の LP) からブラウザで直接 `fetch` する公開バケットに使う:

```yaml
storage:
  buckets:
    - name: ${service}-${env}-releases
      iams:
        - role: roles/storage.objectViewer
          members: [allUsers]
      cors:
        - origin: ["https://${service}-${env}-lp.web.app"]
          method: ["GET", "HEAD"]
          response_header: ["Content-Type"]
          max_age_seconds: 300
```

</details>

### `apps`

List of Firebase App registrations (Web / iOS / Android を **1 array で discriminated union**)。各 entry は `type` で分岐して対応する Firebase Resource を作る:

| `type` | Firebase Resource | 必須 field | optional field |
|--------|------------------|-----------|---------------|
| `web` | `google_firebase_web_app` | (`name` のみ) | `display_name` |
| `ios` | `google_firebase_apple_app` | `name`, `bundle_id` | `display_name`, `app_store_id`, `team_id` |
| `android` | `google_firebase_android_app` | `name`, `package_name` | `display_name`, `sha1_hashes` (list), `sha256_hashes` (list) |

共通 field:

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `name` | `string` | (required) | Internal reference name (type 跨いで unique)。`hosting[].app` / `app_hosting[].app` で参照される key。Rename = destroy-recreate なので immutable 扱い。 |
| `type` | `string` | (required) | `"web"` / `"ios"` / `"android"` |
| `display_name` | `string` | `name` 流用 | Firebase Console 表示名 |

If `apps` is omitted but `hosting` or `app_hosting` is present, a single `{name: "default", type: "web"}` entry is auto-created. `hosting` / `app_hosting` can only reference `type: "web"` entries (Firebase 仕様)。

<details><summary>Ja</summary>

Web / iOS / Android の Firebase App 登録を 1 array で表現する。`type` で discriminate して対応する Firebase Resource (`google_firebase_web_app` / `_apple_app` / `_android_app`) を作る。発行された `app_id` (`1:XXX:web:abc...` 等) は name 経由で `hosting[]` / `app_hosting[]` から参照される (web type のみ link 可)。

`apps` を完全に省略しても、`hosting` / `app_hosting` があれば `default` 名で type=web を 1 件自動作成 + 自動 link される。

</details>

### `hosting`

List of Firebase Hosting sites.

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `site_id` | `string` | (required) | Globally unique site ID (URL は `<site_id>.web.app`)。verbatim で扱う。`auto_prefix=true` の時のみ `{project_id}-{site_id}` に組み立てる |
| `auto_prefix` | `bool` | `false` | `true` で `{project_id}-{site_id}` を最終的な site ID として使う (短い base name で衝突回避したい場合用) |
| `app` | `string` | (type=web の app が 1 件のみ時に省略可) | 紐付ける `apps[].name`。**type=web のみ参照可**。複数 / 0 件で省略 / 存在しない名前 / 非 web type を指定 = plan-time error |
| `custom_domains` | `list(string \| object)` | `[]` | 独自ドメイン。要素は文字列 `"example.com"` か `{ domain, authorized_domain }`。空なら作らない。DNS 登録は別レイヤ前提（`wait_dns_verification = false`、必要レコードは output 参照） |
| `authorized_domain` | `bool` | `false` | `true` でこの entry の `custom_domains` を**全て** Firebase Auth の `authorized_domains` にも登録。個別に絞るなら `custom_domains` の object 形式で per-domain に指定 |

<details><summary>Ja</summary>

複数 Hosting site を登録できる list。`app` 省略時、type=web の `apps` が 1 件しかなければ自動 link、複数 / 0 件あるなら plan-time error。

`custom_domains` は文字列と `{ domain, authorized_domain }` を混在できる。`authorized_domain: true`（entry 一括 or per-domain）にしたドメインは Firebase Auth の OAuth 許可ドメインにも自動登録される。

</details>

### `app_hosting`

List of Firebase App Hosting backends.

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `backend_id` | `string` | (required) | Backend ID (project-unique, Firebase Console title)。`[a-z][a-z0-9-]{2,30}[a-z0-9]` |
| `location` | `string` | `var.region` | backend location |
| `app` | `string` | (type=web の app が 1 件のみ時に省略可) | 紐付ける `apps[].name`。**type=web のみ参照可**。`app_id` と排他 |
| `app_id` | `string` | (省略可) | 外部 Web App を pin したい場合のみ指定。`app` と排他 (両方書くと plan-time error) |
| `service_account` | `string` | (auto-created) | Compute SA email。Empty なら project 共有の `firebase-app-hosting-compute` SA を 1 つだけ自動作成して全 backend で共有 |
| `serving_locality` | `string` | `"GLOBAL_ACCESS"` | `GLOBAL_ACCESS` / `REGION_LOCKED` |
| `environment` | `string` | (省略可 / null) | 環境名。firebase CLI が rollout 時に `apphosting.<environment>.yaml` を選ぶラベル。Console の backend 設定の "environment" と同じ。省略すると `apphosting.yaml` のみ使用。mutable (変更で backend 再作成なし)。key を書かなければ従来どおり未設定で plan は clean |
| `custom_domains` | `list(string \| object)` | `[]` | 独自ドメイン。hosting と同じく文字列か `{ domain, authorized_domain }`。空なら作らない。DNS 登録は別レイヤ前提 |
| `authorized_domain` | `bool` | `false` | `true` でこの entry の `custom_domains` を全て Firebase Auth の `authorized_domains` にも登録 |

<details><summary>Ja</summary>

複数 App Hosting backend を登録できる list。`backend_id` がそのまま Firebase Console のタイトル + terraform 上の backend ID として使われる。

`service_account` を全 backend で省略すれば、project 単位で 1 個の共有 SA (`firebase-app-hosting-compute`) を作って全 backend で使い回す。個別に分けたい場合は entry ごとに指定。

</details>

### `app_hosting_compute_sa`

App Hosting の共有 compute SA (`firebase-app-hosting-compute@<project>`) への**追加の**付与。`app_hosting` と同階層の top-level key。backend の runtime が他 GCP API を叩く時に必要な権限を書く。既定の `roles/firebaseapphosting.computeRunner` は自動付与されるので**追加分だけ**を書く。全 backend に custom `service_account` を指定して共有 SA を作らない構成では no-op。

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `roles` | `list(string)` | `[]` | project-level の role（`google_project_iam_member`） |
| `self_roles` | `list(string)` | `[]` | **その SA 自身を対象とする** role（`google_service_account_iam_member`。resource も member もこの SA） |
| `bucket_roles` | `list(object({ bucket = string, roles = list(string) }))` | `[]` | バケット単位の role（`google_storage_bucket_iam_member`）。`bucket` は [`storage.buckets[].name`](#storage)（`auto_prefix` 前の入力の名前）。宣言されていないバケットは plan で止まる |

付与はすべて non-authoritative（`iam_member`）で、ほかの付与を壊さない。同じバケット・同じ role を `storage.buckets[].iams`（authoritative な `iam_binding`）にも書くと、互いに上書きし合うので併用しない。

```yaml
firebase_platform:
  app_hosting:
    - backend_id: web-app
      location: asia-northeast1
  app_hosting_compute_sa:
    roles:
      - roles/cloudtasks.enqueuer        # Cloud Tasks に enqueue する
    self_roles:
      - roles/iam.serviceAccountUser     # task の OIDC token に自分自身を使う (actAs)
```

> 注意: 自動付与の `roles/firebaseapphosting.computeRunner` は、project-level で**全バケットのオブジェクトの読み書き・削除**（`storage.objects.*`）を含む。App Hosting が動くのに必要なので外せず、この SA の Storage 権限は `bucket_roles` で絞れない（付与を足すことはできる）。

> 注意: `roles/iam.serviceAccountUser` を `roles`（project-level）に書くと、プロジェクト内の**全 SA**（`roles/editor` を持つ既定 compute SA を含む）として actAs できてしまう。自分自身への actAs だけが要る場合は `self_roles` に書く。

詳細・2 段目（invoke 権限）の注意点は [app-hosting.md の Runtime IAM](./app-hosting.md#runtime-iamcompute-sa-に追加権限を付与) を参照。v1 の `app_hosting_compute_sa_roles` からの移行は [upgrade-guide.md](./upgrade-guide.md#v1x--v20) を参照。

### `data_connect`

List of Data Connect services (1 project に複数 service)。各 service は GraphQL endpoint を持ち、Cloud SQL Instance + Database を backend にする。

#### Service entry

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `service_id` | `string` | (required) | Data Connect service ID (project-unique) |
| `location` | `string` | `var.region` | Service location |
| `cloud_sql` | `object` | (required) | Cloud SQL backend 設定 (Data Connect は backend 必須) |

#### `cloud_sql` sub-object

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `instance_id` | `string` | (required) | Cloud SQL Instance name。**複数 service が同 instance_id を指せば自動 dedup されて 1 instance に集約** (コスト削減) |
| `database` | `string` | (required) | instance 内の logical database 名。同 instance 内で複数 service が別 database を持てる |
| `tier` | `string` | `"db-f1-micro"` | machine tier (同 instance_id を共有する entries 間で一致必須) |
| `database_version` | `string` | `"POSTGRES_15"` | PostgreSQL version (同様に一致必須) |
| `deletion_protection` | `bool` | `false` | Destroy protection (同様に一致必須) |
| `location` | `string` | `service.location` 流用 | Cloud SQL Instance region (同 instance_id 内で一致必須) |
| `maintenance_window` | `object` | `null` | メンテナンスの時間帯 `{ day, hour, update_track }`。**UTC**。`day` は 1 (月) 〜 7 (日)、`hour` は 0〜23、`update_track` は任意で `canary` / `stable` / `week5`。省略時は Google が決めた時刻 (同 instance_id 内で一致必須。省略と指定の混在も不一致) |
| `point_in_time_recovery` | `bool` | `false` | 時点を指定した復元 (PITR)。書き込みのログを残すので、その分のストレージの費用が増える (同様に一致必須)。v2.7.0 以降。dispatch Action は、`true` のとき v2.6.x 以前しか許さない版を止める (古い module は黙って捨てるため) |

#### 共有 instance の挙動

複数 service が同じ `instance_id` を指定すると、module 内部で **deduplicate** されて Cloud SQL Instance が 1 つだけ作成される (コスト最適化、月数千円〜の節約)。

一貫性 validation: 同 `instance_id` を持つ entries 間で `tier` / `database_version` / `deletion_protection` / `location` / `maintenance_window` / `point_in_time_recovery` が全て一致する必要あり (不一致は plan-time precondition error)。

#### メンテナンスの時間帯

Cloud SQL は定期メンテナンスで再起動する (数分の停止)。`maintenance_window` を書くと、その時刻 (UTC) に寄せられる。利用の少ない時間帯を UTC に直して書く:

```yaml
cloud_sql:
  instance_id: shared-fdc
  database: main
  maintenance_window:
    day: 7      # 日曜 (UTC)
    hour: 3     # 03:00 UTC
```

dispatch Action は形と値の範囲を workspace を変える前に確かめる (未知の key・範囲外・小数・`update_track` の打ち間違いで止まる)。v2.3.0 より前の module はこの項目を黙って捨てるので、module の版が v2.2.x 以前しか許さないと明確に分かるときも止まり、`~> 2.0` などの範囲には `>= 2.3.0` を足す。後から消しても instance の時間帯が消えるとは限らないので、変えるときは別の値を書く。

<details><summary>Ja</summary>

複数 Data Connect service を 1 project に登録できる array。各 service は Cloud SQL Instance + Database をセットで持つ。

`cloud_sql.instance_id` が同じ entries は自動で **1 つの Cloud SQL Instance に集約**される (Pattern Y、コスト共有モード)。別 `instance_id` を指定すれば独立 instance (Pattern X、性能/region 分離モード)。

Cloud SQL Instance は 1 つの region / tier / database_version しか持てないため、共有モードで properties が食い違うと precondition で plan-time error になる。

</details>

---

## Firebase extensions

All accept only `null / true` (API-only placeholders).

| Name | API enabled |
|------|-------------|
| `fcm` | `fcm.googleapis.com` |
| `remote_config` | `firebaseremoteconfig.googleapis.com` |
| `app_check` | `firebaseappcheck.googleapis.com` |
| `crashlytics` | `firebasecrashlytics.googleapis.com` |
| `performance` | `firebaseperformance.googleapis.com` |
| `analytics` | `analyticsadmin.googleapis.com`, `firebase.googleapis.com` |
| `extensions` | `firebaseextensions.googleapis.com` |

<details><summary>Ja</summary>

すべて API 有効化のみ (`null / true` のみ受け付ける placeholder)。

</details>

---

## GCP services

### `secret_manager`, `pubsub`, `cloud_run`, `cloud_functions`

Accept `null / true` only — API-enable triggers. Secrets / topics / functions themselves are not created here.

Setting `cloud_run` / `cloud_functions` to `true` also makes them participate in IAM auto-derivation (the CI SA gets `roles/run.admin`, etc.).

<details><summary>Ja</summary>

`null / true` のみ受け付ける API 有効化トリガー。secret / topic / function 自体は本モジュールでは作成せず、別途管理する。

`cloud_run` / `cloud_functions` は `true` にすると IAM auto-determine 対象になる (CI SA に `roles/run.admin` 等が自動付与)。

</details>

### `cloud_tasks`, `cloud_scheduler`, `eventarc`

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `location` | `string` | `var.region` | location |

### `default_compute_sa`

Compute Engine 既定 SA (`<project-number>-compute@developer`) への**追加の**付与。`cloud_functions` / `cloud_run` 系の top-level key と同階層。Gen2 Cloud Functions / 既定 Cloud Run の **runtime SA**（専用 SA 未分離の構成ではこの既定 compute SA）が他 GCP API を叩く時に必要な権限を書く。既定付与の `run.invoker` / `eventarc.eventReceiver` は自動なので**追加分だけ**書く。形は [`app_hosting_compute_sa`](#app_hosting_compute_sa) と同じ。

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `roles` | `list(string)` | `[]` | project-level の role（`google_project_iam_member`） |
| `self_roles` | `list(string)` | `[]` | **その SA 自身を対象とする** role（`google_service_account_iam_member`。resource も member もこの SA） |
| `bucket_roles` | `list(object({ bucket = string, roles = list(string) }))` | `[]` | バケット単位の role（`google_storage_bucket_iam_member`）。`bucket` は [`storage.buckets[].name`](#storage)（`auto_prefix` 前の入力の名前）。宣言されていないバケットは plan で止まる |

付与はすべて non-authoritative（`iam_member`）で、ほかの付与を壊さない。同じバケット・同じ role を `storage.buckets[].iams`（authoritative な `iam_binding`）にも書くと、互いに上書きし合うので併用しない。

SA email の解決に project number が要るため、いずれかが非空なら `cloud_functions` 無効でも `google_project` data を取得する。`self_roles` が非空なら、`signBlob` が通るよう `iamcredentials.googleapis.com` も自動で有効化する。

前提: 既定 compute SA は Compute Engine API の有効化で GCP が作る（本 module は作らない）。`cloud_functions` などでこの SA が使われる構成を前提にしている。SA がまだ無い project で付与すると、apply が失敗する。

```yaml
firebase_platform:
  cloud_functions: true
  secret_manager: true
  default_compute_sa:
    roles:
      - roles/secretmanager.secretAccessor       # editor に secretmanager.versions.access は無い
    self_roles:
      - roles/iam.serviceAccountTokenCreator     # createCustomToken を鍵ファイルなしで使う (signBlob)
```

> 注意: 専用 runtime SA を分離していない構成では、この付与は**全 Gen2 functions / 既定 Cloud Run に影響**する。App Hosting backend の runtime は別 SA（`firebase-app-hosting-compute`）なので [`app_hosting_compute_sa`](#app_hosting_compute_sa) を使う。`roles/iam.serviceAccountTokenCreator` を `roles`（project-level）に書くと、runtime SA がプロジェクト内の**全 SA** に署名・なりすましできてしまう。自分自身への権限だけが要る場合は `self_roles` に書く。

---

## API management

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `additional_apis` | `list(string)` | `[]` | Extra APIs to enable beyond auto-derivation. Each entry must end with `.googleapis.com`. |

---

## IAM

### `users`

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `email` | `string` | (required) | user email |
| `role` | `string` | `"viewer"` | One of `viewer` / `editor` / `owner` |
| `deploy` | `bool` | `false` | `true` additionally grants `roles/cloudfunctions.admin` + `roles/artifactregistry.reader` |

### `ci_service_account`

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `account_id` | `string` | `"ci-deploy"` | SA ID |
| `display_name` | `string` | `"CI/CD Deployment"` | display name |
| `additional_roles` | `list(string)` | `[]` | Roles to grant in addition to the auto-derived set |
| `wif` | `object \| null` | `null` | Optional Workload Identity Federation binding (see below) |

#### `wif` sub-object (optional)

省略すれば WIF binding は作らない (= SA key などで運用)。指定すれば project-bootstrap が用意済みの WIF Pool 上の attribute-based principalSet に対して `roles/iam.workloadIdentityUser` を bind する。

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `pool_resource_name` | `string` | (required) | `projects/{bootstrap_pn}/locations/global/workloadIdentityPools/{pool_id}` 形式 |
| `principals` | `list(object)` | (required) | `{attribute, value}` ペアの list (provider-agnostic) |
| `principals[].attribute` | `string` | (required) | WIF Provider の attribute name (例: `repository` / `terraform_workspace` / `project_path`) |
| `principals[].value` | `string` | (required) | attribute の値 (例: `myorg/myrepo` / `svc-prd-001`) |

詳細は [service-accounts.md#workload-identity-federation-optional](./service-accounts.md#workload-identity-federation-optional) 参照。

The roles set is auto-derived from feature flags. See [service-accounts.md](./service-accounts.md).

<details><summary>Ja</summary>

roles は機能 on/off から自動決定される。詳細は [service-accounts.md](./service-accounts.md)。

</details>

### `service_accounts`

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `account_id` | `string` | (required) | SA ID |
| `display_name` | `string` | Same as `account_id` | display name |
| `type` | `string` | (required) | `"deploy"` で `args` の sugar role を有効化。それ以外 (例 `"reader"`) は `roles` だけを付与 |
| `roles` | `list(string)` | `[]` | Additional explicit roles (project-level) |
| `self_roles` | `list(string)` | `[]` | **この SA 自身を対象とする** role（`google_service_account_iam_member`） |
| `bucket_roles` | `list(object({ bucket, roles }))` | `[]` | バケット単位の role（`google_storage_bucket_iam_member`）。`bucket` は `storage.buckets[].name`。形は [`app_hosting_compute_sa`](#app_hosting_compute_sa) と同じ |
| `args` | `object` | `{}` | Feature flags for `type = "deploy"` (see below) |
| `wif` | `object \| null` | `null` | 外部 CI から keyless impersonate する場合の WIF principalSet binding。`{ pool_resource_name, principals[{ attribute, value }] }`（`ci_service_account.wif` と同形式）。deploy SA に強権限を集約せず read-only SA を切るユースケース向け |

`args` fields for `type = "deploy"`:

| Field | Auto-granted roles |
|-------|-------------------|
| `hosting` | `roles/firebasehosting.admin` |
| `functions` | `roles/cloudfunctions.admin`, `roles/iam.serviceAccountUser`, `roles/artifactregistry.admin` |
| `firestore` | `roles/datastore.indexAdmin`, `roles/firebaserules.admin` |
| `storage` | `roles/firebasestorage.viewer`, `roles/storage.objectAdmin`, `roles/storage.admin` |
| `scheduler` | `roles/cloudscheduler.admin` |
| `tasks` | `roles/cloudtasks.queueAdmin` |
| `blocking` | `roles/firebaseauth.admin` |

`type = "deploy"` の SA には共通で `roles/runtimeconfig.admin` が付与される（非 deploy の SA は `roles` に書いたものだけ）。

**Read-only SA + WIF の例**（deploy SA に強権限を集約せず、project repo の GitHub Actions から Firebase Hosting / App Hosting の custom domain 設定を読んで Cloudflare DNS を同期する用途）:

```yaml
service_accounts:
  - account_id: dns-reader
    type: reader                       # deploy 以外 → args sugar 無し、roles だけ付与
    roles:
      - roles/firebasehosting.viewer      # Hosting site / custom domain (requiredDnsUpdates) 読取
      - roles/firebaseapphosting.viewer   # App Hosting backend / domain 読取
    wif:
      # ⚠ Pool まで。末尾に /providers/... は付けない (provider フルパスは GitHub
      #   Actions 側の workload_identity_provider に使う)。
      pool_resource_name: "projects/${BOOTSTRAP_PROJECT_NUMBER}/locations/global/workloadIdentityPools/terraform-cloud"
      principals:
        - { attribute: repository, value: my-org/my-service }
```

作成された SA email は output `service_account_emails["dns-reader"]`、WIF binding は `service_account_wif_members` で確認できる。

GitHub Actions 側ではこの SA を **provider フルパス**で impersonate する（pool パスとは別物）:

```yaml
# project repo の .github/workflows/*.yml
- uses: google-github-actions/auth@v2
  with:
    workload_identity_provider: projects/${{ vars.BOOTSTRAP_PROJECT_NUMBER }}/locations/global/workloadIdentityPools/terraform-cloud/providers/github-actions
    service_account: dns-reader@<project-id>.iam.gserviceaccount.com
```

<details><summary>Ja</summary>

`type = "deploy"` の SA にのみ共通で `roles/runtimeconfig.admin` が付与される。read-only SA を切って WIF で project repo から impersonate させ、custom domain の DNS 要件を読み取って Cloudflare 等に同期する構成が可能（上記 example 参照）。

</details>

### `iam_bindings`

Grants project-level roles to **any member**: SAs in other projects, groups, and Workload Identity principals (`principal://` / `principalSet://`). Use it for members that `users` / `ci_service_account` / `service_accounts` / the runtime-SA grants cannot express. The grants are non-authoritative (`google_project_iam_member`) and do not touch other bindings. (v2.1.0+)

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `name` | `string` | (required) | Unique name of the grant (1–63 characters of letters, digits, `_`, `.`, `-`). Part of the resource key |
| `role` | `string` | (required) | `roles/...`, or a custom role `projects/<id>/roles/...` / `organizations/<id>/roles/...` |
| `members` | `map(string)` | (required) | `{ <label>: <member> }`. The label (same charset as `name`) is part of the resource key. The member starts with `user:`, `serviceAccount:`, `group:`, `principal://iam.googleapis.com/` or `principalSet://iam.googleapis.com/`. `domain:` is not supported; `allUsers` / `allAuthenticatedUsers` (public access) are out of scope |
| `condition` | `object \| null` | `null` | IAM condition `{ title, expression, description? }`. `null` (an empty `condition:` in YAML) is the same as omitting it. Not allowed on the basic roles `roles/viewer` / `roles/editor` / `roles/owner` (GCP rejects conditional basic-role bindings) |

- Resource address: `google_project_iam_member.binding["<name>|<label>"]`. Reordering or adding entries, or changing one member's value, does not recreate the other grants.
- Overlaps are rejected. Emails in `user:` / `serviceAccount:` / `group:` are compared case-insensitively (the provider normalizes them); `principal://` / `principalSet://` are compared as written.
  - Within `iam_bindings`: the same role, member and condition (including no condition) twice. A different condition is a different grant (the provider identifies a grant by its condition too), so it is allowed.
  - An **unconditional** entry with the same role and member as another project-level grant of this module (`users`, the CI SA, `service_accounts`, the runtime SAs, ...) is rejected. Non-authoritative grants of the same pair share one binding, so removing one would remove the other. Overlaps with grants decided by the inputs alone fail at plan. Overlaps with grants that need the project number (the default compute SA, the Pub/Sub service agent) **cannot always be stopped at plan**: when the number is not known at plan time (first creation, or a plan that changes the API set), they fail at apply instead. The dispatch Action rejects the overlaps it can see in `settings.yml` (explicit roles) before creating a run.
- A condition does not narrow an unconditional grant of the same role to the same member made outside this module.
- Placeholders such as `${BOOTSTRAP_PROJECT_NUMBER}` are expanded in member values (like `wif.pool_resource_name`). An unresolved `${...}` in a member, role or condition stops the dispatch Action before it creates a run.

Example: let a CI workflow (GitHub Actions through Workload Identity) read the project's state, e.g. whether the project is scheduled for deletion:

```yaml
iam_bindings:
  - name: ci-project-viewer
    role: roles/browser
    members:
      github: "principalSet://iam.googleapis.com/projects/${BOOTSTRAP_PROJECT_NUMBER}/locations/global/workloadIdentityPools/terraform-cloud/attribute.repository/my-org/my-service"
  - name: external-reader
    role: roles/storage.objectViewer   # conditions are not allowed on roles/viewer / editor / owner
    members:
      reporting: "serviceAccount:reporting@example-other-project.iam.gserviceaccount.com"
    condition:
      title: until-2030
      expression: 'request.time < timestamp("2030-01-01T00:00:00Z")'
```

The granted members are in the output `iam_binding_members` (keyed by `"<name>|<label>"`).

<details><summary>Ja</summary>

**任意の member**（別の project の SA、group、Workload Identity の `principal://` / `principalSet://`）に project-level の role を付ける。`users` / `ci_service_account` / `service_accounts` / 実行 SA の付与で表せない member に使う。付与は non-authoritative（`google_project_iam_member`）で、ほかの付与を壊さない。（v2.1.0 以降）

- `name`: 付与の一意な名前（英数字・`_`・`.`・`-` の 1〜63 文字）。resource のキーの一部
- `role`: `roles/...`、または custom role（`projects/<id>/roles/...` / `organizations/<id>/roles/...`）
- `members`: `{ <label>: <member> }`。label（`name` と同じ文字）は resource のキーの一部。member は `user:` / `serviceAccount:` / `group:` / `principal://iam.googleapis.com/` / `principalSet://iam.googleapis.com/` のいずれかで始まる。`domain:` は非対応、`allUsers` / `allAuthenticatedUsers`（公開）は対象外
- `condition`: IAM の条件 `{ title, expression, description? }`（任意）。`null`（YAML の空の `condition:`）は省略と同じ。基本ロール（`roles/viewer` / `roles/editor` / `roles/owner`）には付けられない（GCP が条件付きの基本ロールを拒否する）
- resource のアドレスは `google_project_iam_member.binding["<name>|<label>"]`。並べ替え・追加や、1 件の member の値の変更で、ほかの付与は作り直されない
- 重なりは断る。`user:` / `serviceAccount:` / `group:` のメールは大文字・小文字を区別せずに比べる（provider が正規化する）。`principal://` / `principalSet://` は書いたまま比べる
  - `iam_bindings` の中で、同じ role・member・condition（なしを含む）を二重に持てない。condition が違えば別の付与（provider も condition を含めて識別する）なので通す
  - **条件なし**の entry が、このモジュールのほかの project 単位の付与（`users`、CI SA、`service_accounts`、実行 SA など）と同じ role・member だと断る。non-authoritative な付与は同じ組を 1 つの binding として共有し、片方を外すともう片方も外れるため。入力だけで決まる付与との重なりは plan で止まる。project number が要る付与（既定 compute SA・Pub/Sub の service agent）との重なりは、**plan で止められないことがある**（初回作成や API の構成が変わる plan で project number が plan 時に決まらないときは apply で止まる）。dispatch Action も `settings.yml` から分かる重なり（明示した role）を run の前に断る
- 条件は、モジュールの外にある同じ role・同じ member の条件なしの付与を狭めない
- member の値でも `${BOOTSTRAP_PROJECT_NUMBER}` などの placeholder が展開される（`wif.pool_resource_name` と同じ）。member・role・condition に未解決の `${...}` が残っていれば、dispatch Action が run を作る前に止める

例: CI のワークフロー（Workload Identity 経由の GitHub Actions）に、project の状態（削除の予約中かどうかなど）を読ませる（上の YAML）。付けた member は output `iam_binding_members`（キーは `"<name>|<label>"`）で確かめられる。

</details>

---

## Monitoring

### `monitoring`

Cloud Monitoring **notification channels**, **log-based metrics** and **alert policies**. Omitted (the default `{}`) creates nothing and enables no API. (v2.2.0+)

```hcl
monitoring = {
  notification_channels = { <name> = { type, display_name?, labels } }
  log_metrics           = { <metric name> = { filter, description?, label_extractors?, labels? } }
  alert_policies        = { <name> = { display_name, channels, conditions, documentation?, severity?, combiner?, notification_rate_limit?, auto_close? } }
}
```

Each map key is part of the resource address, so reordering or adding entries does not recreate the others. Keys of `notification_channels` / `alert_policies` are 1–63 characters of letters, digits, `_`, `.`, `-`. Log metric names follow the Logging rule: up to 100 characters of letters, digits and `_-.,+!*'()%/` (`/` separates a hierarchy and cannot come first).

**`notification_channels.<name>`**

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `type` | `string` | (required) | `"email"` or `"pubsub"` |
| `display_name` | `string` | the key | Name shown in the console |
| `labels` | `map(string)` | (required) | `email`: `{ email_address = "..." }`. `pubsub`: `{ topic = "<name>" }` (a topic in the same project) or `{ topic = "projects/<id>/topics/<name>" }` |

For pubsub channels the module grants the Monitoring notification service agent (`service-<project number>@gcp-sa-monitoring-notification.iam.gserviceaccount.com`) `roles/pubsub.publisher` **on the topic** (one grant per distinct topic) and makes sure the agent exists. The topic itself is not created; create it elsewhere (a topic in another project needs permission to set its IAM policy).

**`log_metrics.<metric name>`** — a log-based counter (`DELTA` / `INT64`). Its metric type is `logging.googleapis.com/user/<metric name>`.

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `filter` | `string` | (required) | Logging query |
| `description` | `string` | `null` | |
| `label_extractors` | `map(string)` | `{}` | `{ <label> = "EXTRACT(jsonPayload.code)" }`. Each key is declared as a `STRING` label |
| `labels` | `map(string)` | `{}` | `{ <label> = <description> }` for labels in `label_extractors` |

**`alert_policies.<name>`**

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `display_name` | `string` | (required) | |
| `channels` | `list(string)` | (required) | Keys of `notification_channels` (may be `[]`) |
| `conditions` | `list(object)` | (required) | Non-empty. Each condition is `{ display_name, <one of log_match / threshold / absent> }` |
| `documentation` | `string` | `null` | Markdown shown in the notification |
| `severity` | `string` | `null` | `CRITICAL` / `ERROR` / `WARNING` |
| `combiner` | `string` | `"OR"` | `OR` / `AND` / `AND_WITH_MATCHING_RESOURCE` |
| `notification_rate_limit` | `string` | `"300s"` for `log_match` policies | Minimum interval between notifications. Only for policies with a `log_match` condition (GCP requires it there) |
| `auto_close` | `string` | `null` | e.g. `"1800s"` |

Condition kinds (durations are seconds such as `"300s"`):

| Kind | Fields | Notes |
|------|--------|-------|
| `log_match` | `filter`, `label_extractors?` | Notifies when a log entry matches. Must be the **only** condition of its policy |
| `threshold` | `filter`, `comparison` (`COMPARISON_GT` / `COMPARISON_LT`, the only ones Cloud Monitoring supports for metric thresholds), `threshold_value`, `duration` (a multiple of 60s, `0s` allowed), `alignment_period?`, `per_series_aligner?`, `cross_series_reducer?`, `group_by_fields?` | |
| `absent` | `filter`, `duration` (at least 120s, a multiple of 60s), `alignment_period?`, `per_series_aligner?`, `cross_series_reducer?`, `group_by_fields?` | Notifies when the time series stops |

Aggregation (`threshold` / `absent`): the block is set when any of `alignment_period` / `per_series_aligner` / `cross_series_reducer` / `group_by_fields` is given. Only combinations the API accepts pass validation: `alignment_period` is between 60s and 90000s (25h); a `per_series_aligner` other than `ALIGN_NONE` needs `alignment_period`; a `cross_series_reducer` other than `REDUCE_NONE` needs a `per_series_aligner` other than `ALIGN_NONE` and `alignment_period`; `group_by_fields` needs a `cross_series_reducer` other than `REDUCE_NONE`. For a log-based counter (`DELTA`), use `ALIGN_SUM` to count matching entries per period (`ALIGN_COUNT` counts data points, including zero-valued ones).

Policies are created after the log-based metrics, so a filter can reference a metric declared in the same `monitoring`.

APIs: `monitoring.googleapis.com` and `logging.googleapis.com` are enabled when anything is declared, plus `pubsub.googleapis.com` when a pubsub channel is declared.

Outputs: `monitoring_notification_channel_ids`, `monitoring_alert_policy_names`, `monitoring_log_metric_types` (keyed by the map keys).

Example (`settings.yml`):

```yaml
monitoring:
  notification_channels:
    ops:
      type: email
      labels: { email_address: ops@example.com }
    alerts:
      type: pubsub
      labels: { topic: alerts }          # or projects/example-dev/topics/alerts
  log_metrics:
    app-error-events:
      filter: 'severity>=ERROR AND resource.type="cloud_run_revision"'
      label_extractors: { service: EXTRACT(resource.labels.service_name) }
  alert_policies:
    app-errors:
      display_name: App errors
      channels: [ops, alerts]
      severity: ERROR
      conditions:
        - display_name: error events > 0
          threshold:
            filter: 'metric.type="logging.googleapis.com/user/app-error-events" AND resource.type="cloud_run_revision"'
            comparison: COMPARISON_GT
            threshold_value: 0
            duration: 0s
            alignment_period: 300s
            per_series_aligner: ALIGN_SUM
    fatal-log:
      display_name: Fatal log entry
      channels: [ops]
      conditions:
        - display_name: severity=CRITICAL
          log_match: { filter: severity=CRITICAL }
      # notification_rate_limit: 300s (default for log_match policies)
```

<details><summary>Ja</summary>

Cloud Monitoring の**通知先**・**log-based metric**・**alert policy**。省略（既定の `{}`）なら何も作らず、API も有効化しない。（v2.2.0 以降）

- 各 map の key は resource のアドレスの一部。並べ替え・追加でほかは作り直されない。`notification_channels` / `alert_policies` の key は英数字・`_`・`.`・`-` の 1〜63 文字。log metric の名前は Logging の規則に従い、英数字と `_-.,+!*'()%/` の 100 文字まで（`/` は階層の区切りで、先頭には置けない）
- `notification_channels.<name>`: `type` は `"email"`（`labels = { email_address }`）か `"pubsub"`（`labels = { topic }`）。topic は名前なら同じ project、`projects/<id>/topics/<name>` なら別の project の topic も指せる。`display_name` の既定は key
- pubsub の通知先では、Monitoring の通知用 service agent（`service-<project number>@gcp-sa-monitoring-notification.iam.gserviceaccount.com`）に **topic 単位で** `roles/pubsub.publisher` を付け（topic ごとに 1 つ）、agent が存在するようにする。topic 自体は作らない（別の場所で作る。別の project の topic は IAM を変える権限が要る）
- `log_metrics.<metric name>`: log-based の counter（`DELTA` / `INT64`）。metric type は `logging.googleapis.com/user/<metric name>`。`label_extractors` の key ごとに `STRING` の label を宣言し、`labels` で説明を付ける（`label_extractors` にない label は書けない）
- `alert_policies.<name>`: `channels` は `notification_channels` の key。`conditions` は空にできず、各 condition は `log_match` / `threshold` / `absent` のどれか 1 つ。`severity` は `CRITICAL` / `ERROR` / `WARNING`、`combiner` の既定は `OR`
- `log_match` の condition は policy の唯一の condition にする。`notification_rate_limit` は `log_match` の policy にだけ書け、既定は `300s`（GCP がそこで必須にする）
- `threshold` の `comparison` は `COMPARISON_GT` / `COMPARISON_LT` だけ（metric の threshold で Cloud Monitoring が受け付けるもの）。`threshold.duration` は 60 秒の倍数（`0s` 可）、`absent.duration` は 120 秒以上かつ 60 秒の倍数。duration は `"300s"` のような秒
- `threshold` / `absent` の集計（aggregations）は、`alignment_period` / `per_series_aligner` / `cross_series_reducer` / `group_by_fields` のどれかを書けば付ける。API が受け付ける組み合わせだけ通す: `alignment_period` は 60 秒以上 90000 秒（25 時間）以下、`ALIGN_NONE` 以外の aligner には `alignment_period`、`REDUCE_NONE` 以外の reducer には `ALIGN_NONE` 以外の aligner と `alignment_period`、`group_by_fields` には `REDUCE_NONE` 以外の reducer が要る
- log-based の counter（`DELTA`）で期間あたりの件数を数えるには `ALIGN_SUM` を使う（`ALIGN_COUNT` は値が 0 の点も含めた点の数を数える）
- log-based metric の後に alert policy を作るので、同じ `monitoring` の metric を filter で参照できる
- API: 何か宣言すれば `monitoring.googleapis.com` と `logging.googleapis.com`、pubsub の通知先があれば `pubsub.googleapis.com` も有効化する
- output: `monitoring_notification_channel_ids`・`monitoring_alert_policy_names`・`monitoring_log_metric_types`（キーは map の key）

例は上の YAML。

</details>
