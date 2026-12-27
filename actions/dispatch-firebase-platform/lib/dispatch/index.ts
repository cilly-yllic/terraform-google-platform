import type { VariableSpec } from "../tfc/index.js";
import type { FirebasePlatformConfig, Settings } from "../settings/index.js";

// ---------------------------------------------------------------------------
// settings.yml placeholder 展開 (`${service}` / `${env}` + 外部注入系)
//
// 用途: 同 service 配下で env を跨いで anchor を共有しつつ、env 固有の値
// (例: Cloud SQL instance_id) だけ env-prefix で分離したい時に使う。
// + ci_service_account.wif.pool_resource_name のように bootstrap project 由来の
// インフラ識別子も placeholder 化したいケースに対応 (`${BOOTSTRAP_PROJECT_NUMBER}`)。
//
// 展開対象:
//   - `${service}` → settings.service の値 (例: "graphql-svc") — yml-internal
//   - `${env}`     → 現在の env key (例: "dev-001")              — yml-internal
//   - `${BOOTSTRAP_PROJECT_NUMBER}` → Action input
//                                    bootstrap_project_number     — external 注入
//
// 命名規約:
//   - lowercase (`${service}` / `${env}`) … yml 内由来 (= service repo の SoT)
//   - UPPERCASE prefix (`${BOOTSTRAP_*}`) … 外部 (orchestrator / secret) から
//     Action input 経由で注入されるインフラ識別子
//   利用者が yml を読んだ瞬間に「これは yml-internal か / 外部注入か」を区別できる。
//
// 適用範囲: firebase_platform 配下の **string 値のみ** を再帰的に走査して
// 置換する (object のキーは対象外、number/bool/null はそのまま)。
//
// 未知の placeholder (例: `${foo}`) はそのまま残るので、後段の HCL render で
// terraform 用に `$${...}` にエスケープされる。
//
// fail-fast: yml が `${BOOTSTRAP_PROJECT_NUMBER}` を参照しているのに ctx で
// 値が空 (= Action input 未指定 or 空文字) の場合は展開時点で throw する。
// 展開後の `projects//locations/...` のような壊れた literal を Action 後続
// (TFC variable sync など) に流さない。
//
// 設計選択 (個別 input vs 汎用 map): 現状外部注入の placeholder は
// `BOOTSTRAP_PROJECT_NUMBER` の 1 件のみ。`BOOTSTRAP_POOL_ID` /
// `BOOTSTRAP_PROVIDER_ID` は project-bootstrap 規約で固定値想定なので
// 可変化の現実的な理由が薄い。3 件超に増えたら `external_placeholders:
// Record<string,string>` に refactor する (YAGNI)。
// ---------------------------------------------------------------------------

export interface PlaceholderContext {
  service: string;
  env: string;
  // 外部注入系 (UPPERCASE prefix の `${BOOTSTRAP_*}`)。
  // 未指定 (undefined / "") かつ yml が参照していれば expand 時に throw する。
  bootstrapProjectNumber?: string;
  // 汎用 secret 注入 (UPPERCASE placeholder → 実値)。Action の cloud_sql_secrets
  // input 由来。主用途は Cloud SQL の BUILT_IN password
  // (`${CLOUD_SQL_PW_ADMIN}` 等) を settings.yml に平文で書かず注入すること。
  // map に無い placeholder はそのまま残す (未解決 password は後段 validation で
  // fail-fast する)。
  externalSecrets?: Record<string, string>;
}

const BOOTSTRAP_PROJECT_NUMBER_TOKEN = "${BOOTSTRAP_PROJECT_NUMBER}";

// UPPERCASE placeholder token (`${SOME_SECRET}`)。lowercase の yml-internal
// (`${service}` / `${env}`) とは区別する命名規約に沿う。
const EXTERNAL_SECRET_TOKEN_RE = /\$\{([A-Z][A-Z0-9_]*)\}/g;

const expandStringPlaceholders = (
  val: string,
  ctx: PlaceholderContext,
): string => {
  // fail-fast: 参照あり & 未注入 → 後段に壊れた literal を流さない。
  if (val.includes(BOOTSTRAP_PROJECT_NUMBER_TOKEN) && !ctx.bootstrapProjectNumber) {
    throw new Error(
      `settings.yml references \${BOOTSTRAP_PROJECT_NUMBER} but the dispatch-firebase-platform Action did not receive a non-empty 'bootstrap_project_number' input. Pass it via 'with.bootstrap_project_number' (typically from the repo Variable BOOTSTRAP_PROJECT_NUMBER).`,
    );
  }
  let out = val
    .replace(/\$\{service\}/g, ctx.service)
    .replace(/\$\{env\}/g, ctx.env)
    .replace(
      /\$\{BOOTSTRAP_PROJECT_NUMBER\}/g,
      ctx.bootstrapProjectNumber ?? "",
    );
  // 汎用外部 secret 注入。map に登録された UPPERCASE placeholder のみ置換し、
  // 未登録の token はそのまま残す (BOOTSTRAP_PROJECT_NUMBER は上で処理済み)。
  const secrets = ctx.externalSecrets;
  if (secrets) {
    out = out.replace(EXTERNAL_SECRET_TOKEN_RE, (match, name: string) =>
      Object.prototype.hasOwnProperty.call(secrets, name) ? secrets[name] : match,
    );
  }
  return out;
};

const deepExpandPlaceholders = (
  val: unknown,
  ctx: PlaceholderContext,
): unknown => {
  if (typeof val === "string") return expandStringPlaceholders(val, ctx);
  if (Array.isArray(val)) return val.map((v) => deepExpandPlaceholders(v, ctx));
  if (val !== null && typeof val === "object") {
    return Object.fromEntries(
      Object.entries(val as Record<string, unknown>).map(([k, v]) => [
        k,
        deepExpandPlaceholders(v, ctx),
      ]),
    );
  }
  return val;
};

/**
 * firebase_platform 全体の string 値を再帰走査して `${service}` / `${env}` を
 * ctx の値で置換する。返り値は新オブジェクト (input は不変)。
 *
 * 例:
 *   expandFirebasePlatformPlaceholders(
 *     { data_connect: [{ cloud_sql: { instance_id: "${service}-${env}-fdc" } }] },
 *     { service: "graphql-svc", env: "dev-001" }
 *   )
 *   →
 *   { data_connect: [{ cloud_sql: { instance_id: "graphql-svc-dev-001-fdc" } }] }
 */
export const expandFirebasePlatformPlaceholders = (
  firebasePlatform: FirebasePlatformConfig,
  ctx: PlaceholderContext,
): FirebasePlatformConfig =>
  deepExpandPlaceholders(firebasePlatform, ctx) as FirebasePlatformConfig;

// ---------------------------------------------------------------------------
// Workspace name expansion
// ---------------------------------------------------------------------------

/**
 * Action の `cloud_sql_secrets` input (JSON object の文字列) を
 * Record<string,string> にパースする。空 ("") は {}。
 * key は settings.yml の UPPERCASE placeholder 名 (例 "CLOUD_SQL_PW_ADMIN")、
 * value は注入する実 secret。
 */
export function parseCloudSqlSecrets(raw: string): Record<string, string> {
  const trimmed = raw.trim();
  if (trimmed === "") return {};
  let parsed: unknown;
  try {
    parsed = JSON.parse(trimmed);
  } catch (e) {
    throw new Error(
      `Invalid cloud_sql_secrets input: expected a JSON object of {PLACEHOLDER: value} (e.g. '{"CLOUD_SQL_PW_ADMIN":"..."}'), got ${JSON.stringify(raw)} — ${
        e instanceof Error ? e.message : String(e)
      }`,
    );
  }
  if (parsed === null || typeof parsed !== "object" || Array.isArray(parsed)) {
    throw new Error(
      `Invalid cloud_sql_secrets input: expected a JSON object, got ${
        Array.isArray(parsed) ? "array" : typeof parsed
      }`,
    );
  }
  const out: Record<string, string> = {};
  for (const [k, v] of Object.entries(parsed as Record<string, unknown>)) {
    if (typeof v !== "string") {
      throw new Error(
        `Invalid cloud_sql_secrets input: value for "${k}" must be a string, got ${typeof v}`,
      );
    }
    out[k] = v;
  }
  return out;
}

export function expandWorkspaceName(
  pattern: string,
  vars: Record<string, string>,
): string {
  let result = pattern;
  for (const [key, value] of Object.entries(vars)) {
    result = result.replaceAll(`{${key}}`, value);
  }
  return result;
}

// ---------------------------------------------------------------------------
// Apply policy resolution
// ---------------------------------------------------------------------------

export function resolveAutoApply(
  policy: string,
  env: string,
): boolean {
  switch (policy) {
    case "auto":
      return true;
    case "manual":
      return false;
    case "env-based":
      // env key is the project_id suffix (e.g. "dev-001", "prd-001").
      // Anything that starts with "dev" auto-applies.
      return env.startsWith("dev");
    default:
      throw new Error(
        `Unknown apply_policy "${policy}". Must be "auto", "manual", or "env-based".`,
      );
  }
}

