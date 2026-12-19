"""Draw Komoriuta-Reader tvOS icon layers and top shelf banners."""
import math, random, sys, os
from PIL import Image, ImageDraw, ImageFilter, ImageFont

OUT = sys.argv[1]
os.makedirs(OUT, exist_ok=True)
SS = 3  # supersampling

FONT_JP = "/System/Library/Fonts/ヒラギノ角ゴシック W6.ttc"
FONT_JP_LIGHT = "/System/Library/Fonts/ヒラギノ角ゴシック W3.ttc"


def lerp(a, b, t):
    return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(len(a)))


def sky(w, h, moon_xy, seed=7, density=1400, avoid=()):
    """Opaque night sky: gradient, moon glow, stars."""
    W, H = w * SS, h * SS
    top, bottom = (10, 14, 46), (52, 40, 92)
    img = Image.new("RGB", (W, H))
    px = ImageDraw.Draw(img)
    for y in range(H):
        px.line([(0, y), (W, y)], fill=lerp(top, bottom, (y / H) ** 1.2))
    # soft glow around moon
    glow = Image.new("L", (W, H), 0)
    gd = ImageDraw.Draw(glow)
    mx, my = moon_xy[0] * W, moon_xy[1] * H
    r = min(W, H) * 0.55
    gd.ellipse([mx - r, my - r, mx + r, my + r], fill=70)
    glow = glow.filter(ImageFilter.GaussianBlur(r * 0.45))
    img = Image.composite(Image.new("RGB", (W, H), (120, 110, 170)), img, glow)
    # stars
    rnd = random.Random(seed)
    d = ImageDraw.Draw(img)
    n = int(w * h / density)
    sc = (min(w, h) / 240) ** 0.5
    def blocked(x, y):
        return any(a[0] * W < x < a[2] * W and a[1] * H < y < a[3] * H for a in avoid)
    for _ in range(n):
        x, y = rnd.random() * W, rnd.random() * H * 0.85
        if math.hypot(x - mx, y - my) < min(W, H) * 0.18 or blocked(x, y):
            continue
        s = rnd.choice([0.5, 0.7, 0.9, 0.9, 1.2, 1.7]) * SS * sc
        b = rnd.randint(150, 255)
        d.ellipse([x - s, y - s, x + s, y + s], fill=(b, b, min(255, b + 20)))
    # a few sparkle stars
    for _ in range(max(3, n // 25)):
        x, y = rnd.random() * W, rnd.random() * H * 0.7
        if math.hypot(x - mx, y - my) < min(W, H) * 0.2 or blocked(x, y):
            continue
        L = rnd.uniform(3, 6) * SS * sc
        c = (255, 246, 210)
        d.line([(x - L, y), (x + L, y)], fill=c, width=max(1, SS))
        d.line([(x, y - L), (x, y + L)], fill=c, width=max(1, SS))
    return img


def moon(w, h, moon_xy, radius):
    """Transparent layer with a crescent moon and halo."""
    W, H = w * SS, h * SS
    layer = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    mx, my = moon_xy[0] * W, moon_xy[1] * H
    r = radius * min(W, H)
    # halo
    halo = Image.new("L", (W, H), 0)
    ImageDraw.Draw(halo).ellipse([mx - r * 1.5, my - r * 1.5, mx + r * 1.5, my + r * 1.5], fill=55)
    halo = halo.filter(ImageFilter.GaussianBlur(r * 0.4))
    glow = Image.new("RGBA", (W, H), (255, 236, 170, 0))
    glow.putalpha(halo)
    layer.alpha_composite(glow)
    # crescent: full disc minus offset disc
    mask = Image.new("L", (W, H), 0)
    md = ImageDraw.Draw(mask)
    md.ellipse([mx - r, my - r, mx + r, my + r], fill=255)
    ox, oy = r * 0.45, -r * 0.28
    md.ellipse([mx - r + ox, my - r + oy, mx + r + ox, my + r + oy], fill=0)
    disc = Image.new("RGBA", (W, H), (250, 232, 168, 255))
    # subtle shading on the crescent
    shade = Image.new("L", (W, H), 0)
    ImageDraw.Draw(shade).ellipse([mx - r * 1.1, my - r * 0.2, mx + r * 0.4, my + r * 1.2], fill=60)
    shade = shade.filter(ImageFilter.GaussianBlur(r * 0.3))
    disc = Image.composite(Image.new("RGBA", (W, H), (226, 196, 120, 255)), disc, shade)
    layer.paste(disc, (0, 0), mask)
    return layer


def book(w, h, center, width):
    """Transparent layer with an open book and a soft shadow."""
    W, H = w * SS, h * SS
    layer = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    cx, cy = center[0] * W, center[1] * H
    bw = width * W / 2           # half width of the open book
    bh = bw * 0.62               # page height
    sag = bh * 0.12              # how much the spine dips

    def page(side):
        s = 1 if side > 0 else -1
        pts = []
        steps = 40
        # top edge: from spine outward, curving up
        for i in range(steps + 1):
            t = i / steps
            x = cx + s * bw * t
            y = cy - bh / 2 + sag - sag * 1.6 * math.sin(t * math.pi * 0.5) + sag * 0.6 * t * t
            pts.append((x, y))
        # bottom edge back to spine
        for i in range(steps, -1, -1):
            t = i / steps
            x = cx + s * bw * t
            y = cy + bh / 2 + sag - sag * 1.6 * math.sin(t * math.pi * 0.5) + sag * 0.6 * t * t
            pts.append((x, y))
        return pts

    # shadow
    sh = Image.new("L", (W, H), 0)
    ImageDraw.Draw(sh).ellipse([cx - bw * 1.05, cy + bh * 0.45, cx + bw * 1.05, cy + bh * 0.85], fill=150)
    sh = sh.filter(ImageFilter.GaussianBlur(bh * 0.12))
    shadow = Image.new("RGBA", (W, H), (5, 5, 20, 0))
    shadow.putalpha(sh)
    layer.alpha_composite(shadow)
    d = ImageDraw.Draw(layer)
    # cover peeking under the pages
    cover = [(x, y + bh * 0.06) for x, y in page(-1)] + [(x, y + bh * 0.06) for x, y in page(1)]
    d.polygon(page(-1), fill=(120, 60, 70, 255))
    for side in (-1, 1):
        pts = [(cx + (x - cx) * 1.04, y + bh * 0.05) for x, y in page(side)]
        d.polygon(pts, fill=(140, 62, 72, 255))
    for side, col in ((-1, (246, 238, 220, 255)), (1, (252, 246, 232, 255))):
        d.polygon(page(side), fill=col)
    # gutter shading
    g = Image.new("L", (W, H), 0)
    ImageDraw.Draw(g).rectangle([cx - bw * 0.08, cy - bh, cx + bw * 0.08, cy + bh], fill=90)
    g = g.filter(ImageFilter.GaussianBlur(bw * 0.05))
    pmask = Image.new("L", (W, H), 0)
    ImageDraw.Draw(pmask).polygon(page(-1), fill=255)
    ImageDraw.Draw(pmask).polygon(page(1), fill=255)
    from PIL import ImageChops
    g = ImageChops.multiply(g, pmask)
    layer = Image.composite(Image.new("RGBA", (W, H), (180, 160, 140, 255)), layer, g)
    d = ImageDraw.Draw(layer)
    # text lines
    lw = max(1, int(bh * 0.03))
    for side in (-1, 1):
        s = side
        for k in range(5):
            f = 0.22 + k * 0.13
            t0, t1 = 0.16, 0.84 if k < 4 else 0.55
            line = []
            for i in range(21):
                t = t0 + (t1 - t0) * i / 20
                x = cx + s * bw * t
                y = cy - bh / 2 + sag - sag * 1.6 * math.sin(t * math.pi * 0.5) + sag * 0.6 * t * t + bh * f
                line.append((x, y))
            d.line(line, fill=(170, 160, 150, 255), width=lw)
    # spine
    d.line([(cx, cy - bh / 2 + sag), (cx, cy + bh / 2 + sag)], fill=(190, 175, 160, 255), width=lw)
    return layer


def down(img, w, h):
    return img.resize((w, h), Image.LANCZOS)


def save_icon_layers(w, h, tag):
    moon_xy = (0.70, 0.32)
    back = sky(w, h, moon_xy)
    mid = moon(w, h, moon_xy, 0.20)
    front = book(w, h, (0.42, 0.66), 0.62)
    down(back, w, h).save(f"{OUT}/back_{tag}.png")
    down(mid, w, h).save(f"{OUT}/middle_{tag}.png")
    down(front, w, h).save(f"{OUT}/front_{tag}.png")
    flat = back.convert("RGBA")
    flat.alpha_composite(mid)
    flat.alpha_composite(front)
    down(flat, w, h).convert("RGB").save(f"{OUT}/preview_{tag}.png")


def banner(w, h, tag):
    # tvOS shows the top shelf full screen (16:9), cropping the sides: lay out inside that window
    f = min(1.0, (16 / 9 * h) / w)
    x0 = 0.5 - f / 2
    U = lambda u: x0 + u * f
    moon_xy = (U(0.86), 0.24)
    W, H = w * SS, h * SS
    img = sky(w, h, moon_xy, seed=11, density=5200, avoid=[(U(0.30), 0.30, U(0.98), 0.66)]).convert("RGBA")
    img.alpha_composite(moon(w, h, moon_xy, 0.12))
    img.alpha_composite(book(w, h, (U(0.17), 0.47), f * 0.22))
    d = ImageDraw.Draw(img)
    title = ImageFont.truetype(FONT_JP, int(H * 0.088))
    sub = ImageFont.truetype(FONT_JP_LIGHT, int(H * 0.045))
    tx, ty = W * U(0.33), H * 0.37
    shadow = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).text((tx, ty + H * 0.008), "Komoriuta-Reader", font=title, fill=(0, 0, 0, 160))
    img.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(H * 0.008)))
    d.text((tx, ty), "Komoriuta-Reader", font=title, fill=(250, 240, 215, 255))
    d.text((tx + H * 0.004, ty + H * 0.135), "おやすみ前の、読み聞かせ。", font=sub, fill=(205, 200, 235, 255))
    down(img, w, h).convert("RGB").save(f"{OUT}/topshelf_{tag}.png")


save_icon_layers(400, 240, "400")
save_icon_layers(800, 480, "800")
save_icon_layers(1280, 768, "1280")
banner(1920, 720, "1920")
banner(3840, 1440, "3840")
banner(2320, 720, "2320")
banner(4640, 1440, "4640")
print("done")
