"""Renders the globe backgrounds. Usage: python3 render_earth.py <texture dir> <Assets.xcassets>
Textures: earth-blue-marble.jpg and earth-night.jpg from the three-globe npm package."""
import json, os, sys
from concurrent.futures import ProcessPoolExecutor
import numpy as np
from PIL import Image

W, H = 1290, 2796
SRC, OUT = sys.argv[1], sys.argv[2]
ORANGE, BLUE = np.array([1.0, .62, .32]), np.array([.32, .62, 1.0])

# name: radius, horizon y, centre lat, centre lon, day strength, night fall-off start/end (0 = horizon, 1 = one radius down), left glow, right glow, glow strength
# radius / horizon / lat / lon are mirrored in PrivateIPCore/GlobeProjection.swift
SCENES = {
    "earth_on":       (1335, 1040, -6, -98, 1.00, .28, .72, ORANGE, ORANGE, 1.0),
    "earth_off":      (1335, 1040, -6, -98, .50, .02, .34, ORANGE, BLUE, .35),
    "earth_europe":   (1335, 1225, 6, 10, 1.05, .16, .50, ORANGE, BLUE, 1.0),
    "earth_horizon":  (1335, 675, 22, -40, .80, .05, .40, BLUE, ORANGE, .75),
    "earth_route_us": (957, 635, 11, -97, 1.05, .38, .85, BLUE, ORANGE, 1.0),
    "earth_route_eu": (957, 635, 22, 6, 1.05, .38, .85, BLUE, ORANGE, 1.0),
}

def smooth(a, b, x):
    t = np.clip((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)

def sample(tex, lat, lon):
    h, w, _ = tex.shape
    u = (lon / 360 + .5) % 1 * w - .5
    v = np.clip((.5 - lat / 180) * h - .5, 0, h - 1.001)
    u0, v0 = np.floor(u).astype(int), np.floor(v).astype(int)
    fu, fv = (u - u0)[..., None], (v - v0)[..., None]
    v1 = np.minimum(v0 + 1, h - 1)
    return ((tex[v0, u0 % w] * (1 - fu) + tex[v0, (u0 + 1) % w] * fu) * (1 - fv)
            + (tex[v1, u0 % w] * (1 - fu) + tex[v1, (u0 + 1) % w] * fu) * fv)

def render(item):
    f0, f1 = (.75, 1.25) if "route" in item[0] else (.42, .95)
    name, (R, top, lat0, lon0, day, n0, n1, left, right, glow) = item
    tex = {k: np.asarray(Image.open(f"{SRC}/{f}").convert("RGB"), np.float32) / 255
           for k, f in (("day", "earth-blue-marble.jpg"), ("night", "earth-night.jpg"))}
    y, x = np.mgrid[0:H, 0:W].astype(np.float32)
    px, py = (x - W / 2) / R, (top + R - y) / R
    rr = np.sqrt(px**2 + py**2)
    inside = rr < 1
    pz = np.sqrt(np.clip(1 - rr**2, 0, 1))
    p0 = np.radians(lat0)
    lat = np.degrees(np.arcsin(np.clip(py * np.cos(p0) + pz * np.sin(p0), -1, 1)))
    lon = lon0 + np.degrees(np.arctan2(px, pz * np.cos(p0) - py * np.sin(p0)))
    d, n = sample(tex["day"], lat, lon), sample(tex["night"], lat, lon)

    side = smooth(0, 1, x / W)[..., None]
    tint = left * (1 - side) + right * side
    depth = 1 - py
    lit = (1 - smooth(n0, n1, depth))[..., None]
    d = np.clip(d * 1.55, 0, 1) ** .92
    lights = np.clip(n.mean(-1, keepdims=True) - .22, 0, 1) * 2.2
    d = d * np.array([1.08, .97, .92])
    dark = d * np.array([.12, .16, .30]) + lights * np.array([1.0, .74, .40])
    ground = d * day * lit + dark * (1 - lit * .85)
    upper = smooth(-.35, .25, py)[..., None]  # light only comes from behind the top edge
    rim = np.exp(-(1 - rr) * 16)[..., None] * upper
    ground = ground + tint * rim * .55 * glow + rim * .18 * glow
    fade = smooth(f0, f1, depth)[..., None]
    base = np.array([.020, .035, .085])
    ground = ground * (1 - fade * .88) + base * fade * .88

    out = np.clip(rr - 1, 0, None)[..., None]
    sky = np.ones((H, W, 3), np.float32) * np.array([.022, .030, .066])
    focus = np.exp(-((x - W / 2) / (W * .75)) ** 2)[..., None]
    sky += tint * (np.exp(-out * 42) * .85 + np.exp(-out * 4.2) * .42 * focus) * glow * upper
    rng = np.random.default_rng(7)
    for _ in range(330):
        sx, sy, b = rng.integers(2, W - 3), rng.integers(2, H - 3), rng.uniform(.08, .42)
        sky[sy:sy + 2, sx:sx + 2] += b
    # soft edge between ground and sky
    a = np.clip((1 - rr) * R / 1.5 + .5, 0, 1)[..., None]
    img = np.where(inside[..., None], ground, sky) * a + sky * (1 - a)
    img += rng.normal(0, .004, img.shape)  # hides banding
    folder = f"{OUT}/{name}.imageset"
    os.makedirs(folder, exist_ok=True)
    Image.fromarray((np.clip(img, 0, 1) * 255).astype(np.uint8)).save(f"{folder}/{name}.jpg", quality=86)
    with open(f"{folder}/Contents.json", "w") as f:
        json.dump({"images": [{"filename": f"{name}.jpg", "idiom": "universal"}], "info": {"author": "xcode", "version": 1}}, f, indent=2)
    return name

if __name__ == "__main__":
    with ProcessPoolExecutor(3) as ex:
        print(list(ex.map(render, SCENES.items())))
