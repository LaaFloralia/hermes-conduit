// Builds assets/laa/Launch.xcassets for the parcel opening (Conduit/LAA/Launch/LAAParcelLaunch.swift):
//   assets/laa/launch/landmarks/*.svg   LAA's own landmark drawings, shared with the website's opening
//   LAAParcelKraft                      a seamless kraft tile made here from noise, in the `tan` token
// Landmarks are die-cut with the ivory keyline of LAAStaffRiseArt.sticker so that both sets match.
// Usage: SHARP=/path/to/node_modules/sharp/lib/index.js node scripts/laa/build-launch-art.mjs
import fs from "node:fs/promises";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
const sharp = (await import(pathToFileURL(process.env.SHARP).href)).default;
const root = fileURLToPath(new URL("../../", import.meta.url));
const out = path.join(root, "assets/laa/Launch.xcassets");
const info = { author: "xcode", version: 1 };
const write = async (name, file, data) => {
  const dir = path.join(out, `${name}.imageset`);
  await fs.mkdir(dir, { recursive: true });
  await fs.writeFile(path.join(dir, file), data);
  await fs.writeFile(path.join(dir, "Contents.json"), JSON.stringify({ images: [{ filename: file, idiom: "universal", scale: "3x" }], info }, null, 2) + "\n");
};
await fs.mkdir(out, { recursive: true });
await fs.writeFile(path.join(out, "Contents.json"), JSON.stringify({ info }, null, 2) + "\n");

const CELL = 324, KEY = 8, IVORY = [246, 242, 233];
for (const name of ["eiffel", "elizabeth-tower", "giza", "taj-mahal", "windmill", "colosseum"]) {
  const trimmed = await sharp(path.join(root, `assets/laa/launch/landmarks/${name}.svg`), { density: 216 }).ensureAlpha().trim({ threshold: 40 }).toBuffer();
  const inner = CELL - 2 * (KEY + 3);
  const { data, info: size } = await sharp(trimmed).resize(inner, inner, { fit: "inside" })
    .extend({ top: KEY + 3, bottom: KEY + 3, left: KEY + 3, right: KEY + 3, background: { r: 0, g: 0, b: 0, alpha: 0 } }).raw().toBuffer({ resolveWithObject: true });
  const { width: w, height: h } = size, rgba = Buffer.alloc(w * h * 4);
  const alpha = (x, y) => (x < 0 || y < 0 || x >= w || y >= h ? 0 : data[(y * w + x) * 4 + 3]);
  for (let y = 0; y < h; y += 1) for (let x = 0; x < w; x += 1) {
    let cut = 0;
    for (let dy = -KEY - 1; dy <= KEY + 1 && cut < 255; dy += 1) for (let dx = -KEY - 1; dx <= KEY + 1; dx += 1) {
      const reach = Math.min(1, Math.max(0, KEY + 0.5 - Math.hypot(dx, dy)));
      if (reach > 0) cut = Math.max(cut, reach * alpha(x + dx, y + dy));
    }
    const i = (y * w + x) * 4, a = data[i + 3] / 255;
    for (let c = 0; c < 3; c += 1) rgba[i + c] = Math.round(data[i + c] * a + IVORY[c] * (1 - a));
    rgba[i + 3] = Math.round(cut);
  }
  await write(`LAAParcel-${name}`, `${name}.png`, await sharp(rgba, { raw: { width: w, height: h, channels: 4 } }).png({ palette: true, quality: 95, effort: 10 }).toBuffer());
}

// Kraft: periodic value noise for the pulp, then short fibres and a few dark flecks, all wrapping.
const N = 768, tan = [0xb9, 0x9b, 0x7a];
let seed = 20261222;
const random = () => { seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0; return seed / 4294967296; };
const tone = new Float32Array(N * N);
for (const [cells, weight] of [[6, 2.2], [24, 2.0], [96, 3.0], [384, 5.5]]) {
  const grid = Float32Array.from({ length: cells * cells }, () => random() - 0.5), step = N / cells;
  for (let y = 0; y < N; y += 1) for (let x = 0; x < N; x += 1) {
    const gx = x / step, gy = y / step, x0 = Math.floor(gx), y0 = Math.floor(gy), s = (t) => t * t * (3 - 2 * t), u = s(gx - x0), v = s(gy - y0);
    const g = (i, j) => grid[(j % cells) * cells + (i % cells)];
    tone[y * N + x] += weight * ((g(x0, y0) * (1 - u) + g(x0 + 1, y0) * u) * (1 - v) + (g(x0, y0 + 1) * (1 - u) + g(x0 + 1, y0 + 1) * u) * v);
  }
}
const line = (length, amount) => {
  let x = random() * N, y = random() * N, angle = (random() - 0.5) * 1.5 + (random() < 0.25 ? Math.PI / 2 : 0);
  for (let i = 0; i < length; i += 1) { tone[(((y | 0) + N) % N) * N + (((x | 0) + N) % N)] += amount; x += Math.cos(angle); y += Math.sin(angle); angle += (random() - 0.5) * 0.12; }
};
for (let i = 0; i < 5200; i += 1) line(8 + random() * 34, (random() - 0.42) * 9);
for (let i = 0; i < 70; i += 1) line(2 + random() * 3, -34);
const kraft = Buffer.alloc(N * N * 3);
for (let i = 0; i < N * N; i += 1) for (let c = 0; c < 3; c += 1) kraft[i * 3 + c] = Math.max(0, Math.min(255, tan[c] + tone[i] * (c === 2 ? 0.9 : 1)));
await write("LAAParcelKraft", "kraft.jpg", await sharp(kraft, { raw: { width: N, height: N, channels: 3 } }).jpeg({ quality: 78, chromaSubsampling: "4:4:4" }).toBuffer());
console.log("ok");
