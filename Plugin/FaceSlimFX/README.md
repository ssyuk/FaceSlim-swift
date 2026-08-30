# FaceSlim FxPlug 4 plug-in

The Final Cut Pro / Motion effect. It is an Xcode project rather than a SwiftPM
target because the FxPlug SDK ships inside Motion and cannot be vendored or
fetched by SwiftPM.

**Status: written, not built.** Everything here was authored on Linux, where
neither the FxPlug SDK nor Xcode exists. The Swift is complete and the pipeline
it calls is fully tested, but the plug-in target itself has never been compiled.
Treat the build steps below as the first thing to try, not as a verified recipe.

## Requirements

- macOS 12 or later
- Xcode 14 or later
- **Motion installed** — the FxPlug SDK is inside it. Without Motion there is no
  `FxPlug.framework` to link against, and there is no separate download.
- An Apple Developer ID for signing. Final Cut refuses unsigned plug-ins.

## Creating the Xcode project

Apple's template does the wiring (bundle layout, `PlugIn-Info.plist` keys, the
wrapper app that registers the plug-in with PlugInKit), so start from it rather
than assembling a bundle by hand.

1. Xcode → **File → New → Project → macOS → FxPlug 4**.
2. Name it `FaceSlimFX`, and set the product to an **effect** plug-in.
3. Save it into this directory, so the sources below sit beside it.
4. Add the Swift files in this directory to the plug-in target:
   - `FaceSlimFilter.swift`
   - `FxImageTileBridge.swift`
   - `ParameterIDs.swift`
5. Add the SwiftPM package at the repository root as a local package dependency,
   and link `FaceSlimCore`, `FaceSlimAppleKit`, and `FaceSlimMetal`.
6. Register the filter in the generated `PlugIn-Info.plist`, under the plug-in's
   group UUID. **Generate a fresh UUID** (`uuidgen`) — do not copy one from
   another plug-in, or the two will collide in Final Cut's effect browser.

## Inference dependencies

The plug-in does nothing useful without the models. Add these to the plug-in
target and the adapters in `FaceSlimAppleKit` compile themselves in:

- **ONNX Runtime** — `https://github.com/microsoft/onnxruntime-swift-package-manager`
  from 1.18.0. Enables BiSeNet parsing, MODNet matting, and the GFPGAN /
  Real-ESRGAN post-stages.
- **MediaPipe Tasks Vision** — the `MediaPipeTasksVision` CocoaPod or Google's
  XCFramework. Enables face landmark detection.

Both are reached through `#if canImport` guards, so the plug-in still builds
without them. It just will not detect faces, and will pass frames through —
the same degradation the Python has when those imports fail.

## Building and installing

```bash
xcodebuild -project FaceSlimFX.xcodeproj -scheme FaceSlimFX -configuration Release
```

Then **launch the wrapper app once**. macOS discovers FxPlug 4 plug-ins through
PlugInKit, and registration only happens when the containing app is run. Skipping
this is the usual reason a freshly built plug-in never appears in Final Cut.

The effect then shows up under **Effects → Video → FaceSlim**.

## Design notes

### Frame independence is deliberate

Final Cut renders frames out of order and several at once — scrubbing, range
rendering, and background rendering all do it. The engine therefore runs in
`.image` mode, which leaves the One-Euro landmark filter, the temporal mask EMA,
and the optical-flow propagator nil, exactly as the Python's image path does.

Frame 100 renders identically whether or not frame 99 was rendered first. The
video-mode code is still ported and is used by the CLI, where frames genuinely
do arrive in order.

### Parameter IDs are an API

Final Cut stores parameter IDs inside the user's project. `ParameterIDs.swift`
derives slider IDs from position in `UICatalog.sliders`, which is documented as
append-only for exactly this reason: reordering or removing an entry silently
remaps the settings of every project already using the plug-in.

Add new sliders at the end of the catalog. Never reorder it.

### The frame size never changes

The Real-ESRGAN post-stage doubles resolution internally; the result is scaled
back before it reaches the output tile, so Final Cut's timeline geometry is
untouched.

### Tiles are bottom-up

FxPlug tiles have row 0 at the bottom; `Image` is top-down like everything else
in the port. `FxImageTileBridge` flips in both directions, in one place. Getting
this wrong produces an upside-down frame that still looks plausible in a small
thumbnail, which makes it easy to ship by accident.

## Model downloads

On first use the plug-in fetches the models into `~/.faceslim/models`, since a
plug-in bundle is not writable. Roughly 3.7 MB for the landmarker, 53 MB for
BiSeNet, 26 MB for MODNet, and 410 MB more if the restoration post-stages are
enabled. Every artifact is SHA-256 verified against the manifest in
`Models.swift` before use.

Pre-seed that directory to avoid a first-render stall.

## Responsible use

The effect alters faces. `UICatalog.responsibleUseBody` carries the same notice
the desktop app shows, and the AI disclosure watermark is available as a
parameter. Exported stills additionally carry IPTC/XMP provenance metadata
declaring the media as algorithmically modified.