// ---------------------------------------------------------------------------
// Feature flag conversion: null | true | object → HCL literal
// ---------------------------------------------------------------------------

// 単数 feature (null | true | false | object) を取る key 群。
const FEATURE_KEYS = [
  "firebase",
  "authentication",
  "rtdb",
  "storage",
  "fcm",
  "remote_config",
  "app_check",
  "crashlytics",
  "performance",
  "analytics",
  "extensions",
  "secret_manager",
  "cloud_tasks",
  "cloud_scheduler",
  "pubsub",
  "eventarc",
  "cloud_run",
  "cloud_functions",
] as const;

// 複数 instance 持てる feature (null | array of objects) を取る key 群。
// apps / hosting / app_hosting は同 project 内で複数登録できるため、
// settings.yml で配列を書いてもらい、Terraform 側で for_each で展開する。
// apps は type=web/ios/android で discriminate する union 形式。
const LIST_FEATURE_KEYS = [
  "apps",
  "hosting",
  "app_hosting",
  "firestore",
  "data_connect",
] as const;

const PASSTHROUGH_KEYS = [
  "region",
  "additional_apis",
  "users",
  "ci_service_account",
  "service_accounts",
  // 実行 SA への付与 ({ roles, self_roles, bucket_roles })。
  // App Hosting の共有 compute SA と、Gen2 functions / 既定 Cloud Run の既定 compute SA。
  "app_hosting_compute_sa",
  "default_compute_sa",
  // 任意の member への project-level の付与 ([{ name, role, members, condition? }])。
  "iam_bindings",
  // Cloud Monitoring の通知先・log-based metric・alert policy
  // ({ notification_channels, log_metrics, alert_policies })。
  "monitoring",
] as const;

// v1 で実行 SA の付与に使っていた key。v2.0.0 で app_hosting_compute_sa / default_compute_sa に
// まとめた。黙って捨てると付与が消える plan になるので、読まずに止める
// (docs/firebase-project-platform/upgrade-guide.md の v1 → v2)。
const V1_REMOVED_KEYS: Record<string, string> = {
  app_hosting_compute_sa_roles: "app_hosting_compute_sa.roles",
  default_compute_sa_roles: "default_compute_sa.roles",
  default_compute_sa_self_roles: "default_compute_sa.self_roles",
};

function rejectV1RemovedKeys(firebasePlatform: FirebasePlatformConfig): void {
  const found = Object.keys(V1_REMOVED_KEYS).filter(
    (key) => firebasePlatform[key] !== undefined,
  );
  if (found.length > 0) {
    throw new Error(
      `settings uses v1 key(s) removed in v2: ${found.map((k) => `"${k}" → "${V1_REMOVED_KEYS[k]}"`).join(", ")}. ` +
        "Rewrite them before running this v2 Action, otherwise the grants would be dropped. " +
        "See docs/firebase-project-platform/upgrade-guide.md (v1 → v2).",
    );
  }
}

// SA への付与 ({ roles, self_roles, bucket_roles })。terraform の object 変換は未知の属性を
// 黙って捨て、全属性が optional なので、打ち間違い (例 role) や null は「付与なし」として通り、
// 既存の付与が消える plan になる。Action で形を確かめて止める。
const GRANT_KEYS = ["roles", "self_roles", "bucket_roles"] as const;
// service_accounts[] の entry の key (module の variables.tf と同じ)。
const SERVICE_ACCOUNT_KEYS = [
  "account_id",
  "display_name",
  "type",
  "args",
  "wif",
  ...GRANT_KEYS,
] as const;

function isStringArray(val: unknown): val is string[] {
  return Array.isArray(val) && val.every((v) => typeof v === "string");
}

function validateBucketRoles(where: string, val: unknown): void {
  if (!Array.isArray(val)) {
    throw new Error(`${where}.bucket_roles must be a list of { bucket, roles }`);
  }
  val.forEach((entry, i) => {
    const e = entry as Record<string, unknown> | null;
    if (
      e === null ||
      typeof e !== "object" ||
      Array.isArray(e) ||
      typeof e.bucket !== "string" ||
      !isStringArray(e.roles) ||
      Object.keys(e).some((k) => k !== "bucket" && k !== "roles")
    ) {
      throw new Error(
        `${where}.bucket_roles[${i}] must be { bucket: string, roles: string[] } (got ${JSON.stringify(entry)})`,
      );
    }
  });
}

function validateGrantFields(
  where: string,
  obj: Record<string, unknown>,
): void {
  for (const key of ["roles", "self_roles"] as const) {
    if (obj[key] !== undefined && !isStringArray(obj[key])) {
      throw new Error(`${where}.${key} must be a list of role strings`);
    }
  }
  if (obj.bucket_roles !== undefined) {
    validateBucketRoles(where, obj.bucket_roles);
  }
}

function validateSaGrants(firebasePlatform: FirebasePlatformConfig): void {
  for (const key of ["app_hosting_compute_sa", "default_compute_sa"] as const) {
    if (!(key in firebasePlatform)) continue;
    const val = firebasePlatform[key];
    if (val === null || typeof val !== "object" || Array.isArray(val)) {
      throw new Error(
        `${key} must be an object { roles, self_roles, bucket_roles } (got ${JSON.stringify(val)}). Omit the key to grant nothing.`,
      );
    }
    const obj = val as Record<string, unknown>;
    const unknown = Object.keys(obj).filter(
      (k) => !(GRANT_KEYS as readonly string[]).includes(k),
    );
    if (unknown.length > 0) {
      throw new Error(
        `${key} has unknown key(s) ${unknown.map((k) => `"${k}"`).join(", ")} (allowed: ${GRANT_KEYS.join(", ")})`,
      );
    }
    validateGrantFields(key, obj);
  }
  const sas = firebasePlatform.service_accounts;
  if (Array.isArray(sas)) {
    sas.forEach((sa, i) => {
      if (sa !== null && typeof sa === "object" && !Array.isArray(sa)) {
        const obj = sa as Record<string, unknown>;
        const unknown = Object.keys(obj).filter(
          (k) => !(SERVICE_ACCOUNT_KEYS as readonly string[]).includes(k),
        );
        if (unknown.length > 0) {
          throw new Error(
            `service_accounts[${i}] has unknown key(s) ${unknown.map((k) => `"${k}"`).join(", ")} (allowed: ${SERVICE_ACCOUNT_KEYS.join(", ")})`,
          );
        }
        validateGrantFields(`service_accounts[${i}]`, obj);
      }
    });
  }
}

// iam_bindings ([{ name, role, members, condition? }])。terraform の object 変換は未知の属性を
// 黙って捨てるので、打ち間違い (例 member) や condition の誤りは付与が意図と違う形で通る。
// module の validation (variables.tf) と同じ形を Action でも確かめ、run を作る前に止める。
// placeholder (`${BOOTSTRAP_PROJECT_NUMBER}` など) は呼び出し前に展開済みの前提で、残っていれば
// 未解決として止める (壊れた principalSet を付与しない)。
const IAM_BINDING_KEYS = ["name", "role", "members", "condition"] as const;
const IAM_BINDING_CONDITION_KEYS = ["title", "expression", "description"] as const;
// name と members の label は resource のキー ("<name>|<label>") になる。
const IAM_BINDING_ID_RE = /^[A-Za-z0-9_.-]{1,63}$/;
const IAM_BINDING_ROLE_RE =
  /^(roles\/[A-Za-z0-9_.]+|(projects|organizations)\/[^/]+\/roles\/[A-Za-z0-9_.]+)$/;
const IAM_BINDING_MEMBER_RE =
  /^((user|serviceAccount|group):|(principal|principalSet):\/\/iam\.googleapis\.com\/)\S+$/;

function isPlainObject(val: unknown): val is Record<string, unknown> {
  return val !== null && typeof val === "object" && !Array.isArray(val);
}

function rejectUnknownKeys(
  where: string,
  obj: Record<string, unknown>,
  allowed: readonly string[],
): void {
  const unknown = Object.keys(obj).filter((k) => !allowed.includes(k));
  if (unknown.length > 0) {
    throw new Error(
      `${where} has unknown key(s) ${unknown.map((k) => `"${k}"`).join(", ")} (allowed: ${allowed.join(", ")})`,
    );
  }
}

// 条件を付けられない基本ロール (GCP が条件付きの binding を拒否する)。
const BASIC_ROLES = new Set(["roles/viewer", "roles/editor", "roles/owner"]);

// 重なりを比べるための member の正規化。user: / serviceAccount: / group: のメールは provider が
// 小文字に正規化するので小文字で比べる。principal:// / principalSet:// は大文字・小文字を区別する。
export function normalizeIamMember(member: string): string {
  return member.startsWith("principal") ? member : member.toLowerCase();
}

