import { cpSync, readFileSync, rmSync, writeFileSync } from "node:fs";

const file = (name) => new URL(name, import.meta.url);
rmSync(file("dist"), { recursive: true, force: true });
cpSync(file("public"), file("dist"), { recursive: true });
for (const image of ["icon.png", "reader-light.png", "reader-dark.png", "social.png"]) {
  cpSync(file("../docs/images/" + image), file("dist/" + image));
}

// The bars of the waveform, measured once from the uncompressed recording.
const bars = JSON.parse(readFileSync(file("peaks.json"), "utf8"))
  .map((radius, i) => `M${i * 4 + 2} ${16 - radius}v${2 * radius}`).join("");
const version = /<key>CFBundleShortVersionString<\/key>\s*<string>([\d.]+)</
  .exec(readFileSync(file("../native/Info.plist"), "utf8"))[1];
const index = file("dist/index.html");
writeFileSync(index, readFileSync(index, "utf8").replace("{{peaks}}", bars).replace("{{version}}", version));
if (!readFileSync(file("dist/changelog/index.html"), "utf8").includes(`id="v${version}"`))
  throw Error("The changelog has no entry for " + version);
console.log("Built Spokn in website/dist");
