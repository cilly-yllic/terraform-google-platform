import { describe, it, expect } from "vitest";
import {
  loadFirebasePlatform,
  buildTerraformVariables,
} from "./helpers.js";
import { usesCloudSqlMaintenanceWindow, usesCloudSqlPointInTimeRecovery } from "../lib/dispatch/index.js";

// ---------------------------------------------------------------------------
// 対象: lib/dispatch/index.ts の validateDataConnectEntry (data_connect[] の
// 必須 field / cloud_sql の必須 sub-field 検証)。
// ---------------------------------------------------------------------------

describe("E05-data-connect-missing-cloud-sql", () => {
  it("data_connect[].cloud_sql 欠落 → throws", async () => {
    const fp = await loadFirebasePlatform(
      "errors/E05-data-connect-missing-cloud-sql.yml",
      "prd-001",
    );
    expect(() => buildTerraformVariables("p", fp)).toThrow(
      /'cloud_sql' is required/,
    );
  });
});

// ---------------------------------------------------------------------------
// data_connect[].cloud_sql.maintenance_window の形と値の範囲
// ---------------------------------------------------------------------------

const withWindow = (maintenance_window: unknown, extra: Record<string, unknown> = {}) => ({
  data_connect: [
    {
      service_id: "main",
      cloud_sql: { instance_id: "shared-fdc", database: "main", maintenance_window, ...extra },
    },
  ],
});

describe("data_connect[].cloud_sql.maintenance_window", () => {
  it.each([
    [{ day: 7, hour: 19 }],
    [{ day: 1, hour: 0, update_track: "stable" }],
    [{ day: 6, hour: 23, update_track: "week5" }],
    [{ day: 3, hour: 4, update_track: null }],
    [null],
    [undefined],
  ])("accepts %j", (w) => {
    expect(() => buildTerraformVariables("p", withWindow(w))).not.toThrow();
  });

  it.each([
    [{ day: 0, hour: 1 }, /\.day must be an integer 1 \(Monday\) \.\. 7 \(Sunday\)/],
    [{ day: 8, hour: 1 }, /\.day must be an integer/],
    [{ day: 1.5, hour: 1 }, /\.day must be an integer/],
    [{ day: "6", hour: 1 }, /\.day must be an integer/],
    [{ hour: 1 }, /\.day must be an integer/],
    [{ day: 1, hour: 24 }, /\.hour must be an integer 0 \.\. 23/],
    [{ day: 1, hour: -1 }, /\.hour must be an integer/],
    [{ day: 1 }, /\.hour must be an integer/],
    [{ day: 1, hour: 1, update_track: "beta" }, /\.update_track must be one of canary, stable, week5/],
    [{ day: 1, hour: 1, weekday: 2 }, /has unknown key\(s\) "weekday"/],
    ["sun 4am", /must be an object \{ day, hour, update_track \}/],
    [[{ day: 1, hour: 1 }], /must be an object/],
  ])("rejects %j", (w, re) => {
    expect(() => buildTerraformVariables("p", withWindow(w))).toThrow(re);
  });

  it("names the entry in the error", () => {
    expect(() => buildTerraformVariables("p", withWindow({ day: 9, hour: 1 }))).toThrow(
      /data_connect\[0\]\.cloud_sql\.maintenance_window \(service_id="main"\)\.day/,
    );
  });
});

describe("usesCloudSqlMaintenanceWindow", () => {
  it("is true only when some entry sets maintenance_window", () => {
    expect(usesCloudSqlMaintenanceWindow(withWindow({ day: 7, hour: 19 }))).toBe(true);
    expect(usesCloudSqlMaintenanceWindow(withWindow(null))).toBe(false);
    expect(usesCloudSqlMaintenanceWindow(withWindow(undefined))).toBe(false);
    expect(usesCloudSqlMaintenanceWindow({})).toBe(false);
    expect(usesCloudSqlMaintenanceWindow({ data_connect: null })).toBe(false);
  });
});

describe("data_connect[].cloud_sql.point_in_time_recovery", () => {
  const withPitr = (point_in_time_recovery: unknown) => withWindow(undefined, { point_in_time_recovery });

  it.each([[true], [false], [null], [undefined]])("accepts %j", (v) => {
    expect(() => buildTerraformVariables("p", withPitr(v))).not.toThrow();
  });

  it.each([["true"], [1], [{ enabled: true }]])("rejects %j", (v) => {
    expect(() => buildTerraformVariables("p", withPitr(v))).toThrow(
      /data_connect\[0\]\.cloud_sql\.point_in_time_recovery \(service_id="main"\) must be true or false/,
    );
  });

  it("counts as used only when some entry sets true", () => {
    expect(usesCloudSqlPointInTimeRecovery(withPitr(true))).toBe(true);
    expect(usesCloudSqlPointInTimeRecovery(withPitr(false))).toBe(false);
    expect(usesCloudSqlPointInTimeRecovery({})).toBe(false);
  });
});