function rejectUnresolvedPlaceholder(at: string, val: string): void {
  if (val.includes("${")) {
    throw new Error(
      `${at} still contains an unresolved placeholder (${JSON.stringify(val)}). Supported placeholders: \${service}, \${env}, \${BOOTSTRAP_PROJECT_NUMBER}.`,
    );
  }
}

// 同じ settings の中で分かる、module のほかの project 単位の付与 (すべて条件なし) の
// "<role>|<member>"。条件なしの iam_bindings と重なると binding を共有し、片方を外すともう片方の
// 権限も消える。機能から自動で決まる role (CI SA の自動 role、deploy の sugar、既定 compute SA など)
// は module の precondition が plan で止める。
function collectModuleProjectGrants(
  projectId: string,
  firebasePlatform: FirebasePlatformConfig,
): Map<string, string> {
  const grants = new Map<string, string>();
  const add = (role: unknown, member: string, source: string) => {
    if (typeof role === "string") {
      grants.set(`${role}|${normalizeIamMember(member)}`, source);
    }
  };
  const users = firebasePlatform.users;
  const hasDataConnect =
    Array.isArray(firebasePlatform.data_connect) &&
    firebasePlatform.data_connect.length > 0;
  if (Array.isArray(users)) {
    users.forEach((u, i) => {
      if (!isPlainObject(u) || typeof u.email !== "string") return;
      const member = `user:${u.email}`;
      const role = typeof u.role === "string" ? u.role : "viewer";
      add(`roles/${role}`, member, `users[${i}]`);
      if (u.deploy === true) {
        add("roles/cloudfunctions.admin", member, `users[${i}].deploy`);
        add("roles/artifactregistry.reader", member, `users[${i}].deploy`);
      }
      if (hasDataConnect && u.cloud_sql !== undefined && u.cloud_sql !== null) {
        add("roles/cloudsql.instanceUser", member, `users[${i}].cloud_sql`);
      }
    });
  }
  const ci = firebasePlatform.ci_service_account;
  if (ci === true || isPlainObject(ci)) {
    const cfg = isPlainObject(ci) ? ci : {};
    const accountId =
      typeof cfg.account_id === "string" ? cfg.account_id : "ci-deploy";
    const member = `serviceAccount:${accountId}@${projectId}.iam.gserviceaccount.com`;
    add("roles/runtimeconfig.admin", member, "ci_service_account");
    if (isStringArray(cfg.additional_roles)) {
      for (const r of cfg.additional_roles) {
        add(r, member, "ci_service_account.additional_roles");
      }
    }
  }
  const sas = firebasePlatform.service_accounts;
  if (Array.isArray(sas)) {
    sas.forEach((sa, i) => {
      if (!isPlainObject(sa) || typeof sa.account_id !== "string") return;
      if (!isStringArray(sa.roles)) return;
      const member = `serviceAccount:${sa.account_id}@${projectId}.iam.gserviceaccount.com`;
      for (const r of sa.roles) add(r, member, `service_accounts[${i}].roles`);
    });
  }
  const appHosting = firebasePlatform.app_hosting;
  const usesSharedComputeSa =
    Array.isArray(appHosting) &&
    appHosting.some(
      (a) =>
        isPlainObject(a) &&
        (a.service_account === undefined ||
          a.service_account === null ||
          a.service_account === ""),
    );
  if (usesSharedComputeSa) {
    const member = `serviceAccount:firebase-app-hosting-compute@${projectId}.iam.gserviceaccount.com`;
    add("roles/firebaseapphosting.computeRunner", member, "app_hosting (shared compute SA)");
    const ah = firebasePlatform.app_hosting_compute_sa;
    if (isPlainObject(ah) && isStringArray(ah.roles)) {
      for (const r of ah.roles) add(r, member, "app_hosting_compute_sa.roles");
    }
  }
  return grants;
}

export function validateIamBindings(
  firebasePlatform: FirebasePlatformConfig,
  projectId = "",
): void {
  if (!("iam_bindings" in firebasePlatform)) return;
  const val = firebasePlatform.iam_bindings;
  if (!Array.isArray(val)) {
    throw new Error(
      `iam_bindings must be a list of { name, role, members } (got ${JSON.stringify(val)}). Omit the key to grant nothing.`,
    );
  }
  const moduleGrants = projectId
    ? collectModuleProjectGrants(projectId, firebasePlatform)
    : new Map<string, string>();
  const names = new Set<string>();
  const pairs = new Set<string>();
  val.forEach((entry, i) => {
    const where = `iam_bindings[${i}]`;
    if (!isPlainObject(entry)) {
      throw new Error(
        `${where} must be an object { name, role, members } (got ${JSON.stringify(entry)})`,
      );
    }
    rejectUnknownKeys(where, entry, IAM_BINDING_KEYS);
    const { name, role, members } = entry;
    // YAML の空の `condition:` (null) は省略と同じ扱い。
    const condition = entry.condition ?? undefined;
    if (typeof name !== "string" || !IAM_BINDING_ID_RE.test(name)) {
      throw new Error(
        `${where}.name must be 1-63 characters of letters, digits, '_', '.' or '-' (got ${JSON.stringify(name)})`,
      );
    }
    if (names.has(name)) {
      throw new Error(`${where}.name "${name}" is used more than once`);
    }
    names.add(name);
    const at0 = `${where} (name="${name}")`;
    if (typeof role === "string") rejectUnresolvedPlaceholder(`${at0}.role`, role);
    if (typeof role !== "string" || !IAM_BINDING_ROLE_RE.test(role)) {
      throw new Error(
        `${at0}.role must be "roles/...", "projects/<id>/roles/..." or "organizations/<id>/roles/..." (got ${JSON.stringify(role)})`,
      );
    }
    if (condition !== undefined) {
      if (!isPlainObject(condition)) {
        throw new Error(
          `${at0}.condition must be an object { title, expression, description? } (got ${JSON.stringify(condition)}). Omit the key for no condition.`,
        );
      }
      rejectUnknownKeys(`${at0}.condition`, condition, IAM_BINDING_CONDITION_KEYS);
      for (const key of ["title", "expression"] as const) {
        if (typeof condition[key] !== "string" || condition[key] === "") {
          throw new Error(
            `${at0}.condition.${key} is required and must be a non-empty string`,
          );
        }
        rejectUnresolvedPlaceholder(`${at0}.condition.${key}`, condition[key] as string);
      }
      if (
        condition.description !== undefined &&
        condition.description !== null &&
        typeof condition.description !== "string"
      ) {
        throw new Error(`${at0}.condition.description must be a string`);
      }
      if (typeof condition.description === "string") {
        rejectUnresolvedPlaceholder(`${at0}.condition.description`, condition.description);
      }
      if (BASIC_ROLES.has(role)) {
        throw new Error(
          `${at0}: a condition cannot be set on the basic role "${role}" (GCP rejects conditional bindings of roles/viewer, roles/editor and roles/owner). Use a predefined or custom role instead.`,
        );
      }
    }
    // provider は condition を含めて付与を識別するので、condition が違えば別の付与として扱う。
    const conditionId =
      condition === undefined
        ? ""
        : JSON.stringify([
            condition.title,
            condition.expression,
            typeof condition.description === "string" ? condition.description : "",
          ]);
    if (!isPlainObject(members) || Object.keys(members).length === 0) {
      throw new Error(
        `${at0}.members must be a non-empty map of { <label>: <member> } (got ${JSON.stringify(members)})`,
      );
    }
    for (const [label, member] of Object.entries(members)) {
      const at = `${at0}.members.${label}`;
      if (!IAM_BINDING_ID_RE.test(label)) {
        throw new Error(
          `${at0}.members label "${label}" must be 1-63 characters of letters, digits, '_', '.' or '-'`,
        );
      }
      if (typeof member !== "string") {
        throw new Error(`${at} must be a string (got ${JSON.stringify(member)})`);
      }
      rejectUnresolvedPlaceholder(at, member);
      if (!IAM_BINDING_MEMBER_RE.test(member)) {
        throw new Error(
          `${at} must start with user:, serviceAccount:, group:, principal://iam.googleapis.com/ or principalSet://iam.googleapis.com/ (got ${JSON.stringify(member)}). domain:, allUsers and allAuthenticatedUsers are not supported.`,
        );
      }
      const grant = `${role}|${normalizeIamMember(member)}`;
      const pair = `${grant}|${conditionId}`;
      if (pairs.has(pair)) {
        throw new Error(
          `${at}: role "${role}" is already granted to "${member}" ${conditionId === "" ? "without a condition" : "with the same condition"} by another iam_bindings entry (emails are compared case-insensitively)`,
        );
      }
      pairs.add(pair);
      const other = conditionId === "" ? moduleGrants.get(grant) : undefined;
      if (other !== undefined) {
        throw new Error(
          `${at}: role "${role}" is already granted to "${member}" by ${other}. Non-authoritative grants of the same pair share one binding, so removing one would remove the other. Drop it from iam_bindings.`,
        );
      }
    }
  });
}

