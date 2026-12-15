import type { VariableSpec } from "../tfc/index.js";

/**
 * runner=github-actions のとき、terraform の変数を `terraform.auto.tfvars` (HCL) の中身にする。
 * Terraform Cloud に送る変数 (buildTerraformVariables) と同じ値・同じ HCL の表現を使う
 * (hcl=true の値はそのまま、hcl=false の値は文字列として書く)。env の category (TFC の認証用) は書かない。
 */
export function renderTfvars(vars: VariableSpec[]): string {
  const lines: string[] = [];
  for (const v of vars) {
    if (v.category !== "terraform") continue;
    if (!/^[A-Za-z_][A-Za-z0-9_-]*$/.test(v.key)) {
      throw new Error(`Invalid terraform variable name: ${JSON.stringify(v.key)}`);
    }
    const value = v.hcl ? v.value : hclString(v.value);
    lines.push(`${v.key} = ${value}`);
  }
  return lines.join("\n") + "\n";
}

/** HCL の文字列 (テンプレートの `${` / `%{` を逃がす。toHclValue と同じ規則) */
function hclString(val: string): string {
  return JSON.stringify(val.replace(/\$\{/g, "$$$${").replace(/%\{/g, "%%{"));
}

export interface RenderedEnv {
  env: string;
  project_id: string;
  service_account: string;
  workload_identity_provider: string;
  labels: string[];
  /** 書き出したフォルダー (output_dir/<env>) */
  dir: string;
  /** gcs backend の bucket と prefix (init の -backend-config に渡す) */
  state_bucket: string;
  state_prefix: string;
}

/** state 用バケットの名前 (project-bootstrap の create_state_bucket の既定 `<project_id>-tfstate` と同じ) */
export function defaultStateBucket(projectId: string): string {
  return `${projectId}-tfstate`;
}

export function validateStatePrefix(prefix: string): string {
  const p = prefix.trim();
  if (!/^[A-Za-z0-9._-]+(\/[A-Za-z0-9._-]+)*$/.test(p)) {
    throw new Error(
      `state_prefix must be a path like "firebase-platform" (letters, digits, '.', '_', '-', separated by '/'), got ${JSON.stringify(prefix)}`,
    );
  }
  return p;
}

export function validateOutputDir(dir: string): string {
  const d = dir.trim();
  if (d === "" || d.startsWith("/") || d.split("/").some((s) => s === "..")) {
    throw new Error(`output_dir must be a relative path inside the workspace, got ${JSON.stringify(dir)}`);
  }
  return d;
}

/** env のキーは書き出し先のフォルダー名になるので、1 つの安全な名前だけを許す */
export function validateEnvKeyForPath(env: string): string {
  if (!/^[a-z0-9][a-z0-9-]{0,62}$/.test(env)) {
    throw new Error(
      `env key ${JSON.stringify(env)} cannot be used as a folder name (lowercase letters, digits and '-' only)`,
    );
  }
  return env;
}

/** module_source の userinfo (https://user:token@host) をログ用に伏せる */
export function redactSource(source: string): string {
  return source.replace(/(\/\/)[^/@\s]+@/, "$1***@");
}
