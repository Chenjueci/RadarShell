#!/usr/bin/env python3
"""生成 RadarShell 的 1024x1024 App Icon。

用逐通道叠加（additive）而不是 alpha 混合，深色底上绿色元素不会发灰；
所有几何用 numpy 距离场生成，边缘平滑无锯齿。
"""
import numpy as np
from PIL import Image

S = 1024
cx = cy = S / 2.0
OUT = "Resources/Assets.xcassets/AppIcon.appiconset/AppIcon1024.png"

yy, xx = np.mgrid[0:S, 0:S].astype(np.float32)
dx, dy = xx - cx, yy - cy
dist = np.sqrt(dx * dx + dy * dy)
ang = np.degrees(np.arctan2(dy, dx)) % 360.0

img = np.zeros((S, S, 3), np.float32)
falloff = np.clip(dist / (S * 0.72), 0, 1)
img[..., 0] += 16 * (1 - falloff) + 6
img[..., 1] += 34 * (1 - falloff) + 12
img[..., 2] += 30 * (1 - falloff) + 14


def add(rgb, weight):
    for i, c in enumerate(rgb):
        img[..., i] += c * weight


# 同心圆环
for radius, width, strength in ((205, 5.0, 0.55), (330, 6.0, 0.8), (458, 7.0, 0.95)):
    band = np.exp(-((dist - radius) ** 2) / (2 * width ** 2))
    add((0, 185, 140), band * strength)

# 十字准线
cross = np.exp(-(dx ** 2) / 8.0) + np.exp(-(dy ** 2) / 8.0)
add((0, 120, 95), np.clip(cross, 0, 1) * np.clip(1 - dist / 470.0, 0, 1) * 0.7)

# 扫描扇形 + 前沿亮线
sweep = np.clip(1 - ang / 118.0, 0, 1) ** 1.55
sweep *= np.clip(1 - dist / 500.0, 0, 1)
add((0, 205, 150), sweep)
edge = np.exp(-(ang ** 2) / (2 * 1.5 ** 2))
add((60, 255, 205), edge * np.clip(1 - dist / 500.0, 0, 1))

# 目标点（环 + 内核 + 光晕）
targets = [(cx + 250, cy - 140), (cx - 180, cy + 208), (cx + 92, cy + 318)]
for tx, ty in targets:
    td = np.sqrt((xx - tx) ** 2 + (yy - ty) ** 2)
    add((30, 255, 195), np.exp(-((td - 24) ** 2) / 32.0) * 1.15)
    add((170, 255, 225), np.exp(-(td ** 2) / 98.0) * 1.25)
    add((0, 110, 85), np.exp(-(td ** 2) / 4050.0) * 0.4)

# 中心
add((225, 255, 242), np.exp(-(dist ** 2) / 242.0) * 1.35)

img = np.clip(img, 0, 255).astype(np.uint8)
Image.fromarray(img, "RGB").save(OUT, "PNG")
print("saved", OUT, (S, S), "rgb")