// monitoring ({ notification_channels, log_metrics, alert_policies })。terraform の object 変換は
// 未知の属性を黙って捨てるので、打ち間違い (例 alert_policy) は通知が作られないまま通る。
// 形 (未知の key・型・condition の種類・channels の参照先) を Action でも確かめ、run を作る前に止める。
// 値の細かい検査 (severity・duration の書式など) は module の validation (variables.tf) が行う。
const MONITORING_KEYS = ["notification_channels", "log_metrics", "alert_policies"] as const;
const MONITORING_CHANNEL_KEYS = ["type", "display_name", "labels"] as const;
const MONITORING_CHANNEL_LABELS: Record<string, string> = {
  email: "email_address",
  pubsub: "topic",
};
const MONITORING_LOG_METRIC_KEYS = ["filter", "description", "label_extractors", "labels"] as const;
const MONITORING_POLICY_KEYS = [
  "display_name",
  "channels",
  "documentation",
  "severity",
  "combiner",
  "notification_rate_limit",
  "auto_close",
  "conditions",
] as const;
const MONITORING_CONDITION_KINDS = ["log_match", "threshold", "absent"] as const;
const MONITORING_CONDITION_KEYS = ["display_name", ...MONITORING_CONDITION_KINDS] as const;
const MONITORING_AGGREGATION_KEYS = [
  "alignment_period",
  "per_series_aligner",
  "cross_series_reducer",
  "group_by_fields",
] as const;
const MONITORING_KIND_KEYS: Record<(typeof MONITORING_CONDITION_KINDS)[number], readonly string[]> = {
  log_match: ["filter", "label_extractors"],
  threshold: ["filter", "comparison", "threshold_value", "duration", ...MONITORING_AGGREGATION_KEYS],
  absent: ["filter", "duration", ...MONITORING_AGGREGATION_KEYS],
};
const MONITORING_KIND_REQUIRED: Record<(typeof MONITORING_CONDITION_KINDS)[number], readonly string[]> = {
  log_match: ["filter"],
  threshold: ["filter", "comparison", "threshold_value", "duration"],
  absent: ["filter", "duration"],
};
// resource のキーになる map の key (module の validation と同じ)。
const MONITORING_ID_RE = /^[A-Za-z0-9_.-]{1,63}$/;
// Logging の metric 名の規則: 100 文字まで、A-Z a-z 0-9 と _-.,+!*'()%/。"/" は階層の区切りで先頭に置けない。
const MONITORING_METRIC_ID_RE = /^[A-Za-z0-9_.,+!*'()%-][A-Za-z0-9_.,+!*'()%\/-]{0,99}$/;
// MetricThreshold.comparison は GT / LT だけを受け付ける (API の仕様)。
const MONITORING_COMPARISONS = new Set(["COMPARISON_GT", "COMPARISON_LT"]);

function requireNonEmptyString(at: string, val: unknown): void {
  if (typeof val !== "string" || val === "") {
    throw new Error(`${at} is required and must be a non-empty string (got ${JSON.stringify(val)})`);
  }
}

function optionalString(at: string, val: unknown): void {
  if (val !== undefined && val !== null && typeof val !== "string") {
    throw new Error(`${at} must be a string (got ${JSON.stringify(val)})`);
  }
}

function optionalStringMap(at: string, val: unknown): void {
  if (val === undefined || val === null) return;
  if (!isPlainObject(val) || !Object.values(val).every((v) => typeof v === "string")) {
    throw new Error(`${at} must be a map of strings (got ${JSON.stringify(val)})`);
  }
}

function monitoringMap(at: string, val: unknown): Record<string, unknown> {
  if (val === undefined || val === null) return {};
  if (!isPlainObject(val)) {
    throw new Error(`${at} must be a map of { <name>: { ... } } (got ${JSON.stringify(val)})`);
  }
  return val;
}

export function validateMonitoring(firebasePlatform: FirebasePlatformConfig): void {
  if (!("monitoring" in firebasePlatform)) return;
  const val = firebasePlatform.monitoring;
  if (!isPlainObject(val)) {
    throw new Error(
      `monitoring must be an object { notification_channels, log_metrics, alert_policies } (got ${JSON.stringify(val)}). Omit the key to create nothing.`,
    );
  }
  rejectUnknownKeys("monitoring", val, MONITORING_KEYS);

  const channels = monitoringMap("monitoring.notification_channels", val.notification_channels);
  for (const [name, ch] of Object.entries(channels)) {
    const at = `monitoring.notification_channels.${name}`;
    if (!MONITORING_ID_RE.test(name)) {
      throw new Error(`${at}: the name must be 1-63 characters of letters, digits, '_', '.' or '-'`);
    }
    if (!isPlainObject(ch)) {
      throw new Error(`${at} must be an object { type, labels, display_name? } (got ${JSON.stringify(ch)})`);
    }
    rejectUnknownKeys(at, ch, MONITORING_CHANNEL_KEYS);
    const label = typeof ch.type === "string" ? MONITORING_CHANNEL_LABELS[ch.type] : undefined;
    if (label === undefined) {
      throw new Error(`${at}.type must be "email" or "pubsub" (got ${JSON.stringify(ch.type)})`);
    }
    optionalString(`${at}.display_name`, ch.display_name);
    if (!isPlainObject(ch.labels)) {
      throw new Error(`${at}.labels must be an object { ${label}: ... } (got ${JSON.stringify(ch.labels)})`);
    }
    rejectUnknownKeys(`${at}.labels`, ch.labels, [label]);
    requireNonEmptyString(`${at}.labels.${label}`, ch.labels[label]);
    rejectUnresolvedPlaceholder(`${at}.labels.${label}`, ch.labels[label] as string);
  }

  const metrics = monitoringMap("monitoring.log_metrics", val.log_metrics);
  for (const [name, m] of Object.entries(metrics)) {
    const at = `monitoring.log_metrics.${name}`;
    if (!MONITORING_METRIC_ID_RE.test(name)) {
      throw new Error(
        `${at}: the metric name must be 1-100 characters of letters, digits and _-.,+!*'()%/ (not starting with '/')`,
      );
    }
    if (!isPlainObject(m)) {
      throw new Error(`${at} must be an object { filter, ... } (got ${JSON.stringify(m)})`);
    }
    rejectUnknownKeys(at, m, MONITORING_LOG_METRIC_KEYS);
    requireNonEmptyString(`${at}.filter`, m.filter);
    optionalString(`${at}.description`, m.description);
    optionalStringMap(`${at}.label_extractors`, m.label_extractors);
    optionalStringMap(`${at}.labels`, m.labels);
    const extractors = isPlainObject(m.label_extractors) ? Object.keys(m.label_extractors) : [];
    const described = isPlainObject(m.labels) ? Object.keys(m.labels) : [];
    const orphan = described.filter((l) => !extractors.includes(l));
    if (orphan.length > 0) {
      throw new Error(
        `${at}.labels describes label(s) ${orphan.map((l) => `"${l}"`).join(", ")} that are not in label_extractors`,
      );
    }
  }

  const policies = monitoringMap("monitoring.alert_policies", val.alert_policies);
  for (const [name, p] of Object.entries(policies)) {
    const at = `monitoring.alert_policies.${name}`;
    if (!MONITORING_ID_RE.test(name)) {
      throw new Error(`${at}: the name must be 1-63 characters of letters, digits, '_', '.' or '-'`);
    }
    if (!isPlainObject(p)) {
      throw new Error(`${at} must be an object { display_name, channels, conditions, ... } (got ${JSON.stringify(p)})`);
    }
    rejectUnknownKeys(at, p, MONITORING_POLICY_KEYS);
    requireNonEmptyString(`${at}.display_name`, p.display_name);
    for (const key of ["documentation", "severity", "combiner", "notification_rate_limit", "auto_close"] as const) {
      optionalString(`${at}.${key}`, p[key]);
    }
    if (!isStringArray(p.channels)) {
      throw new Error(`${at}.channels must be a list of notification_channels names (got ${JSON.stringify(p.channels)})`);
    }
    for (const ch of p.channels) {
      if (!Object.hasOwn(channels, ch)) {
        throw new Error(`${at}.channels: "${ch}" is not in monitoring.notification_channels`);
      }
    }
    if (!Array.isArray(p.conditions) || p.conditions.length === 0) {
      throw new Error(`${at}.conditions must be a non-empty list (got ${JSON.stringify(p.conditions)})`);
    }
    let hasLogMatch = false;
    p.conditions.forEach((c, i) => {
      const cat = `${at}.conditions[${i}]`;
      if (!isPlainObject(c)) {
        throw new Error(`${cat} must be an object { display_name, log_match | threshold | absent } (got ${JSON.stringify(c)})`);
      }
      rejectUnknownKeys(cat, c, MONITORING_CONDITION_KEYS);
      requireNonEmptyString(`${cat}.display_name`, c.display_name);
      const kinds = MONITORING_CONDITION_KINDS.filter((k) => c[k] !== undefined && c[k] !== null);
      if (kinds.length !== 1) {
        throw new Error(
          `${cat} must set exactly one of log_match / threshold / absent (got ${kinds.length === 0 ? "none" : kinds.join(", ")})`,
        );
      }
      const kind = kinds[0];
      const body = c[kind];
      if (!isPlainObject(body)) {
        throw new Error(`${cat}.${kind} must be an object (got ${JSON.stringify(body)})`);
      }
      rejectUnknownKeys(`${cat}.${kind}`, body, MONITORING_KIND_KEYS[kind]);
      for (const key of MONITORING_KIND_REQUIRED[kind]) {
        if (key === "threshold_value") {
          if (typeof body[key] !== "number") {
            throw new Error(`${cat}.${kind}.threshold_value is required and must be a number (got ${JSON.stringify(body[key])})`);
          }
        } else {
          requireNonEmptyString(`${cat}.${kind}.${key}`, body[key]);
        }
      }
      if (kind === "log_match") {
        hasLogMatch = true;
        optionalStringMap(`${cat}.log_match.label_extractors`, body.label_extractors);
      } else {
        for (const key of ["alignment_period", "per_series_aligner", "cross_series_reducer"] as const) {
          optionalString(`${cat}.${kind}.${key}`, body[key]);
        }
        if (body.group_by_fields !== undefined && body.group_by_fields !== null && !isStringArray(body.group_by_fields)) {
          throw new Error(`${cat}.${kind}.group_by_fields must be a list of strings`);
        }
        if (kind === "threshold" && !MONITORING_COMPARISONS.has(body.comparison as string)) {
          throw new Error(
            `${cat}.threshold.comparison must be COMPARISON_GT or COMPARISON_LT (got ${JSON.stringify(body.comparison)})`,
          );
        }
        // aggregations は API が受け付ける組み合わせだけを通す (module の validation と同じ)。
        const set = (v: unknown): boolean => v !== undefined && v !== null;
        const aligner = body.per_series_aligner;
        const reducer = body.cross_series_reducer;
        const hasPeriod = set(body.alignment_period);
        const realAligner = set(aligner) && aligner !== "ALIGN_NONE";
        const realReducer = set(reducer) && reducer !== "REDUCE_NONE";
        if (realAligner && !hasPeriod) {
          throw new Error(`${cat}.${kind}: per_series_aligner ${JSON.stringify(aligner)} needs alignment_period`);
        }
        if (realReducer && !(realAligner && hasPeriod)) {
          throw new Error(
            `${cat}.${kind}: cross_series_reducer ${JSON.stringify(reducer)} needs a per_series_aligner other than ALIGN_NONE and alignment_period`,
          );
        }
        if (Array.isArray(body.group_by_fields) && body.group_by_fields.length > 0 && !realReducer) {
          throw new Error(`${cat}.${kind}: group_by_fields needs a cross_series_reducer other than REDUCE_NONE`);
        }
      }
    });
    if (hasLogMatch && p.conditions.length > 1) {
      throw new Error(`${at}: a policy with a log_match condition must have only that condition`);
    }
    if (!hasLogMatch && p.notification_rate_limit !== undefined && p.notification_rate_limit !== null) {
      throw new Error(`${at}.notification_rate_limit can only be set on a policy with a log_match condition`);
    }
  }
}

