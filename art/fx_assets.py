"""Effect sprites for the DMC style HUD (run with the asrv venv: Pillow, SciPy, NumPy).
Usage: python fx_assets.py <img_dir> <dmc_noise_png> <out_dir>
  letter_<R>.png  recoloured: the rendered letters came out muted (grey D/C, dark teal B/A, olive S ranks) because
                  DMC5's own albedo is grey stone and its colour comes from emissive + bloom. Each letter is
                  gradient-mapped from its luminance onto a DMC5-like ramp (ice blue D/C, cyan B/A, gold S-SSS).
  glow_<R>.png    soft halo of the letter in the rank's glow colour, on a 1.5x canvas (drawn additively)
  flash_<R>.png   white silhouette for the rank-up flash
  ring.png, spark.png, bar.png, noise.png  shockwave ring, soft particle, spectrum bar, gauge shimmer (DMC5 noise)
The original renders are kept as letter_<R>_base.png so this can be re-run."""
import os
import shutil
import sys

import numpy as np
from PIL import Image
from scipy import ndimage

img_dir, noise_src, out = sys.argv[1], sys.argv[2], sys.argv[3]
os.makedirs(out, exist_ok=True)
RANKS = ["D", "C", "B", "A", "S", "SS", "SSS"]
# luminance ramp stops (position, rgb), and the glow colour
RAMP = {
    "D": [(0, (14, 20, 34)), (0.45, (92, 132, 178)), (0.8, (196, 226, 255)), (1, (255, 255, 255))],
    "C": [(0, (12, 22, 40)), (0.45, (98, 150, 210)), (0.8, (204, 234, 255)), (1, (255, 255, 255))],
    "B": [(0, (0, 30, 48)), (0.45, (20, 170, 230)), (0.8, (170, 245, 255)), (1, (255, 255, 255))],
    "A": [(0, (0, 32, 56)), (0.45, (10, 185, 255)), (0.8, (175, 248, 255)), (1, (255, 255, 255))],
    "S": [(0, (54, 24, 0)), (0.45, (240, 165, 20)), (0.8, (255, 236, 150)), (1, (255, 255, 240))],
    "SS": [(0, (60, 20, 0)), (0.45, (250, 150, 15)), (0.8, (255, 228, 135)), (1, (255, 255, 235))],
    "SSS": [(0, (66, 12, 0)), (0.45, (255, 125, 10)), (0.8, (255, 220, 120)), (1, (255, 255, 230))],
}
GLOW = {"D": (120, 170, 255), "C": (120, 180, 255), "B": (40, 200, 255), "A": (30, 210, 255),
        "S": (255, 180, 40), "SS": (255, 150, 30), "SSS": (255, 110, 20)}


def ramp(lum, stops):
    out = np.zeros(lum.shape + (3,), np.float32)
    pos = np.array([p for p, _ in stops], np.float32)
    cols = np.array([c for _, c in stops], np.float32)
    for ch in range(3):
        out[..., ch] = np.interp(lum, pos, cols[:, ch])
    return out


def save(a, name):
    Image.fromarray(np.clip(a, 0, 255).astype(np.uint8), "RGBA").save(os.path.join(out, name))


for r in RANKS:
    base = os.path.join(img_dir, f"letter_{r}_base.png")
    if not os.path.exists(base):
        shutil.copy(os.path.join(img_dir, f"letter_{r}.png"), base)
    im = np.asarray(Image.open(base).convert("RGBA")).astype(np.float32)
    rgb, alpha = im[..., :3] / 255, im[..., 3] / 255
    lum = rgb @ np.array([0.299, 0.587, 0.114], np.float32)
    inside = alpha > 0.5
    lo, hi = np.percentile(lum[inside], 2), np.percentile(lum[inside], 99.5)
    lum = np.clip((lum - lo) / max(1e-3, hi - lo), 0, 1) ** 1.25  # >1 keeps the midtones coloured
    col = ramp(lum, RAMP[r])
    save(np.dstack([col, alpha * 255]), f"letter_{r}.png")

    # glow: dilated + blurred alpha on a 1.5x canvas
    h, w = alpha.shape
    big = np.zeros((int(h * 1.5), int(w * 1.5)), np.float32)
    oy, ox = (big.shape[0] - h) // 2, (big.shape[1] - w) // 2
    big[oy:oy + h, ox:ox + w] = alpha
    g = ndimage.gaussian_filter(ndimage.grey_dilation(big, size=(9, 9)), sigma=w * 0.045)
    g = g / max(1e-6, g.max())
    gc = np.zeros(big.shape + (4,), np.float32)
    gc[..., :3] = GLOW[r]
    gc[..., 3] = np.clip(g ** 0.8, 0, 1) * 255
    save(gc, f"glow_{r}.png")

    fl = np.zeros(alpha.shape + (4,), np.float32)
    fl[..., :3] = 255
    fl[..., 3] = alpha * 255
    save(fl, f"flash_{r}.png")

# shockwave ring
n = 256
y, x = np.mgrid[0:n, 0:n] - (n - 1) / 2
d = np.sqrt(x * x + y * y) / (n / 2)
ring = np.exp(-((d - 0.82) / 0.06) ** 2) * (d < 1)
save(np.dstack([np.full((n, n), 255.0)] * 3 + [ring * 255]), "ring.png")
# soft particle
n = 64
y, x = np.mgrid[0:n, 0:n] - (n - 1) / 2
d = np.sqrt(x * x + y * y) / (n / 2)
spark = np.clip(1 - d, 0, 1) ** 2.2
save(np.dstack([np.full((n, n), 255.0)] * 3 + [spark * 255]), "spark.png")
# spectrum bar: soft-edged vertical bar, brighter core
bw, bh = 16, 64
xx = np.abs(np.linspace(-1, 1, bw))[None, :].repeat(bh, 0)
yy = np.abs(np.linspace(-1, 1, bh))[:, None].repeat(bw, 1)
bar = np.clip(1 - xx ** 4, 0, 1) * np.clip(1 - yy ** 8, 0, 1)
save(np.dstack([np.full((bh, bw), 255.0)] * 3 + [bar * 255]), "bar.png")
# gauge shimmer: DMC5's gauge noise as white with luminance alpha
nz = np.asarray(Image.open(noise_src).convert("L")).astype(np.float32)
save(np.dstack([np.full(nz.shape, 255.0)] * 3 + [nz]), "noise.png")
print("fx assets written to", out)
