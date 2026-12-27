// Terraform Registry から本プラットフォームモジュール
// (`cilly-yllic/platform/google`) の最新版を解決する。
//
// 設計判断:
//   - GitHub Tags ではなく **Terraform Registry を直接 query**。registry に
//     publish 済 = Terraform が実際に download できる前提で「使える最新版」を
//     返したい。GitHub tag だと publish 前のタグまで拾ってしまう
//   - 未指定時のみ auto-resolve。`module_version` input が指定されている
//     場合はそれを尊重 (consumer 側で pin を強制できる)
//   - pre-release (`0.0.0-rcN`) の比較は SemVer 仕様に従う。`rc14` > `rc2`
//     を localeCompare の numeric mode で実現

const PLATFORM_MODULE_REGISTRY_URL =
  "https://registry.terraform.io/v1/modules/cilly-yllic/platform/google/versions";

const FETCH_TIMEOUT_MS = 15_000;

interface RegistryVersionsResponse {
  modules: Array<{
    versions: Array<{ version: string }>;
  }>;
}

export async function resolveModuleVersion(
  explicit: string | undefined,
  fetchFn: typeof fetch = fetch,
): Promise<string> {
  if (explicit && explicit.trim() !== "") {
    return explicit.trim();
  }
  const res = await fetchFn(PLATFORM_MODULE_REGISTRY_URL, {
    signal: AbortSignal.timeout(FETCH_TIMEOUT_MS),
  });
  if (!res.ok) {
    throw new Error(
      `Failed to fetch platform module versions from Terraform Registry (${res.status}). ` +
        `Set the 'module_version' input explicitly to bypass this lookup.`,
    );
  }
  const data = (await res.json()) as RegistryVersionsResponse;
  const versions = data.modules?.[0]?.versions?.map((v) => v.version) ?? [];
  if (versions.length === 0) {
    throw new Error(
      "No platform module versions found on Terraform Registry. " +
        "Set the 'module_version' input explicitly to bypass this lookup.",
    );
  }
  return pickLatestSemver(versions);
}

export function pickLatestSemver(versions: string[]): string {
  return [...versions].sort((a, b) => compareSemver(b, a))[0];
}

/**
 * SemVer compare. Returns negative/zero/positive like a-b.
 *
 * Rules covered:
 *   - main version は segment ごとに数値比較 (`1.10.0 > 1.2.0`)
 *   - pre-release **無し** > pre-release あり (`1.0.0 > 1.0.0-rc1`)
 *   - 両方 pre-release のときは dot 区切りで identifier 比較:
 *       - 両 identifier が数値なら数値比較
 *       - 片方だけ数値なら数値側が小さい (SemVer の正式仕様)
 *       - 両方 alphanumeric なら localeCompare(numeric:true) で
 *         `rc14 > rc2` のような自然な順序にする (厳密 SemVer は文字列
 *         比較で `rc14 < rc2` だが、本プロジェクトの tag 慣習に合わせる)
 */
export function compareSemver(a: string, b: string): number {
  const aClean = a.replace(/^v/, "");
  const bClean = b.replace(/^v/, "");
  const [aMain, aPre = ""] = aClean.split("-", 2);
  const [bMain, bPre = ""] = bClean.split("-", 2);

  const mainCmp = compareNumericSegments(aMain, bMain);
  if (mainCmp !== 0) return mainCmp;

  if (!aPre && bPre) return 1;
  if (aPre && !bPre) return -1;
  if (!aPre && !bPre) return 0;

  return compareDotIdentifiers(aPre, bPre);
}

function compareNumericSegments(a: string, b: string): number {
  const ap = a.split(".").map((n) => parseInt(n, 10) || 0);
  const bp = b.split(".").map((n) => parseInt(n, 10) || 0);
  const max = Math.max(ap.length, bp.length);
  for (let i = 0; i < max; i++) {
    const d = (ap[i] ?? 0) - (bp[i] ?? 0);
    if (d !== 0) return d;
  }
  return 0;
}

function compareDotIdentifiers(a: string, b: string): number {
  const ap = a.split(".");
  const bp = b.split(".");
  const max = Math.max(ap.length, bp.length);
  for (let i = 0; i < max; i++) {
    if (ap[i] === undefined) return -1;
    if (bp[i] === undefined) return 1;
    const aNum = /^\d+$/.test(ap[i]);
    const bNum = /^\d+$/.test(bp[i]);
    if (aNum && bNum) {
      const d = parseInt(ap[i], 10) - parseInt(bp[i], 10);
      if (d !== 0) return d;
    } else if (aNum !== bNum) {
      return aNum ? -1 : 1;
    } else {
      const d = ap[i].localeCompare(bp[i], undefined, { numeric: true });
      if (d !== 0) return d;
    }
  }
  return 0;
}

// この Action が生成する root module (lib/templates) が要求する module の最低版。
// v2.1.0 で iam_bindings、v2.2.0 で monitoring を常に module に渡すようになった (それより前の module は
// "Unsupported argument" で失敗する)。
export const MIN_TEMPLATE_MODULE_VERSION = "2.2.0";