function toHclValue(val: unknown): string {
  if (val === null || val === undefined) return "null";
  if (val === true) return "true";
  if (val === false) return "false";
  if (typeof val === "number") return String(val);
  if (typeof val === "string") {
    const escaped = val.replace(/\$\{/g, "$$$${").replace(/%\{/g, "%%{");
    return JSON.stringify(escaped);
  }
  if (Array.isArray(val)) {
    const items = val.map(toHclValue);
    return `[${items.join(", ")}]`;
  }
  if (typeof val === "object") {
    const entries = Object.entries(val as Record<string, unknown>).map(
      ([k, v]) => `${JSON.stringify(k)} = ${toHclValue(v)}`,
    );
    return `{ ${entries.join(", ")} }`;
  }
  return JSON.stringify(val);
}

/**
 * Normalize a feature flag value (single-instance features).
 *   null / undefined → null
 *   true / "true" → true
 *   false / "false" → null  (disable the feature)
 *   object → the object itself (passed as HCL)
 *
 * Throws for unexpected types (number, array, non-boolean string, etc.)
 */
function normalizeFeatureFlag(key: string, val: unknown): unknown {
  if (val === null || val === undefined) return null;
  if (val === true || val === "true") return true;
  if (val === false || val === "false") return null;
  if (Array.isArray(val)) {
    throw new Error(
      `Invalid value for feature key "${key}": expected null, boolean, or object but got array`,
    );
  }
  if (typeof val === "object") return val;
  throw new Error(
    `Invalid value for feature key "${key}": expected null, boolean, or object but got ${typeof val} (${JSON.stringify(val)})`,
  );
}

/**
 * Normalize a list-feature value (multi-instance features: apps / hosting /
 * app_hosting)。
 *   null / undefined → null
 *   false / "false" → null  (disable the feature)
 *   array → array (validated as object-array、apps の場合は type discrimination も check)
 *   その他 → throw
 *
 * 単数 object / true / 文字列の各 shorthand はサポートしない (array にしてから
 * 渡す前提)。
 *
 * apps の場合の追加 validation (Terraform module 側でも check されるが、Action
 * 側で早めに落として fail-fast):
 *   - 各 entry の type は "web" | "ios" | "android"
 *   - type=ios なら bundle_id required (空文字でも error)
 *   - type=android なら package_name required
 */
const APPS_VALID_TYPES = new Set(["web", "ios", "android"]);

function normalizeListFeatureFlag(key: string, val: unknown): unknown {
  if (val === null || val === undefined) return null;
  if (val === false || val === "false") return null;
  if (Array.isArray(val)) {
    for (let i = 0; i < val.length; i++) {
      const item = val[i];
      if (item === null || typeof item !== "object" || Array.isArray(item)) {
        throw new Error(
          `Invalid value for list-feature key "${key}" at index ${i}: expected an object but got ${
            Array.isArray(item) ? "array" : typeof item
          } (${JSON.stringify(item)})`,
        );
      }
      if (key === "apps") {
        validateAppEntry(i, item as Record<string, unknown>);
      }
      if (key === "firestore") {
        validateFirestoreEntry(i, item as Record<string, unknown>);
      }
      if (key === "data_connect") {
        validateDataConnectEntry(i, item as Record<string, unknown>);
      }
    }
    return val;
  }
  throw new Error(
    `Invalid value for list-feature key "${key}": expected null or array of objects but got ${typeof val} (${JSON.stringify(val)})`,
  );
}

const FIRESTORE_VALID_TYPES = new Set(["FIRESTORE_NATIVE", "DATASTORE_MODE"]);

function validateFirestoreEntry(
  index: number,
  entry: Record<string, unknown>,
): void {
  const databaseId = entry.database_id;
  if (typeof databaseId !== "string" || databaseId === "") {
    throw new Error(
      `firestore[${index}]: 'database_id' is required and must be a non-empty string (got ${JSON.stringify(databaseId)})`,
    );
  }
  if (entry.type !== undefined && !FIRESTORE_VALID_TYPES.has(entry.type as string)) {
    throw new Error(
      `firestore[${index}] (database_id="${databaseId}"): 'type' must be "FIRESTORE_NATIVE" or "DATASTORE_MODE" (got ${JSON.stringify(entry.type)})`,
    );
  }
}

function validateDataConnectEntry(
  index: number,
  entry: Record<string, unknown>,
): void {
  const serviceId = entry.service_id;
  if (typeof serviceId !== "string" || serviceId === "") {
    throw new Error(
      `data_connect[${index}]: 'service_id' is required and must be a non-empty string (got ${JSON.stringify(serviceId)})`,
    );
  }
  const cloudSql = entry.cloud_sql;
  if (cloudSql === null || typeof cloudSql !== "object" || Array.isArray(cloudSql)) {
    throw new Error(
      `data_connect[${index}] (service_id="${serviceId}"): 'cloud_sql' is required and must be an object`,
    );
  }
  const cs = cloudSql as Record<string, unknown>;
  if (typeof cs.instance_id !== "string" || cs.instance_id === "") {
    throw new Error(
      `data_connect[${index}] (service_id="${serviceId}"): 'cloud_sql.instance_id' is required and must be a non-empty string`,
    );
  }
  if (typeof cs.database !== "string" || cs.database === "") {
    throw new Error(
      `data_connect[${index}] (service_id="${serviceId}"): 'cloud_sql.database' is required and must be a non-empty string`,
    );
  }
  validateMaintenanceWindow(
    `data_connect[${index}].cloud_sql.maintenance_window (service_id="${serviceId}")`,
    cs.maintenance_window,
  );
  const pitr = cs.point_in_time_recovery;
  if (pitr !== undefined && pitr !== null && typeof pitr !== "boolean") {
    throw new Error(
      `data_connect[${index}].cloud_sql.point_in_time_recovery (service_id="${serviceId}") must be true or false (got ${JSON.stringify(pitr)})`,
    );
  }
  // BUILT_IN Cloud SQL users (password ログイン用)。IAM 非連動なので name+password
  // だけを持つ。placeholder 展開は既に済んでいる前提で、未解決 (`${...}` 残り) を
  // fail-fast する (= cloud_sql_secrets の渡し忘れ / typo を平文 password 化しない)。
  const users = cs.users;
  if (users !== undefined && users !== null) {
    if (!Array.isArray(users)) {
      throw new Error(
        `data_connect[${index}] (service_id="${serviceId}"): 'cloud_sql.users' must be an array of { name, password }`,
      );
    }
    for (let ui = 0; ui < users.length; ui++) {
      const bu = users[ui];
      if (bu === null || typeof bu !== "object" || Array.isArray(bu)) {
        throw new Error(
          `data_connect[${index}].cloud_sql.users[${ui}] (service_id="${serviceId}"): expected an object { name, password }`,
        );
      }
      const b = bu as Record<string, unknown>;
      if (typeof b.name !== "string" || b.name === "") {
        throw new Error(
          `data_connect[${index}].cloud_sql.users[${ui}] (service_id="${serviceId}"): 'name' is required (BUILT_IN Postgres user name)`,
        );
      }
      if (typeof b.password !== "string" || b.password === "") {
        throw new Error(
          `data_connect[${index}].cloud_sql.users[${ui}] (name="${b.name}"): 'password' is required for a BUILT_IN Cloud SQL user`,
        );
      }
      if (b.password.includes("${")) {
        throw new Error(
          `data_connect[${index}].cloud_sql.users[${ui}] (name="${b.name}"): password still contains an unresolved placeholder ("${b.password}"). Provide its value via the Action's 'cloud_sql_secrets' input.`,
        );
      }
    }
  }
}

// Cloud SQL のメンテナンスの時間帯 ({ day, hour, update_track })。terraform の object 変換は未知の
// 属性を黙って捨てるので (例 weekday)、形と値の範囲を Action でも確かめ、run を作る前に止める。
const MAINTENANCE_WINDOW_KEYS = ["day", "hour", "update_track"] as const;
const MAINTENANCE_WINDOW_UPDATE_TRACKS = ["canary", "stable", "week5"] as const;

function validateMaintenanceWindow(at: string, val: unknown): void {
  if (val === undefined || val === null) return;
  if (!isPlainObject(val)) {
    throw new Error(
      `${at} must be an object { day, hour, update_track } (got ${JSON.stringify(val)}). Omit the key to let Google pick the time.`,
    );
  }
  rejectUnknownKeys(at, val, MAINTENANCE_WINDOW_KEYS);
  const intIn = (v: unknown, min: number, max: number): boolean =>
    typeof v === "number" && Number.isInteger(v) && v >= min && v <= max;
  if (!intIn(val.day, 1, 7)) {
    throw new Error(
      `${at}.day must be an integer 1 (Monday) .. 7 (Sunday), in UTC (got ${JSON.stringify(val.day)})`,
    );
  }
  if (!intIn(val.hour, 0, 23)) {
    throw new Error(`${at}.hour must be an integer 0 .. 23, in UTC (got ${JSON.stringify(val.hour)})`);
  }
  const track = val.update_track;
  if (
    track !== undefined &&
    track !== null &&
    !(typeof track === "string" && (MAINTENANCE_WINDOW_UPDATE_TRACKS as readonly string[]).includes(track))
  ) {
    throw new Error(
      `${at}.update_track must be one of ${MAINTENANCE_WINDOW_UPDATE_TRACKS.join(", ")} (got ${JSON.stringify(track)})`,
    );
  }
}

/** data_connect のどれかの entry が cloud_sql.maintenance_window を持つか (v2.3.0 より前の module は黙って捨てる) */
export function usesCloudSqlMaintenanceWindow(firebasePlatform: FirebasePlatformConfig): boolean {
  const dc = firebasePlatform["data_connect"];
  if (!Array.isArray(dc)) return false;
  return dc.some((s) => {
    if (!isPlainObject(s) || !isPlainObject(s.cloud_sql)) return false;
    const w = s.cloud_sql.maintenance_window;
    return w !== undefined && w !== null;
  });
}

/** data_connect のどれかの entry が cloud_sql.point_in_time_recovery: true を持つか (v2.7.0 より前の module は黙って捨てる) */
export function usesCloudSqlPointInTimeRecovery(firebasePlatform: FirebasePlatformConfig): boolean {
  const dc = firebasePlatform["data_connect"];
  if (!Array.isArray(dc)) return false;
  return dc.some(
    (s) => isPlainObject(s) && isPlainObject(s.cloud_sql) && s.cloud_sql.point_in_time_recovery === true,
  );
}

function validateAppEntry(
  index: number,
  entry: Record<string, unknown>,
): void {
  const name = entry.name;
  if (typeof name !== "string" || name === "") {
    throw new Error(
      `apps[${index}]: 'name' is required and must be a non-empty string (got ${JSON.stringify(name)})`,
    );
  }
  const type = entry.type;
  if (typeof type !== "string" || !APPS_VALID_TYPES.has(type)) {
    throw new Error(
      `apps[${index}] (name="${name}"): 'type' must be one of "web" | "ios" | "android" (got ${JSON.stringify(type)})`,
    );
  }
  if (type === "ios") {
    if (typeof entry.bundle_id !== "string" || entry.bundle_id === "") {
      throw new Error(
        `apps[${index}] (name="${name}", type="ios"): 'bundle_id' is required and must be a non-empty string`,
      );
    }
  }
  if (type === "android") {
    if (typeof entry.package_name !== "string" || entry.package_name === "") {
      throw new Error(
        `apps[${index}] (name="${name}", type="android"): 'package_name' is required and must be a non-empty string`,
      );
    }
  }
}

// ---------------------------------------------------------------------------
// Cloud SQL user policy: どの project role なら users[].cloud_sql (CLOUD_IAM_USER)
// を許すか。決め打ちを避け、env ごとに firebase_platform.cloud_sql_user_policy
// .allowed_roles で上書きできる (未指定なら最小権限側の ["owner"])。
// prd は ["owner"]、stg/dev は ["owner","editor"] のような env 差分を想定。
// ---------------------------------------------------------------------------

const DEFAULT_CLOUD_SQL_USER_ROLES = ["owner"];

export function getAllowedCloudSqlRoles(
  firebasePlatform: FirebasePlatformConfig,
): string[] {
  const policy = firebasePlatform["cloud_sql_user_policy"];
  if (policy && typeof policy === "object" && !Array.isArray(policy)) {
    const roles = (policy as Record<string, unknown>)["allowed_roles"];
    if (
      Array.isArray(roles) &&
      roles.length > 0 &&
      roles.every((r) => typeof r === "string")
    ) {
      return roles as string[];
    }
  }
  return DEFAULT_CLOUD_SQL_USER_ROLES;
}

/**
 * users[].cloud_sql (= CLOUD_IAM_USER 付与) の事前 validation。
 *   - role が allowed_roles に含まれること (viewer 等に DB access を渡さない)
 *   - password を持たないこと (BUILT_IN は data_connect 側に書く)
 *   - instance_id が data_connect の instance と一致 (省略時は単一 instance 自動採用、
 *     複数あって未指定なら曖昧としてエラー)
 * fail-fast で TFC run 前に落とす。
 */
export function validateUsersCloudSql(
  firebasePlatform: FirebasePlatformConfig,
): void {
  const users = firebasePlatform["users"];
  if (!Array.isArray(users)) return;

  const allowedRoles = getAllowedCloudSqlRoles(firebasePlatform);

  const dc = firebasePlatform["data_connect"];
  const instanceIds = new Set<string>();
  if (Array.isArray(dc)) {
    for (const s of dc) {
      const cs =
        s && typeof s === "object" && !Array.isArray(s)
          ? (s as Record<string, unknown>).cloud_sql
          : null;
      if (cs && typeof cs === "object" && !Array.isArray(cs)) {
        const iid = (cs as Record<string, unknown>).instance_id;
        if (typeof iid === "string" && iid !== "") instanceIds.add(iid);
      }
    }
  }
  const soleInstance = instanceIds.size === 1 ? [...instanceIds][0] : "";

  for (let i = 0; i < users.length; i++) {
    const u = users[i];
    if (!u || typeof u !== "object" || Array.isArray(u)) continue;
    const uo = u as Record<string, unknown>;
    const cloudSql = uo.cloud_sql;
    if (cloudSql === undefined || cloudSql === null) continue;
    const email = typeof uo.email === "string" ? uo.email : "(no email)";
    if (typeof cloudSql !== "object" || Array.isArray(cloudSql)) {
      throw new Error(
        `users[${i}] (email="${email}"): 'cloud_sql' must be an object (use {} to grant IAM DB access on the sole instance, or { instance_id: ... }).`,
      );
    }
    const cs = cloudSql as Record<string, unknown>;
    if ("password" in cs) {
      throw new Error(
        `users[${i}] (email="${email}"): 'cloud_sql.password' is not allowed here — users[].cloud_sql creates an IAM DB user (no password). Declare password (BUILT_IN) users under data_connect[].cloud_sql.users instead.`,
      );
    }
    const role = typeof uo.role === "string" ? uo.role : "viewer";
    if (!allowedRoles.includes(role)) {
      throw new Error(
        `users[${i}] (email="${email}"): role "${role}" is not permitted to receive Cloud SQL access. Allowed roles: [${allowedRoles.join(", ")}]. Adjust the user's role or firebase_platform.cloud_sql_user_policy.allowed_roles.`,
      );
    }
    const explicit =
      typeof cs.instance_id === "string" ? cs.instance_id : "";
    const resolved = explicit !== "" ? explicit : soleInstance;
    if (resolved === "") {
      throw new Error(
        instanceIds.size === 0
          ? `users[${i}] (email="${email}"): cloud_sql access requires a data_connect Cloud SQL instance, but none is defined.`
          : `users[${i}] (email="${email}"): multiple Cloud SQL instances exist ([${[...instanceIds].join(", ")}]); set cloud_sql.instance_id explicitly.`,
      );
    }
    if (!instanceIds.has(resolved)) {
      throw new Error(
        `users[${i}] (email="${email}"): cloud_sql.instance_id "${resolved}" does not match any data_connect Cloud SQL instance ([${[...instanceIds].join(", ")}]).`,
      );
    }
  }
}

/**
 * normalize 済み data_connect が BUILT_IN password を含むか。含むなら TFC 変数
 * `data_connect` を sensitive にして平文 password を TFC UI/API から隠す。
 */
function dataConnectHasBuiltinPassword(normalized: unknown): boolean {
  if (!Array.isArray(normalized)) return false;
  return normalized.some((s) => {
    const cs =
      s && typeof s === "object" && !Array.isArray(s)
        ? (s as Record<string, unknown>).cloud_sql
        : null;
    const users =
      cs && typeof cs === "object" && !Array.isArray(cs)
        ? (cs as Record<string, unknown>).users
        : null;
    return (
      Array.isArray(users) &&
      users.some(
        (bu) =>
          bu &&
          typeof bu === "object" &&
          typeof (bu as Record<string, unknown>).password === "string" &&
          (bu as Record<string, unknown>).password !== "",
      )
    );
  });
}

// ---------------------------------------------------------------------------
// Build Terraform variable specs from firebase_platform config
// ---------------------------------------------------------------------------

export function buildTerraformVariables(
  projectId: string,
  firebasePlatform: FirebasePlatformConfig,
): VariableSpec[] {
  // Cloud SQL の CLOUD_IAM_USER 付与 (users[].cloud_sql) を事前 validation。
  validateUsersCloudSql(firebasePlatform);
  // v1 で消えた key を黙って捨てない（付与が消える plan を作らない）。
  rejectV1RemovedKeys(firebasePlatform);
  validateSaGrants(firebasePlatform);
  validateIamBindings(firebasePlatform, projectId);
  validateMonitoring(firebasePlatform);

  const vars: VariableSpec[] = [];

  vars.push({
    key: "project_id",
    value: projectId,
    category: "terraform",
    hcl: false,
    sensitive: false,
  });

  for (const key of FEATURE_KEYS) {
    const raw = firebasePlatform[key];
    const normalized = normalizeFeatureFlag(key, raw);
    vars.push({
      key,
      value: toHclValue(normalized),
      category: "terraform",
      hcl: true,
      sensitive: false,
    });
  }

  for (const key of LIST_FEATURE_KEYS) {
    const raw = firebasePlatform[key];
    const normalized = normalizeListFeatureFlag(key, raw);
    // data_connect が BUILT_IN password を含む場合は変数全体を sensitive にして
    // TFC 上で平文 password を隠す (data_connect は 1 変数に HCL 直列化されるため、
    // password だけを分離せず変数単位で sensitive 化する)。
    const sensitive =
      key === "data_connect" && dataConnectHasBuiltinPassword(normalized);
    vars.push({
      key,
      value: toHclValue(normalized),
      category: "terraform",
      hcl: true,
      sensitive,
    });
  }

  for (const key of PASSTHROUGH_KEYS) {
    const raw = firebasePlatform[key];
    if (raw !== undefined) {
      vars.push({
        key,
        value: toHclValue(raw),
        category: "terraform",
        hcl: true,
        sensitive: false,
      });
    }
  }

  return vars;
}

// ---------------------------------------------------------------------------
// Build environment variable specs for TFC Dynamic Credentials
// ---------------------------------------------------------------------------

export function buildEnvVariables(
  saEmail: string,
  targetProjectId: string,
  bootstrapProjectNumber: string,
  poolId: string,
  providerId: string,
): VariableSpec[] {
  const wifProvider = bootstrapProjectNumber
    ? `projects/${bootstrapProjectNumber}/locations/global/workloadIdentityPools/${poolId}/providers/${providerId}`
    : "";

  return [
    {
      key: "TFC_GCP_PROVIDER_AUTH",
      value: "true",
      category: "env",
      hcl: false,
      sensitive: false,
    },
    {
      key: "TFC_GCP_RUN_SERVICE_ACCOUNT_EMAIL",
      value: saEmail,
      category: "env",
      hcl: false,
      sensitive: false,
    },
    {
      key: "TFC_GCP_WORKLOAD_PROVIDER_NAME",
      value: wifProvider,
      category: "env",
      hcl: false,
      sensitive: false,
    },
    {
      key: "GOOGLE_PROJECT",
      value: targetProjectId,
      category: "env",
      hcl: false,
      sensitive: false,
    },
  ];
}

// ---------------------------------------------------------------------------
// Apply-result notifications (settings.yml の firebase_platform.notifications)
// ---------------------------------------------------------------------------

export const NOTIFICATION_NAME_PREFIX = "firebase-platform-notify-";
const DEFAULT_NOTIFICATION_TRIGGERS = [
  "run:completed",
  "run:errored",
  "run:needs_attention",
];
const VALID_DESTINATION_TYPES = ["slack", "generic", "microsoft-teams"];

/** URL のホストが hooks.slack.com か (部分一致では他ホストの URL も通ってしまうため host で判定) */
const isSlackWebhookUrl = (url: string): boolean => {
  try {
    // 末尾ドット付きの FQDN (hooks.slack.com.) も同じホストとして扱う
    return new URL(url).hostname.replace(/\.$/, "") === "hooks.slack.com";
  } catch {
    return false;
  }
};

export interface ParsedNotification {
  url: string;
  destinationType: string;
  triggers: string[];
  hmacToken?: string;
}

/**
 * settings.yml の firebase_platform.notifications をパースする。
 *
 * apply 結果を webhook (Slack 等) に通知する TFC notification の宣言。各 entry:
 *   url      = 通知先 URL (必須。空ならその entry は skip)
 *   type     = "slack" | "generic" | "microsoft-teams" (省略時 host 自動判定:
 *              host が hooks.slack.com なら slack、それ以外 generic)
 *   triggers = TFC trigger 配列 (省略時 run:completed / errored / needs_attention)
 *   hmac_secret = generic 用の署名 secret (任意)
 *
 * オプション機能なので **未設定・空・不正でも throw せず** 寛容に握りつぶす
 * (通知設定の不備で apply dispatch 全体を失敗させない)。
 */
export function parseNotifications(
  firebasePlatform: FirebasePlatformConfig,
): ParsedNotification[] {
  const raw = firebasePlatform["notifications"];
  if (raw === undefined || raw === null || !Array.isArray(raw)) return [];
  const out: ParsedNotification[] = [];
  for (const item of raw) {
    if (typeof item !== "object" || item === null || Array.isArray(item)) {
      continue;
    }
    const o = item as Record<string, unknown>;
    const url = typeof o.url === "string" ? o.url.trim() : "";
    if (url === "") continue; // url 未設定はエラーにせず skip
    const destinationType =
      typeof o.type === "string" && VALID_DESTINATION_TYPES.includes(o.type)
        ? o.type
        : isSlackWebhookUrl(url)
          ? "slack"
          : "generic";
    const triggers =
      Array.isArray(o.triggers) &&
      o.triggers.length > 0 &&
      o.triggers.every((t) => typeof t === "string")
        ? (o.triggers as string[])
        : DEFAULT_NOTIFICATION_TRIGGERS;
    const hmacToken =
      typeof o.hmac_secret === "string" && o.hmac_secret !== ""
        ? o.hmac_secret
        : undefined;
    out.push({ url, destinationType, triggers, hmacToken });
  }
  return out;
}

// ---------------------------------------------------------------------------
// Run message (metadata JSON for Phase 2 webhook routing)
// ---------------------------------------------------------------------------

export interface RunMessageMeta {
  service: string;
  environments: string[];
  labels: string[];
  source_repo: string;
  sha: string;
  // 使用する terraform-google-platform module バージョン。TFC コンソールの
  // run message でどの版が適用されたか一目で分かるようにするため含める。
  module_version: string;
}

export function buildRunMessage(meta: RunMessageMeta): string {
  return JSON.stringify(meta);
}

// ---------------------------------------------------------------------------
// Environment gating (status + label regex AND match)
// ---------------------------------------------------------------------------

export type SkipReason = "status_inactive" | "labels_mismatch";

export interface SkipDecision {
  skip: boolean;
  reason?: SkipReason;
  detail?: string;
}

export function parseLabelsInput(raw: string): string[] {
  const trimmed = raw.trim();
  if (trimmed === "") return [];
  let parsed: unknown;
  try {
    parsed = JSON.parse(trimmed);
  } catch (e) {
    throw new Error(
      `Invalid labels input: expected a JSON array of strings (e.g. '["^tier:dev$","^region:apne1$"]'), got ${JSON.stringify(raw)} — ${
        e instanceof Error ? e.message : String(e)
      }`,
    );
  }
  if (!Array.isArray(parsed)) {
    throw new Error(
      `Invalid labels input: expected a JSON array of strings, got ${typeof parsed}`,
    );
  }
  return parsed.map((v, i) => {
    if (typeof v !== "string") {
      throw new Error(
        `Invalid labels input: element [${i}] must be a string, got ${typeof v} (${JSON.stringify(v)})`,
      );
    }
    return v;
  });
}

/**
 * Parse the `environments` input — a JSON array string of env key names.
 * Returns [] for empty / whitespace-only input. Throws on malformed JSON,
 * non-array values, or non-string elements. Duplicate entries are deduped
 * while preserving first-seen order.
 */
export function parseEnvironmentsInput(raw: string): string[] {
  const trimmed = raw.trim();
  if (trimmed === "") return [];
  let parsed: unknown;
  try {
    parsed = JSON.parse(trimmed);
  } catch (e) {
    throw new Error(
      `Invalid environments input: expected a JSON array of env key strings (e.g. '["dev-001","dev-002"]'), got ${JSON.stringify(raw)} — ${
        e instanceof Error ? e.message : String(e)
      }`,
    );
  }
  if (!Array.isArray(parsed)) {
    throw new Error(
      `Invalid environments input: expected a JSON array of strings, got ${typeof parsed}`,
    );
  }
  const seen = new Set<string>();
  const out: string[] = [];
  parsed.forEach((v, i) => {
    if (typeof v !== "string") {
      throw new Error(
        `Invalid environments input: element [${i}] must be a string, got ${typeof v} (${JSON.stringify(v)})`,
      );
    }
    if (v === "") {
      throw new Error(
        `Invalid environments input: element [${i}] is an empty string`,
      );
    }
    if (!seen.has(v)) {
      seen.add(v);
      out.push(v);
    }
  });
  return out;
}

export function evaluateEnvironmentGate(args: {
  status: "active" | "inactive";
  envLabels: string[];
  inputLabelPatterns: string[];
}): SkipDecision {
  if (args.status === "inactive") {
    return {
      skip: true,
      reason: "status_inactive",
      detail: 'environment status is "inactive"',
    };
  }
  if (args.inputLabelPatterns.length === 0) {
    return { skip: false };
  }
  const unmatched: string[] = [];
  for (const pattern of args.inputLabelPatterns) {
    let re: RegExp;
    try {
      re = new RegExp(pattern);
    } catch (e) {
      throw new Error(
        `Invalid regex in labels input: ${JSON.stringify(pattern)} — ${
          e instanceof Error ? e.message : String(e)
        }`,
      );
    }
    if (!args.envLabels.some((l) => re.test(l))) {
      unmatched.push(pattern);
    }
  }
  if (unmatched.length > 0) {
    return {
      skip: true,
      reason: "labels_mismatch",
      detail: `env labels [${args.envLabels.join(", ")}] did not match required pattern(s): [${unmatched.join(", ")}]`,
    };
  }
  return { skip: false };
}

// ---------------------------------------------------------------------------
// Multi-env target selection
// ---------------------------------------------------------------------------

export interface FilteredEnv {
  env: string;
  reason: SkipReason;
  detail: string;
}

export interface TargetSelection {
  targets: string[];
  filtered: FilteredEnv[];
}

/**
 * Decide which env keys are update targets for this Action invocation.
 *
 * - If environmentsInput is non-empty, candidates = environmentsInput (every
 *   key must exist in settings.environments, otherwise throws).
 * - Otherwise, candidates = all keys of settings.environments.
 * - Each candidate runs through evaluateEnvironmentGate (status + labels).
 * - Surviving candidates are returned as `targets`; the rest as `filtered`.
 */
export function selectTargetEnvs(args: {
  settings: Settings;
  environmentsInput: string[];
  inputLabelPatterns: string[];
}): TargetSelection {
  const allKeys = Object.keys(args.settings.environments);
  let candidates: string[];

  if (args.environmentsInput.length > 0) {
    const missing = args.environmentsInput.filter(
      (env) => !(env in args.settings.environments),
    );
    if (missing.length > 0) {
      throw new Error(
        `Environments not found in settings.yml: ${missing.join(", ")}. Available: ${
          allKeys.join(", ") || "(none)"
        }`,
      );
    }
    candidates = args.environmentsInput;
  } else {
    candidates = allKeys;
  }

  const targets: string[] = [];
  const filtered: FilteredEnv[] = [];

  for (const env of candidates) {
    const cfg = args.settings.environments[env];
    const decision = evaluateEnvironmentGate({
      status: cfg.status,
      envLabels: cfg.labels,
      inputLabelPatterns: args.inputLabelPatterns,
    });
    if (decision.skip) {
      filtered.push({
        env,
        reason: decision.reason ?? "labels_mismatch",
        detail: decision.detail ?? "filtered",
      });
    } else {
      targets.push(env);
    }
  }

  return { targets, filtered };
}

// ---------------------------------------------------------------------------
// Workspace name <-> env reverse mapping
// ---------------------------------------------------------------------------

/**
 * Reverse the workspace-name pattern to extract the env key from a workspace
 * name. Returns null if the name doesn't match the pattern's expected shape.
 *
 * Example: pattern "{service}-{environment}", service "svc", name "svc-dev-001"
 *   → "dev-001"
 */
export function deriveEnvFromWorkspaceName(
  workspaceName: string,
  pattern: string,
  service: string,
): string | null {
  const patternWithService = pattern.replace(/\{service\}/g, service);
  const placeholder = "{environment}";
  const idx = patternWithService.indexOf(placeholder);
  if (idx < 0) return null;
  const prefix = patternWithService.slice(0, idx);
  const suffix = patternWithService.slice(idx + placeholder.length);
  if (!workspaceName.startsWith(prefix)) return null;
  if (suffix && !workspaceName.endsWith(suffix)) return null;
  const start = prefix.length;
  const end = workspaceName.length - suffix.length;
  if (end <= start) return null;
  return workspaceName.slice(start, end);
}

// ---------------------------------------------------------------------------
// Marker tag (used to find workspaces created by this Action for a service)
// ---------------------------------------------------------------------------

export function buildMarkerTag(service: string): string {
  return `firebase-platform-${service}`;
}

// ---------------------------------------------------------------------------
// Project propagation pre-run wait (chained-from-A only)
// ---------------------------------------------------------------------------

// repository_dispatch = Cloud Run Router 経由で Action A (project-bootstrap) の
// applied 直後に起動されたケース。A が作ったばかりの project / SA / IAM / billing
// が GCP 側で伝播しきる前に terraform run が走ると、run の最初の操作
// (google_project_service の有効化や run SA への WIF impersonation 認証) が
// project-not-ready / permission で落ちる race がある。chain 起動時だけ run 作成の
// 前に sleep を挟んで伝播を待つ。
//
// workflow_dispatch (手動 console 実行) は project 既存前提なので待たない。
// dispatch 先に GCP 作用が無い (= 作る run が 0 件) なら待っても無意味なので待たない。
export const PROPAGATION_WAIT_EVENT = "repository_dispatch";

/**
 * pre-run sleep の待機ミリ秒を決める純関数 (副作用なし → テスト可能)。
 *   - hasTargets が false (作る run 0 件) → 0
 *   - eventName が repository_dispatch 以外 (手動等) → 0
 *   - waitSeconds が 0 以下 / 非数 → 0
 * それ以外は waitSeconds * 1000 を返す。
 */
export function resolveProjectPropagationWaitMs(args: {
  eventName: string;
  waitSeconds: number;
  hasTargets: boolean;
}): number {
  if (!args.hasTargets) return 0;
  if (args.eventName !== PROPAGATION_WAIT_EVENT) return 0;
  if (!Number.isFinite(args.waitSeconds) || args.waitSeconds <= 0) return 0;
  return Math.floor(args.waitSeconds * 1000);
}
