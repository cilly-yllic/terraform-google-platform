import { describe, it, expect } from "vitest";
import { buildTemplateFiles } from "./index.js";

describe("buildTemplateFiles", () => {
  it("returns main.tf and versions.tf", () => {
    const files = buildTemplateFiles(undefined);
    expect(Object.keys(files).sort()).toEqual(["main.tf", "versions.tf"]);
  });

  it("references the firebase-project-platform module", () => {
    const { "main.tf": main } = buildTemplateFiles(undefined);
    expect(main).toContain(
      'source = "cilly-yllic/platform/google//modules/firebase-project-platform"',
    );
  });

  it("omits the version line when moduleVersion is undefined", () => {
    const { "main.tf": main } = buildTemplateFiles(undefined);
    expect(main).not.toMatch(/^\s*version\s*=/m);
  });

  it("pins the module version when moduleVersion is provided", () => {
    const { "main.tf": main } = buildTemplateFiles("1.2.3");
    expect(main).toMatch(/^\s*version = "1\.2\.3"$/m);
  });

  it("supports version range constraints", () => {
    const { "main.tf": main } = buildTemplateFiles("~> 1.0");
    expect(main).toMatch(/^\s*version = "~> 1\.0"$/m);
  });

  it("declares the google and google-beta providers in versions.tf", () => {
    const { "versions.tf": versions } = buildTemplateFiles(undefined);
    expect(versions).toContain('source  = "hashicorp/google"');
    expect(versions).toContain('source  = "hashicorp/google-beta"');
  });

  it("declares all 23 firebase_platform feature variables (18 single + 5 list)", () => {
    const { "main.tf": main } = buildTemplateFiles(undefined);
    const features = [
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
      // list features (multi-instance)
      "apps",
      "hosting",
      "app_hosting",
      "firestore",
      "data_connect",
    ];
    for (const k of features) {
      expect(main, `should declare variable ${k}`).toContain(
        `variable "${k}"`,
      );
    }
  });

  it("imports an existing Identity Platform config only when authentication.import_existing is true", () => {
    const { "main.tf": main } = buildTemplateFiles(undefined);
    expect(main).toContain(
      "auth_import_existing   = try(tobool(var.authentication.import_existing), false)",
    );
    expect(main.match(/^import \{$/gm)).toHaveLength(2);
    // JS template literal の \${...} エスケープ漏れで project_id が展開されないこと
    expect(main).toContain('id = "projects/${var.project_id}/config"');
  });

  it("switches the import target by authentication.blocking_functions.managed_by", () => {
    const { "main.tf": main } = buildTemplateFiles(undefined);
    expect(main).toContain(
      'auth_bf_deploy_managed = try(var.authentication.blocking_functions.managed_by, null) == "deploy"',
    );
    expect(main).toContain(
      "for_each = local.auth_import_existing && !local.auth_bf_deploy_managed ?",
    );
    expect(main).toContain(
      "to = module.firebase_platform.module.auth[0].google_identity_platform_config.this\n",
    );
    expect(main).toContain(
      "for_each = local.auth_import_existing && local.auth_bf_deploy_managed ?",
    );
    expect(main).toContain(
      "to = module.firebase_platform.module.auth_deploy_managed[0].google_identity_platform_config.this",
    );
  });

  it("declares AND forwards non-feature passthrough variables (incl. app_hosting_compute_sa)", () => {
    const { "main.tf": main } = buildTemplateFiles(undefined);
    // PASSTHROUGH_KEYS (dispatch/index.ts) に対応する root 変数。宣言だけでなく
    // module ブロックへの受け渡しまで無いと、tfvars に値があっても TFC が
    // "Value for undeclared variable" 警告を出して値を無視する。
    const passthrough = [
      "additional_apis",
      "users",
      "ci_service_account",
      "service_accounts",
      "app_hosting_compute_sa",
      "default_compute_sa",
      "iam_bindings",
      "monitoring",
    ];
    for (const k of passthrough) {
      expect(main, `should declare variable ${k}`).toContain(
        `variable "${k}"`,
      );
      // alignment 用の連続 space を許容するため regex で照合
      expect(main, `should forward ${k} to the module`).toMatch(
        new RegExp(`${k}\\s*=\\s*var\\.${k}\\b`),
      );
    }
  });
});

describe("buildTemplateFiles options (runner=github-actions)", () => {
  const src =
    "git::https://github.com/example/terraform-google-platform.git//modules/firebase-project-platform?ref=v9.9.9";

  it("replaces the module source and drops the version line", () => {
    const { "main.tf": main } = buildTemplateFiles("1.2.3", { moduleSource: src });
    expect(main).toContain(`source = ${JSON.stringify(src)}`);
    expect(main).not.toContain("cilly-yllic/platform/google");
    expect(main).not.toMatch(/^\s*version\s*=/m);
  });

  it("rejects a module source with quotes or newlines", () => {
    expect(() => buildTemplateFiles(undefined, { moduleSource: 'a"b' })).toThrow(/module_source/);
    expect(() => buildTemplateFiles(undefined, { moduleSource: "a\nb" })).toThrow(/module_source/);
    expect(() => buildTemplateFiles(undefined, { moduleSource: "git::x?ref=${v}" })).toThrow(/module_source/);
  });

  it("inserts $-sequences in the source literally", () => {
    const { "main.tf": main } = buildTemplateFiles(undefined, { moduleSource: "git::x?ref=a$&b$'c" });
    expect(main).toContain('source = "git::x?ref=a$&b$\'c"');
  });

  it("adds an empty gcs backend block only when asked", () => {
    expect(buildTemplateFiles(undefined)["versions.tf"]).not.toContain("backend");
    expect(buildTemplateFiles(undefined, { gcsBackend: true })["versions.tf"]).toMatch(
      /^  backend "gcs" \{\}$/m,
    );
  });
});