// data_connect[].cloud_sql.maintenance_window を扱う module の最低版。これより前の module は
// エラーにせず捨てる (時間帯が入らないまま apply が成功する) ので、使うときだけ求める。
export const MIN_MAINTENANCE_WINDOW_MODULE_VERSION = "2.3.0";

// data_connect[].cloud_sql.point_in_time_recovery を扱う module の最低版 (理由は上と同じ)。
export const MIN_POINT_IN_TIME_RECOVERY_MODULE_VERSION = "2.7.0";

/**
 * env の設定に合わせた module の版の制約 (root module の version に書く)。古い module が黙って捨てる項目を使う env では、
 * その項目の最低版より前しか許さないと分かる制約 (自動で解決した厳密な版を含む) を止め、制約に下限 (例 `>= 2.3.0`) を足す
 * (`~> 2.0` などの範囲でも古い版が選ばれない。満たせなければ terraform init が止まり、黙って捨てない)。
 */
export function moduleVersionForSettings(
  resolved: string,
  usesMaintenanceWindow: boolean,
  usesPointInTimeRecovery = false,
): string {
  // 両方を使うなら、新しい方の最低版だけを見れば足りる
  const required = usesPointInTimeRecovery
    ? { min: MIN_POINT_IN_TIME_RECOVERY_MODULE_VERSION, key: "point_in_time_recovery" }
    : usesMaintenanceWindow
      ? { min: MIN_MAINTENANCE_WINDOW_MODULE_VERSION, key: "maintenance_window" }
      : null;
  if (!required) return resolved;
  assertModuleVersionSupportsTemplate(
    resolved,
    required.min,
    `data_connect[].cloud_sql.${required.key} is set, and older modules drop it without an error`,
  );
  // 厳密な版 (自動で解決した版・`2.3.0`・`=2.3.0-rc.1`) は上の確かめで足りる。下限を足すと pre-release を満たせなくなる。
  // pre-release は既存の確かめと同じく本体の版で比べる (2.3.0-rc.N は 2.3.0 の項目を入れた後の版として通す)。
  // `<= 2.3.0, != 2.3.0` のように節を合わせると 2.3.0 以上を許さない制約は止められないが、足した下限で
  // terraform init が満たせず止まる (黙って捨てることはない) ので、ここでは見ない。
  if (/^=?\s*v?\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?$/.test(resolved.trim())) return resolved;
  return `${resolved}, >= ${required.min}`;
}

const mainVersion = (v: string): string => v.replace(/^v/, "").split("-", 2)[0];

const padVersion = (segs: number[]): string =>
  [0, 1, 2].map((i) => segs[i] ?? 0).join(".");

/**
 * 明示された module_version の制約が、MIN_TEMPLATE_MODULE_VERSION 以上を
 * 一切許さないと明確に分かる場合に throw する (run を作る前に説明つきで止める)。
 * 判定できるもの: 厳密な版 (`2.0.3` / `=2.0.3` / `2` / `2.0`。足りない桁は 0)、`~> X.Y.Z` (X.Y.* に限る)、
 * `~> X.Y` (X.* に限る)、`< V` / `<= V`。それ以外 (`>=` など) は判定しない。
 * pre-release は本体の版で比べる (`2.1.0-rc.1` は 2.1.0 として通す)。
 */
export function assertModuleVersionSupportsTemplate(
  constraint: string,
  min: string = MIN_TEMPLATE_MODULE_VERSION,
  reason = `it passes iam_bindings and monitoring, which older modules reject as "Unsupported argument"`,
): void {
  const tooOld = (part: string): boolean => {
    const m = part.trim().match(/^(=|~>|<=|<|>=|>|!=)?\s*v?(\d+(?:\.\d+){0,2}(?:-[0-9A-Za-z.-]+)?)$/);
    if (!m) return false;
    const op = m[1] ?? "=";
    const ver = m[2];
    const segs = mainVersion(ver).split(".").map((n) => parseInt(n, 10));
    switch (op) {
      case "=":
        // terraform は足りない桁を 0 とみなす ("2" / "2.0" は 2.0.0 に固定)。
        return compareSemver(padVersion(segs), min) < 0;
      case "~>": {
        // ~> X.Y.Z → < X.(Y+1).0 / ~> X.Y → < (X+1).0.0 / ~> X → 判定しない
        if (segs.length === 3) {
          return compareSemver(`${segs[0]}.${segs[1] + 1}.0`, min) <= 0;
        }
        if (segs.length === 2) {
          return compareSemver(`${segs[0] + 1}.0.0`, min) <= 0;
        }
        return false;
      }
      case "<":
        return compareSemver(mainVersion(ver), min) <= 0;
      case "<=":
        return compareSemver(mainVersion(ver), min) < 0;
      default:
        return false;
    }
  };
  if (constraint.split(",").some(tooOld)) {
    throw new Error(
      `module_version "${constraint}" only allows module versions older than ${min}, but this Action's root module requires ${min} or later ` +
        `(${reason}). ` +
        `Use e.g. "~> ${min.split(".").slice(0, 2).join(".")}" (or "~> 2.0"), or pin the Action to a release that matches the module. ` +
        `See docs/firebase-project-platform/upgrade-guide.md (v${min}).`,
    );
  }
}
