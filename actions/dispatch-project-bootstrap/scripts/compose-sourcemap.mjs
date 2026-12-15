// ncc は入力の JavaScript の source map をつなげないので、build の最後に
// dist/index.js.map（bundle → .ts-build/*.js）と .ts-build/*.js.map（.js → .ts）を合成し、
// dist の map が元の TypeScript を指すようにする（各行の 0 列目の扱いは anchorLineStarts）。
//
// `node scripts/compose-sourcemap.mjs strip` は ncc の前に動かし、tsc が .ts-build/*.js の末尾に
// 付けた `//# sourceMappingURL=` を消す（bundle の途中に残らないように。.map のファイルは残す）。
import fs from "node:fs";
import path from "node:path";
import remapping from "@jridgewell/remapping";
import { decode, encode } from "@jridgewell/sourcemap-codec";

// ncc の map は、入力の .js の各行を 0 列目で指す。tsc の map は字下げの後ろから始まるので、
// そのままだと字下げのある行の対応が落ちる。各行の最初の対応を 0 列目にも置いてから合成する。
const anchorLineStarts = (rawMap) => {
  const map = JSON.parse(rawMap);
  const lines = decode(map.mappings).map((segments) =>
    segments.length > 0 && segments[0][0] > 0
      ? [[0, ...segments[0].slice(1)], ...segments]
      : segments,
  );
  map.mappings = encode(lines);
  return map;
};

if (process.argv[2] === "strip") {
  const walk = (dir) =>
    fs.readdirSync(dir, { withFileTypes: true }).flatMap((e) =>
      e.isDirectory() ? walk(path.join(dir, e.name)) : [path.join(dir, e.name)],
    );
  for (const file of walk(path.resolve(".ts-build")).filter((f) => f.endsWith(".js"))) {
    const text = fs.readFileSync(file, "utf8");
    fs.writeFileSync(file, text.replace(/\n\/\/# sourceMappingURL=[^\n]*\n?$/, "\n"));
  }
  process.exit(0);
}

const distDir = path.resolve("dist");
const mapPath = path.join(distDir, "index.js.map");
const buildDir = `${path.sep}.ts-build${path.sep}`;

const composed = remapping(fs.readFileSync(mapPath, "utf8"), (file) => {
  const abs = path.resolve(distDir, file);
  if (!abs.includes(buildDir)) return null;
  const inner = `${abs}.map`;
  if (!fs.existsSync(inner)) {
    throw new Error(`source map not found for ${file}: ${inner}`);
  }
  return anchorLineStarts(fs.readFileSync(inner, "utf8"));
});

const unresolved = composed.sources.filter((s) => s && s.includes(".ts-build/"));
if (unresolved.length > 0) {
  throw new Error(`sources still point to .ts-build: ${unresolved.join(", ")}`);
}
fs.writeFileSync(mapPath, composed.toString());

