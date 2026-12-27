import { describe, it, expect } from "vitest";
import {
  compareSemver,
  pickLatestSemver,
  resolveModuleVersion,
  assertModuleVersionSupportsTemplate,
  MIN_MAINTENANCE_WINDOW_MODULE_VERSION,
  moduleVersionForSettings,
} from "./index.js";

describe("compareSemver", () => {
  it("compares main version numerically per segment", () => {
    expect(compareSemver("1.10.0", "1.2.0")).toBeGreaterThan(0);
    expect(compareSemver("2.0.0", "1.99.0")).toBeGreaterThan(0);
    expect(compareSemver("1.0.0", "1.0.0")).toBe(0);
  });

  it("treats no-pre-release as greater than pre-release", () => {
    expect(compareSemver("1.0.0", "1.0.0-rc1")).toBeGreaterThan(0);
    expect(compareSemver("1.0.0-rc1", "1.0.0")).toBeLessThan(0);
  });

  it("orders rcN pre-releases naturally", () => {
    expect(compareSemver("0.0.0-rc14", "0.0.0-rc2")).toBeGreaterThan(0);
    expect(compareSemver("0.0.0-rc2", "0.0.0-rc14")).toBeLessThan(0);
    expect(compareSemver("0.0.0-rc15", "0.0.0-rc14")).toBeGreaterThan(0);
  });

  it("strips leading v", () => {
    expect(compareSemver("v1.0.0", "1.0.0")).toBe(0);
    expect(compareSemver("v0.0.0-rc15", "0.0.0-rc14")).toBeGreaterThan(0);
  });

  it("handles pure numeric identifiers per SemVer (lower than alphanumeric)", () => {
    expect(compareSemver("1.0.0-1", "1.0.0-alpha")).toBeLessThan(0);
  });
});

describe("pickLatestSemver", () => {
  it("returns latest from rc-only list", () => {
    const versions = [
      "0.0.0-rc1",
      "0.0.0-rc10",
      "0.0.0-rc11",
      "0.0.0-rc2",
      "0.0.0-rc9",
    ];
    expect(pickLatestSemver(versions)).toBe("0.0.0-rc11");
  });

  it("prefers stable over pre-release when both exist", () => {
    const versions = ["1.0.0-rc1", "1.0.0", "0.9.0"];
    expect(pickLatestSemver(versions)).toBe("1.0.0");
  });
});

describe("resolveModuleVersion", () => {
  it("returns explicit value when provided", async () => {
    const fakeFetch = async () => {
      throw new Error("fetch must not be called when explicit is provided");
    };
    const v = await resolveModuleVersion("0.0.0-rc7", fakeFetch as never);
    expect(v).toBe("0.0.0-rc7");
  });

  it("trims explicit value", async () => {
    const fakeFetch = async () => {
      throw new Error("fetch must not be called");
    };
    const v = await resolveModuleVersion("  0.0.0-rc7  ", fakeFetch as never);
    expect(v).toBe("0.0.0-rc7");
  });

  it("auto-resolves from registry when explicit is empty", async () => {
    const fakeFetch = (async () =>
      new Response(
        JSON.stringify({
          modules: [
            {
              versions: [
                { version: "0.0.0-rc14" },
                { version: "0.0.0-rc2" },
                { version: "0.0.0-rc15" },
              ],
            },
          ],
        }),
        { status: 200 },
      )) as typeof fetch;
    const v = await resolveModuleVersion("", fakeFetch);
    expect(v).toBe("0.0.0-rc15");
  });

  it("throws when registry returns non-OK", async () => {
    const fakeFetch = (async () =>
      new Response("oops", { status: 503 })) as typeof fetch;
    await expect(resolveModuleVersion(undefined, fakeFetch)).rejects.toThrow(
      /Terraform Registry/,
    );
  });

  it("throws when no versions are published", async () => {
    const fakeFetch = (async () =>
      new Response(JSON.stringify({ modules: [{ versions: [] }] }), {
        status: 200,
      })) as typeof fetch;
    await expect(resolveModuleVersion(undefined, fakeFetch)).rejects.toThrow(
      /No platform module versions/,
    );
  });
});

