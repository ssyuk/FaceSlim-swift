# FaceSlim: Python → Swift porting notes

This is the 1:1 port of the FaceSlim Python suite to Swift, structured so it can
ship as a Final Cut Pro FxPlug 4 plug-in. This document records the module
mapping, the places where the Swift behaviour deliberately differs from the
Python, and the measured fidelity of the hand-written numeric primitives.

## Module mapping

| Python | Swift |
|---|---|
| `faceslim/runtime.py` | `Sources/FaceSlimCore/Runtime.swift` |
| `faceslim/i18n.py` | `Sources/FaceSlimCore/I18n.swift` |
| `faceslim/models.py` | `Sources/FaceSlimCore/Models.swift` |
| `hashlib` usage in `models.py` | `Sources/FaceSlimCore/SHA256.swift` |
| `pipeline.py` — landmark tables | `Sources/FaceSlimCore/Landmarks.swift` |
| `pipeline.py` — params / overrides | `Sources/FaceSlimCore/Params.swift` |
| `pipeline.py` — presets, history | `Sources/FaceSlimCore/Presets.swift` |
| `pipeline.py` — cv2 primitives | `Sources/FaceSlimCore/Imaging/*.swift` |
| `pipeline.py` — TPS, effects, engine | `Sources/FaceSlimCore/Pipeline/*.swift` |
| `pipeline.py` — ONNX engines | `Sources/FaceSlimCore/Inference/*.swift` |
| `faceslim/exporters.py` | `Sources/FaceSlimCore/Exporters.swift` |
| `faceslim/ui.py` | `Sources/FaceSlimCore/{UICatalog,Accessibility}.swift` |
| `faceslim/cli.py` | `Sources/FaceSlimCore/CLI.swift` + `Sources/FaceSlimCLI/main.swift` |
| cv2/PIL/ffmpeg platform calls | `Sources/FaceSlimAppleKit/*.swift` |
| torch GPU warp path | `Sources/FaceSlimMetal/*` |
| (new) FxPlug 4 plug-in | `Plugin/FaceSlimFX/` |

`PARSE_*` label constants move from `models.py` into `Landmarks.swift`, next to
the landmark index tables, because every consumer needs both.

## Deliberate differences

1. **`apply_teeth_whitening` is fixed.** `pipeline.py:544` references `mask_3`,
   which is never assigned in that function. Every call raises `NameError`,
   swallowed by the broad `except Exception` in `FaceWarpEngine.warp`, so teeth
   whitening never actually runs in the Python build. The Swift port implements
   the obviously intended `mask_3 = mask[:, :, np.newaxis]` blend.

2. **Path handling targets `posixpath`, not `NSString`/`URL`.** NSString path
   APIs do not exist on Linux, and `URL(fileURLWithPath:)` absolutises relative
   paths, which would change `dirname("foo")` from `""` to the cwd. `PathUtil`
   reimplements CPython's `posixpath` rules directly.

3. **`MODEL_DIR` when bundled.** Python keys this off PyInstaller's
   `sys.frozen`. Swift keys it off running from inside a `.app`/`.fxplug`/
   `.plugin` bundle, which must not be written to, and falls back to
   `~/.faceslim/models`. `FACESLIM_MODEL_DIR` overrides.

4. **Render-log JSON.** Keys are sorted and slashes are unescaped, matching
   `json.dumps(..., sort_keys=True)`. Python's `ensure_ascii=True` escaping of
   non-ASCII is not reproduced; such text is written through as UTF-8.

5. **ONNX Runtime and MediaPipe are injected, not linked.** `FaceSlimCore` has
   zero third-party dependencies so the numeric pipeline builds and tests on
   Linux. Adapters are wired in through `ONNXRuntimeInfo` / `ONNXBenchmarking`
   and the inference protocols.

6. **The parser model is not downloaded without an ONNX runtime.** The Python
   calls `ensure_parsing_model()` unconditionally in `FaceWarpEngine.__init__`,
   fetching ~53 MB. With no runtime registered the model cannot be executed and
   the engine falls back to the landmark polygon anyway, so the fetch is gated.

7. **One TPS path, not two.** The Python's CPU (scipy) and GPU (torch) warps
   disagree numerically — different regularisation, different resampling, and a
   7x7 Gaussian on one side against a 5x5 average pool on the other. This port
   defines one reference, matching scipy, and holds the Metal path to it, so a
   project renders the same on any Mac. `TPSMetalEngine.gridParityError`
   measures the gap and the macOS parity test asserts it stays small.

