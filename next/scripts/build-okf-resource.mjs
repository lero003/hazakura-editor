// Run from the repository root using the existing frontend build dependencies.
import { build } from "vite";
import { readFile, writeFile } from "node:fs/promises";

const [output] = await build({
  configFile: false,
  publicDir: false,
  build: {
    target: "safari18", write: false, minify: true,
    lib: { entry: "next/scripts/okf-entry.ts", name: "HazakuraOKF", formats: ["iife"] },
  },
});
const code = output.output[0].code;
const target = "next/Resources/OKF.js";
if (process.argv.includes("--check")) {
  if (await readFile(target, "utf8") !== code) throw new Error("Regenerate " + target);
} else {
  await writeFile(target, code);
}
