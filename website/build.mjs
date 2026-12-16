import { cpSync, readFileSync, rmSync, writeFileSync } from "node:fs";

const file = (name) => new URL(name, import.meta.url);
rmSync(file("dist"), { recursive: true, force: true });
cpSync(file("public"), file("dist"), { recursive: true });
for (const image of ["icon.png", "reader-light.png", "reader-dark.png"]) {
  cpSync(file("../docs/images/" + image), file("dist/" + image));
}

// Extract a fixed set of peaks from the mono, 16-bit PCM recording.
const pcm = readFileSync(file("dist/alba.wav"));
if (pcm.toString("ascii", 36, 40) !== "data" || pcm.readUInt16LE(22) !== 1 ||
    pcm.readUInt16LE(34) !== 16 || pcm.readUInt32LE(24) !== 24000)
  throw Error("Expected mono 24 kHz, 16-bit WAV with a 44-byte header");
const count = 168;
const peaks = Array(count).fill(0);
for (let i = 44; i < pcm.length; i += 2) {
  const bar = Math.floor((i - 44) / (pcm.length - 44) * count);
  peaks[bar] = Math.max(peaks[bar], Math.abs(pcm.readInt16LE(i)));
}
const bars = peaks.map((peak, i) => {
  const radius = Math.max(1, Math.round(14 * Math.sqrt(peak / 32768)));
  return `M${i * 4 + 2} ${16 - radius}v${2 * radius}`;
}).join("");
const index = file("dist/index.html");
writeFileSync(index, readFileSync(index, "utf8").replace("{{peaks}}", bars));
console.log("Built Spokn in website/dist");
