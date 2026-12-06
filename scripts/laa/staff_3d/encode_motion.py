#!/usr/bin/env python3
"""Encode each kept raw BGRA (premultiplied) re-framed clip so it passes asset-bar --kind loop.

Same encoder as scripts/laa/staff_3d/matte_loop.py (hevc_videotoolbox, hvc1, bgra), plus I-frames
forced on the first and last frame so the loop seam is coded at the same quality on both ends.
Tries quality settings from matte_loop.py's (q:v 62, alpha_quality 0.9) downward and keeps the
first encode that asset-bar passes.
usage: encode.py <outDir> [names]
"""
import glob, json, os, subprocess, sys

OUT = sys.argv[1]
ONLY = set(sys.argv[2].split(",")) if len(sys.argv) > 2 else None
BAR = "/Users/laa/dev/laa-brand-system/tools/asset-bar/asset-bar"
N, FRAMES = 512, 95
COMBOS = [(62, 0.9), (58, 0.9), (62, 0.75), (56, 0.8), (58, 0.7), (54, 0.75), (52, 0.7), (50, 0.65), (48, 0.6), (46, 0.6), (44, 0.55)]

report = {}
for raw in sorted(glob.glob(f"{OUT}/*/*.bgra")):
    base = os.path.basename(raw)[:-5]  # <id>-<clip>
    if ONLY and base.rsplit("-", 1)[0] not in ONLY:
        continue
    mov = raw[:-5] + "-512.mov"
    frames = os.path.getsize(raw) // (N * N * 4)
    chosen = None
    for q, aq in COMBOS:
        subprocess.run(["ffmpeg", "-nostdin", "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "bgra", "-s", f"{N}x{N}",
                        "-framerate", "24", "-i", raw, "-c:v", "hevc_videotoolbox", "-alpha_quality", str(aq), "-q:v", str(q),
                        "-force_key_frames", f"expr:eq(n,0)+eq(n,{frames - 1})", "-tag:v", "hvc1", "-pix_fmt", "bgra", mov],
                       check=True, stdin=subprocess.DEVNULL)
        js = raw[:-5] + ".bar.json"
        r = subprocess.run([BAR, "check", mov, "--kind", "loop", "--json", js], capture_output=True, text=True, stdin=subprocess.DEVNULL)
        data = json.load(open(js))
        item = data[0] if isinstance(data, list) else data
        ok = r.returncode == 0
        kb = os.path.getsize(mov) / 1024
        print(f"{base}: q={q} aq={aq} {kb:.0f}KB pass={ok}", flush=True)
        if ok:
            chosen = {"q": q, "alpha_quality": aq, "kb": round(kb, 1)}
            break
    report[base] = chosen
    if chosen:
        os.remove(raw)
json.dump(report, open(f"{OUT}/encode.json", "w"), indent=2)
print(json.dumps(report, indent=2))
sys.exit(0 if all(report.values()) else 1)
