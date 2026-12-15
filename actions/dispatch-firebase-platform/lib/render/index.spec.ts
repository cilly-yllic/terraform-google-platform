import { describe, it, expect } from "vitest";
import {
  renderTfvars,
  validateOutputDir,
  validateStatePrefix,
  defaultStateBucket,
  validateEnvKeyForPath,
  redactSource,
} from "./index.js";

describe("renderTfvars", () => {
  it("writes hcl values as-is and plain values as escaped strings, skipping env vars", () => {
    const out = renderTfvars([
      { key: "project_id", value: "svc-dev-001", category: "terraform", hcl: false, sensitive: false },
      { key: "firebase", value: "true", category: "terraform", hcl: true, sensitive: false },
      { key: "apps", value: '[{ "type" = "web" }]', category: "terraform", hcl: true, sensitive: false },
      { key: "odd", value: "a${b}%{c}", category: "terraform", hcl: false, sensitive: false },
      { key: "GOOGLE_PROJECT", value: "x", category: "env", hcl: false, sensitive: false },
    ]);
    expect(out).toBe(
      [
        'project_id = "svc-dev-001"',
        "firebase = true",
        'apps = [{ "type" = "web" }]',
        'odd = "a$${b}%%{c}"',
        "",
      ].join("\n"),
    );
  });

  it("rejects an invalid variable name", () => {
    expect(() =>
      renderTfvars([{ key: "a b", value: "1", category: "terraform", hcl: true, sensitive: false }]),
    ).toThrow(/variable name/);
  });
});

describe("render input validation", () => {
  it("accepts relative output dirs and rejects absolute or parent paths", () => {
    expect(validateOutputDir("out/render")).toBe("out/render");
    expect(() => validateOutputDir("/tmp/x")).toThrow();
    expect(() => validateOutputDir("../x")).toThrow();
    expect(() => validateOutputDir("")).toThrow();
  });

  it("accepts simple state prefixes", () => {
    expect(validateStatePrefix("firebase-platform")).toBe("firebase-platform");
    expect(validateStatePrefix("a/b")).toBe("a/b");
    expect(() => validateStatePrefix("a//b")).toThrow();
    expect(() => validateStatePrefix("/a")).toThrow();
  });

  it("derives the state bucket from the project id", () => {
    expect(defaultStateBucket("svc-dev-001")).toBe("svc-dev-001-tfstate");
  });
});

describe("validateEnvKeyForPath / redactSource", () => {
  it("allows simple env keys only", () => {
    expect(validateEnvKeyForPath("dev-001")).toBe("dev-001");
    expect(() => validateEnvKeyForPath("../x")).toThrow();
    expect(() => validateEnvKeyForPath("a/b")).toThrow();
    expect(() => validateEnvKeyForPath("Dev")).toThrow();
  });

  it("hides userinfo in a source URL", () => {
    expect(redactSource("git::https://u:tok@github.com/o/r.git//m?ref=v1")).toBe(
      "git::https://***@github.com/o/r.git//m?ref=v1",
    );
    expect(redactSource("git::https://github.com/o/r.git")).toBe("git::https://github.com/o/r.git");
  });
});