describe("assertModuleVersionSupportsTemplate", () => {
  it.each(["2", "2.0", "= 2.0", "=2", "2.0.3", "=2.0.3", "v2.0.0", "~> 2.0.3", "~> 1.4", ">= 2.0.0, < 2.1.0", "<= 2.0.9", "1.5.0", "2.1.0", "2.1", "~> 2.1.0", "< 2.2.0", "<= 2.1.9"])(
    "rejects %s (only allows versions older than 2.2.0)",
    (c) => {
      expect(() => assertModuleVersionSupportsTemplate(c)).toThrow(/requires 2\.2\.0 or later/);
    },
  );

  it.each(["~> 2.0", "~> 2.1", "~> 2.2", "2.2.0", "2.2.0-rc.1", "~> 2.2.0", ">= 2.0.0", "~> 2", "2.3.0", "< 3.0.0", "3", "2.2"])(
    "accepts %s",
    (c) => {
      expect(() => assertModuleVersionSupportsTemplate(c)).not.toThrow();
    },
  );
});

describe("assertModuleVersionSupportsTemplate (maintenance_window: 2.3.0)", () => {
  it.each(["2.2.0", "~> 2.2.0", "< 2.3.0", "2.2"])("rejects %s", (c) => {
    expect(() =>
      assertModuleVersionSupportsTemplate(c, MIN_MAINTENANCE_WINDOW_MODULE_VERSION, "maintenance_window is set"),
    ).toThrow(/requires 2\.3\.0 or later \(maintenance_window is set\)\. Use e\.g\. "~> 2\.3"/);
  });

  it.each(["~> 2.0", "~> 2.3", "2.3.0", "~> 2.3.0", ">= 2.0.0"])("accepts %s", (c) => {
    expect(() => assertModuleVersionSupportsTemplate(c, MIN_MAINTENANCE_WINDOW_MODULE_VERSION)).not.toThrow();
  });
});

describe("moduleVersionForSettings", () => {
  it("returns the version unchanged when maintenance_window is not used", () => {
    expect(moduleVersionForSettings("2.2.0", false)).toBe("2.2.0");
    expect(moduleVersionForSettings("~> 2.0", false)).toBe("~> 2.0");
  });

  it("rejects an auto-resolved or pinned exact version older than 2.3.0", () => {
    expect(() => moduleVersionForSettings("2.2.0", true)).toThrow(/requires 2\.3\.0 or later/);
    expect(() => moduleVersionForSettings("2.2.9-rc.1", true)).toThrow(/requires 2\.3\.0 or later/);
  });

  it("keeps an exact version of 2.3.0 or later (including pre-releases)", () => {
    expect(moduleVersionForSettings("2.3.0", true)).toBe("2.3.0");
    expect(moduleVersionForSettings("2.3.0-rc.1", true)).toBe("2.3.0-rc.1");
    expect(moduleVersionForSettings("=2.4.1", true)).toBe("=2.4.1");
  });

  it("adds a >= 2.3.0 floor to a range so 2.2.x is never selected", () => {
    expect(moduleVersionForSettings("~> 2.0", true)).toBe("~> 2.0, >= 2.3.0");
    expect(moduleVersionForSettings(">= 2.0.0", true)).toBe(">= 2.0.0, >= 2.3.0");
  });

  it("rejects a range that only allows versions older than 2.3.0", () => {
    expect(() => moduleVersionForSettings("~> 2.2.0", true)).toThrow(/requires 2\.3\.0 or later/);
  });

  it("requires 2.7.0 when point_in_time_recovery is used, even together with maintenance_window", () => {
    expect(() => moduleVersionForSettings("2.6.0", false, true)).toThrow(/requires 2\.7\.0 or later/);
    expect(() => moduleVersionForSettings("~> 2.6.0", true, true)).toThrow(/requires 2\.7\.0 or later/);
    expect(moduleVersionForSettings("2.7.0", true, true)).toBe("2.7.0");
    expect(moduleVersionForSettings("~> 2.0", true, true)).toBe("~> 2.0, >= 2.7.0");
  });
});
