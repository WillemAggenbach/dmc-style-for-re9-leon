"""Original (non-DMC5) rank art for the public build of the style mod.
Usage: python clean_assets.py <font_dir> <out_dir>
Writes letter_<R>_base.png (beveled metal-look letters) and word_<R>.png, both in Pirata One (
SIL OFL) and noise_src.png (procedural). Then run fx_assets.py <out_dir> <out_dir>/noise_src.png <out_dir> to colour
the letters and make the glow/flash/ring/spark/bar/noise sprites, exactly as for the personal DMC5 build.
No Capcom files are read or used."""
import os
import sys

import numpy as np
from PIL import Image, ImageDraw, ImageFont
from scipy import ndimage

font_dir, out = sys.argv[1], sys.argv[2]
os.makedirs(out, exist_ok=True)
LETTER_FONT = os.path.join(font_dir, "pirataone", "PirataOne-Regular.ttf")  # fraktur read A as U, S as G
WORD_FONT = os.path.join(font_dir, "pirataone", "PirataOne-Regular.ttf")
N = 512


def glyph_mask(text, size, canvas=(N, N), offset=(0, 0)):
    img = Image.new("L", canvas, 0)
    f = ImageFont.truetype(LETTER_FONT, size)
    d = ImageDraw.Draw(img)
    l, t, r, b = d.textbbox((0, 0), text, font=f)
    x = (canvas[0] - (r - l)) / 2 - l + offset[0]
    y = (canvas[1] - (b - t)) / 2 - t + offset[1]
    d.text((x, y), text, font=f, fill=255)
    return np.asarray(img).astype(np.float32) / 255


def shear(mask, k=-0.14, sx=1.3):
    """slant to the right like a rank letter mid-swing, and widen the condensed font by sx"""
    im = Image.fromarray((mask * 255).astype(np.uint8))
    a = 1 / sx
    im = im.transform(im.size, Image.AFFINE, (a, k, N / 2 * (1 - a) - k * N / 2, 0, 1, 0), resample=Image.BICUBIC)
    return np.asarray(im).astype(np.float32) / 255


def letter(rank):
    if rank in ("D", "C", "B", "A", "S"):
        m = glyph_mask(rank, 520)
    else:
        # big S with one or two smaller S's stacked to the lower right, as rank stacks usually read
        m = glyph_mask("S", 480, offset=(-70, -10))
        m = np.maximum(m, glyph_mask("S", 300, offset=(45, 60)))
        if rank == "SSS":
            m = np.maximum(m, glyph_mask("S", 210, offset=(100, 110)))
    return shear(m)


rng = np.random.default_rng(9)


def fractal_noise(shape, octaves=5):
    acc = np.zeros(shape, np.float32)
    amp, tot = 1.0, 0.0
    for o in range(octaves):
        s = 2 ** (o + 2)
        small = rng.random((s, s)).astype(np.float32)
        big = np.asarray(Image.fromarray((small * 255).astype(np.uint8)).resize(shape[::-1], Image.BICUBIC))
        acc += amp * big.astype(np.float32) / 255
        tot += amp
        amp *= 0.55
    return acc / tot


def beveled(mask, bevel=14, light=(-0.6, -0.8)):
    """grey metal look: bevelled edges lit from the top left, a brushed/stone surface, a dark outline"""
    inside = mask > 0.5
    d = ndimage.distance_transform_edt(inside)
    h = np.clip(d / bevel, 0, 1)
    h = h * h * (3 - 2 * h)
    gy, gx = np.gradient(ndimage.gaussian_filter(h, 1.2))
    nz = 0.12
    norm = np.sqrt(gx * gx + gy * gy + nz * nz)
    shade = (-(gx * light[0] + gy * light[1]) / norm) * 0.55 + 0.55
    surface = 0.78 + 0.22 * fractal_noise(mask.shape)
    streak = 0.92 + 0.08 * np.sin(np.linspace(0, 40, mask.shape[0]))[:, None]  # faint brushed bands
    lum = np.clip(shade * surface * streak, 0, 1)
    lum = np.where(h >= 0.999, np.clip(0.62 * surface * streak + 0.1, 0, 1), lum)  # flat face
    outline = ndimage.grey_dilation(mask, size=(9, 9)) * (1 - mask)
    rgb = np.repeat((lum * mask)[..., None], 3, axis=2)  # outline stays black
    alpha = np.clip(mask + outline, 0, 1)
    return np.dstack([rgb * 255, alpha * 255])


for r in ["D", "C", "B", "A", "S", "SS", "SSS"]:
    Image.fromarray(beveled(letter(r)).astype(np.uint8), "RGBA").save(os.path.join(out, f"letter_{r}_base.png"))

# words: gradient-filled, outlined, the S ranks larger and stacked
WORDS = {
    "D": ("Dismal", 64, "ice"), "C": ("Crazy", 70, "ice"), "B": ("Badass", 70, "cyan"),
    "A": ("Apocalyptic", 66, "cyan"), "S": ("Savage!", 96, "gold"), "SS": ("Sick\nSkills!!", 88, "gold"),
    "SSS": ("Smokin'\nSexy\nStyle!!", 80, "gold"),
}
GRAD = {"ice": ((235, 245, 255), (120, 150, 185)), "cyan": ((200, 250, 255), (20, 140, 200)),
        "gold": ((255, 245, 170), (215, 130, 10))}
for r, (text, size, g) in WORDS.items():
    f = ImageFont.truetype(WORD_FONT, size)
    tmp = ImageDraw.Draw(Image.new("L", (10, 10)))
    l, t, rr, b = tmp.multiline_textbbox((0, 0), text, font=f, spacing=-size // 5)
    w, h = rr - l + 40, b - t + 40
    mimg = Image.new("L", (w, h), 0)
    ImageDraw.Draw(mimg).multiline_text((20 - l, 20 - t), text, font=f, fill=255, spacing=-size // 5)
    m = np.asarray(mimg).astype(np.float32) / 255
    top, bot = np.array(GRAD[g][0], np.float32), np.array(GRAD[g][1], np.float32)
    ys = np.linspace(0, 1, h)[:, None, None]
    col = top * (1 - ys) + bot * ys
    col = np.broadcast_to(col, (h, w, 3)) * (0.85 + 0.15 * fractal_noise((h, w))[..., None])
    outline = np.clip(ndimage.grey_dilation(m, size=(7, 7)) - m, 0, 1)
    rgb = col * m[..., None]
    alpha = np.clip(m + outline, 0, 1)
    Image.fromarray(np.dstack([rgb, alpha * 255]).clip(0, 255).astype(np.uint8), "RGBA").save(os.path.join(out, f"word_{r}.png"))

# gauge shimmer noise (procedural, replaces DMC5's gaugenoise texture)
nz = fractal_noise((512, 512), 6)
nz = (nz - nz.min()) / (nz.max() - nz.min())
Image.fromarray((nz * 255).astype(np.uint8), "L").save(os.path.join(out, "noise_src.png"))
print("clean art written to", out)
