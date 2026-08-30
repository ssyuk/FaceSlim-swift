#!/usr/bin/env python3
"""Dump reference outputs from OpenCV/SciPy for the Swift imaging tests.

The Swift port of `faceslim/pipeline.py` reimplements the handful of OpenCV
primitives the pipeline depends on. There is no OpenCV on the Swift side, so
fidelity is pinned by comparing against real `cv2` output captured here.

Run from the repo root:

    python3 -m pip install opencv-python-headless numpy scipy
    python3 tools/gen_golden_fixtures.py

Writes JSON into Tests/FaceSlimCoreTests/Fixtures/. Each file records the
library versions used, so a later mismatch can be attributed.
"""

import json
import os
import sys

import cv2
import numpy as np

OUT_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                       "..", "Tests", "FaceSlimCoreTests", "Fixtures")
OUT_DIR = os.path.normpath(OUT_DIR)

VERSIONS = {
    "opencv": cv2.__version__,
    "numpy": np.__version__,
    "python": sys.version.split()[0],
}


def deterministic_rgb(width, height, seed=12345):
    """A reproducible RGB image with gradients, flats, and sharp edges."""
    rng = np.random.RandomState(seed)
    ys, xs = np.mgrid[0:height, 0:width]
    r = ((xs * 255) // max(width - 1, 1)).astype(np.uint8)
    g = ((ys * 255) // max(height - 1, 1)).astype(np.uint8)
    b = (((xs + ys) * 255) // max(width + height - 2, 1)).astype(np.uint8)
    img = np.dstack([r, g, b]).astype(np.uint8)
    # A flat patch (exercises the S == 0 / diff == 0 branches).
    img[2:6, 2:6] = [200, 200, 200]
    # Saturated primaries (exercise the hue sector boundaries).
    img[0, 0] = [255, 0, 0]
    img[0, 1] = [0, 255, 0]
    img[0, 2] = [0, 0, 255]
    img[1, 0] = [0, 0, 0]
    img[1, 1] = [255, 255, 255]
    img[1, 2] = [255, 255, 0]
    img[1, 3] = [0, 255, 255]
    img[1, 4] = [255, 0, 255]
    # Some noise so filters see high-frequency content.
    noise = rng.randint(0, 256, size=(height // 2, width // 2, 3), dtype=np.uint8)
    img[height // 2:height // 2 + noise.shape[0],
        width // 2:width // 2 + noise.shape[1]] = noise
    return np.ascontiguousarray(img)


def deterministic_float(width, height, seed=999):
    rng = np.random.RandomState(seed)
    return rng.rand(height, width).astype(np.float32)


def write(name, payload):
    payload["_versions"] = VERSIONS
    path = os.path.join(OUT_DIR, name)
    with open(path, "w", encoding="utf-8") as handle:
        json.dump(payload, handle, separators=(",", ":"), sort_keys=True)
    print(f"  wrote {name} ({os.path.getsize(path)} bytes)")


def flat_u8(array):
    return np.ascontiguousarray(array).ravel().astype(int).tolist()


def flat_f32(array):
    return [round(float(v), 6) for v in np.ascontiguousarray(array).ravel()]


# ── Color conversion ──────────────────────────────────────────────────────
def gen_color():
    src = deterministic_rgb(16, 12)
    cases = {}
    for name, code in [
        ("rgb2hsv", cv2.COLOR_RGB2HSV),
        ("rgb2lab", cv2.COLOR_RGB2LAB),
        ("rgb2gray", cv2.COLOR_RGB2GRAY),
    ]:
        cases[name] = flat_u8(cv2.cvtColor(src, code))

    hsv = cv2.cvtColor(src, cv2.COLOR_RGB2HSV)
    cases["hsv2rgb"] = flat_u8(cv2.cvtColor(hsv, cv2.COLOR_HSV2RGB))
    cases["hsv_input"] = flat_u8(hsv)

    lab = cv2.cvtColor(src, cv2.COLOR_RGB2LAB)
    cases["lab2rgb"] = flat_u8(cv2.cvtColor(lab, cv2.COLOR_LAB2RGB))
    cases["lab_input"] = flat_u8(lab)

    write("color_convert.json", {
        "width": 16, "height": 12,
        "source": flat_u8(src),
        "cases": cases,
    })


# ── Resize ────────────────────────────────────────────────────────────────
def gen_resize():
    src = deterministic_rgb(16, 12)
    cases = []
    interps = [
        ("nearest", cv2.INTER_NEAREST),
        ("linear", cv2.INTER_LINEAR),
        ("area", cv2.INTER_AREA),
        ("cubic", cv2.INTER_CUBIC),
    ]
    for label, code in interps:
        for (dw, dh) in [(8, 6), (32, 24), (16, 12), (5, 9)]:
            cases.append({
                "interpolation": label,
                "dst_width": dw, "dst_height": dh,
                "expected": flat_u8(cv2.resize(src, (dw, dh), interpolation=code)),
            })
    write("resize.json", {
        "width": 16, "height": 12,
        "source": flat_u8(src),
        "cases": cases,
    })


# ── Blur ──────────────────────────────────────────────────────────────────
def gen_blur():
    src = deterministic_rgb(24, 20)
    cases = []
    for k in [3, 5, 7, 9, 13, 15, 25]:
        cases.append({
            "kind": "gaussian",
            "ksize": k, "sigma": 0.0,
            "expected": flat_u8(cv2.GaussianBlur(src, (k, k), 0)),
        })
    cases.append({
        "kind": "gaussian_sigma",
        "ksize": 0, "sigma": 2.0,
        "expected": flat_u8(cv2.GaussianBlur(src, (0, 0), sigmaX=2.0)),
    })
    for (d, sc, ss) in [(5, 20.0, 20.0), (9, 47.5, 47.5), (15, 75.0, 75.0)]:
        cases.append({
            "kind": "bilateral",
            "d": d, "sigma_color": sc, "sigma_space": ss,
            "expected": flat_u8(cv2.bilateralFilter(src, d, sc, ss)),
        })
    write("blur.json", {
        "width": 24, "height": 20,
        "source": flat_u8(src),
        "cases": cases,
    })


# ── Gaussian blur on a float mask (the mask-feathering path) ──────────────
def gen_blur_float():
    src = deterministic_float(24, 20)
    cases = []
    for k in [3, 5, 7, 9, 13, 15, 25]:
        cases.append({
            "ksize": k,
            "expected": flat_f32(cv2.GaussianBlur(src, (k, k), 0)),
        })
    write("blur_float.json", {
        "width": 24, "height": 20,
        "source": flat_f32(src),
        "cases": cases,
    })


# ── Remap ─────────────────────────────────────────────────────────────────
def gen_remap():
    src = deterministic_rgb(20, 16)
    h, w = src.shape[:2]
    my, mx = np.mgrid[0:h, 0:w].astype(np.float32)
    # A swirl-ish displacement that pushes samples off the edges so the border
    # mode actually matters.
    dx = (3.5 * np.sin(my / 3.0)).astype(np.float32)
    dy = (2.5 * np.cos(mx / 4.0)).astype(np.float32)
    map_x = (mx - dx).astype(np.float32)
    map_y = (my - dy).astype(np.float32)

    cases = [
        {
            "interpolation": "cubic",
            "border": "reflect101",
            "expected": flat_u8(cv2.remap(src, map_x, map_y, cv2.INTER_CUBIC,
                                          borderMode=cv2.BORDER_REFLECT_101)),
        },
        {
            "interpolation": "linear",
            "border": "replicate",
            "expected": flat_u8(cv2.remap(src, map_x, map_y, cv2.INTER_LINEAR,
                                          borderMode=cv2.BORDER_REPLICATE)),
        },
    ]
    write("remap.json", {
        "width": w, "height": h,
        "source": flat_u8(src),
        "map_x": flat_f32(map_x),
        "map_y": flat_f32(map_y),
        "cases": cases,
    })


# ── Morphology / edges ────────────────────────────────────────────────────
def gen_morphology():
    mask = np.zeros((20, 24), dtype=np.float32)
    mask[6:14, 8:16] = 1.0
    mask[3, 3] = 1.0
    dilated = cv2.dilate(mask, np.ones((9, 9), np.uint8), iterations=1)
    edges = cv2.Canny((mask > 0.08).astype(np.uint8) * 255, 40, 120)
    write("morphology.json", {
        "width": 24, "height": 20,
        "source": flat_f32(mask),
        "dilate9": flat_f32(dilated),
        "canny": flat_u8(edges),
    })


# ── Thin-plate spline (the CPU warp path) ─────────────────────────────────
def gen_tps():
    try:
        from scipy.interpolate import RBFInterpolator
    except ImportError:
        print("  scipy unavailable; skipping tps.json")
        return
    import scipy
    rng = np.random.RandomState(7)
    src = rng.rand(24, 2).astype(np.float64) * 100.0
    disp = (rng.rand(24, 2).astype(np.float64) - 0.5) * 8.0
    gy, gx = np.mgrid[0:60:6, 0:72:6].astype(np.float64)
    pts = np.column_stack([gx.ravel(), gy.ravel()])
    out = {}
    for smoothing in [0.1, 5.0, 50.0]:
        dx = RBFInterpolator(src, disp[:, 0], kernel="thin_plate_spline",
                             smoothing=smoothing)(pts)
        dy = RBFInterpolator(src, disp[:, 1], kernel="thin_plate_spline",
                             smoothing=smoothing)(pts)
        out[f"s{smoothing}"] = {"dx": flat_f32(dx), "dy": flat_f32(dy)}
    write("tps.json", {
        "control_points": flat_f32(src),
        "displacements": flat_f32(disp),
        "grid_width": gx.shape[1],
        "grid_height": gx.shape[0],
        "grid_points": flat_f32(pts),
        "cases": out,
        "_scipy": scipy.__version__,
    })


def main():
    os.makedirs(OUT_DIR, exist_ok=True)
    print(f"Writing fixtures to {OUT_DIR}")
    print(f"  versions: {VERSIONS}")
    gen_color()
    gen_resize()
    gen_blur()
    gen_blur_float()
    gen_remap()
    gen_morphology()
    gen_tps()
    print("Done.")


if __name__ == "__main__":
    main()