8. **`--list-presets` sorts custom presets.** Built-in presets print in
   declaration order, byte-identical to the Python. Custom presets come from
   JSON, whose key order Swift's parser does not preserve, so they are sorted.

9. **Real-ESRGAN does not change the frame size in Final Cut.** The post-stage
   still upscales 2x internally, but the FxPlug filter scales back to the tile
   size so the host's timeline geometry is untouched. The CLI keeps the Python
   behaviour of writing the larger frame.

## Numeric fidelity vs OpenCV

`tools/gen_golden_fixtures.py` captures real OpenCV / SciPy output into
`Tests/FaceSlimCoreTests/Fixtures/`, and the Swift tests assert against it.
Fixtures are generated with the versions this project pins
(**opencv-python-headless 4.10.0, numpy 1.26.4, scipy 1.13.1**) — not whatever
`pip install` resolves today, which matters (see the k=9 note below).

Measured agreement, worst case over the fixture set:

| Operation | Agreement |
|---|---|
| `COLOR_RGB2GRAY` | **bit-exact** (OpenCV's fixed-point luma weights reproduced) |
| `COLOR_RGB2HSV` | **bit-exact** (OpenCV's integer `sdiv`/`hdiv` table path reproduced) |
| `COLOR_HSV2RGB` | **bit-exact** |
| `COLOR_RGB2LAB` / `LAB2RGB` | within 2 / 3 levels — OpenCV uses interpolated LUTs, this port uses the float reference formula |
| `resize` NEAREST | **bit-exact** |
| `resize` LINEAR / AREA / CUBIC | within 1 level |
| `remap` CUBIC + REFLECT_101, LINEAR + REPLICATE | within 1 level |
| `GaussianBlur` on float masks | within 1e-4 |
| `GaussianBlur` on 8-bit RGB | within 2 levels, on ~4 of 1440 samples |
| `bilateralFilter` | within 2 levels |
| `dilate` 9×9 | **exact** |
| `Canny(40, 120)` | >95% pixel agreement (preview outline only) |

Three findings were worth the trouble:

* **`getGaussianKernel`'s hard-coded table runs to k = 9, not k = 7.** OpenCV
  returns dyadic constants for k = 3, 5, 7 *and* 9 when `sigma <= 0`, deviating
  from the Gaussian formula by up to 2.2e-2. k = 9 is exactly the size the
  parsing-mask feathering uses, so computing it would have biased every mask.
* **OpenCV builds the kernel in `float`**, narrowing each term before
  accumulating and normalising by a reciprocal multiply. Summing in `double`
  drifts enough to cost a full level on wide kernels.
* **`remap` quantises map coordinates to 1/32 pixel** (`INTER_BITS = 5`) before
  interpolating. Interpolating at the exact float coordinate leaves a several-
  level bias on every warped pixel.

The residual 8-bit `GaussianBlur` gap is OpenCV rounding between its fixed-point
row and column passes; this port keeps the intermediate in float. It is bounded
at 2 levels and is not worth emulating for a beauty filter.

## What is verified, and what is not

**Verified on Linux** (`swift build` + `swift test`, 294 tests):
runtime, i18n, SHA-256, model manifests and provider resolution, parameters,
presets, landmark tables, all imaging primitives, the TPS solve, every effect,
the warp engine orchestration, provenance, preflight, batch manifests, the six
workers, the UI catalog, and the CLI. This is the large majority of the port.

**Not compiled anywhere.** These need macOS, and in the plug-in's case Motion:

| Area | Needs |
|---|---|
| `Sources/FaceSlimAppleKit` (ImageIO, CoreGraphics, AVFoundation, Vision) | macOS |
| `Sources/FaceSlimMetal` Swift + `.metal` shader | macOS |
| `Plugin/FaceSlimFX` | macOS + Xcode + Motion (for the FxPlug SDK) |
| The ONNX Runtime and MediaPipe adapters | those packages added to the target |

The Apple targets are `#if canImport`-guarded, so the Linux build proves they
parse and that the core does not depend on them — not that they run. Build them
on a Mac before trusting them.

## Verification

```bash
export PATH=/opt/swift-toolchain/usr/bin:$PATH   # or: source .swiftenv
swift build
swift test
swift run faceslim --list-presets
```

To regenerate fixtures against the pinned Python stack:

```bash
python3 -m venv /tmp/fsvenv
/tmp/fsvenv/bin/pip install numpy==1.26.4 opencv-python-headless==4.10.0.84 scipy==1.13.1
/tmp/fsvenv/bin/python tools/gen_golden_fixtures.py
```
