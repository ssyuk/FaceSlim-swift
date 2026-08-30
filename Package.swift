// swift-tools-version:5.9
import PackageDescription

// FaceSlim — Swift port of the Python FaceSlim suite.
//
// Layout mirrors the Python package one-to-one:
//
//   faceslim/runtime.py    -> Sources/FaceSlimCore/Runtime.swift
//   faceslim/i18n.py       -> Sources/FaceSlimCore/I18n.swift
//   faceslim/models.py     -> Sources/FaceSlimCore/Models.swift
//   faceslim/pipeline.py   -> Sources/FaceSlimCore/{Imaging,Inference,Pipeline}/*.swift
//   faceslim/exporters.py  -> Sources/FaceSlimCore/Exporters.swift
//   faceslim/ui.py         -> Sources/FaceSlimCore/{UICatalog,Accessibility,Theme}.swift
//   faceslim/cli.py        -> Sources/FaceSlimCore/CLI.swift + Sources/FaceSlimCLI/main.swift
//
// FaceSlimCore is dependency-free and Foundation-only so the whole numeric
// pipeline builds and unit-tests on Linux as well as macOS. Platform services
// (image/video codecs, drawing, optical flow, ONNX Runtime, MediaPipe) are
// injected through the protocols in Sources/FaceSlimCore/Imaging/Backends.swift
// and Sources/FaceSlimCore/Inference/InferenceProtocols.swift, and implemented
// for Apple platforms in FaceSlimAppleKit.
//
// The Final Cut Pro plug-in lives in Plugin/FaceSlimFX (FxPlug 4). It is an
// Xcode project rather than a SwiftPM target because the FxPlug SDK ships with
// Motion and cannot be vendored here.
let package = Package(
    name: "FaceSlim",
    platforms: [
        .macOS(.v12)
    ],
    products: [
        .library(name: "FaceSlimCore", targets: ["FaceSlimCore"]),
        .library(name: "FaceSlimAppleKit", targets: ["FaceSlimAppleKit"]),
        .library(name: "FaceSlimMetal", targets: ["FaceSlimMetal"]),
        .executable(name: "faceslim", targets: ["FaceSlimCLI"])
    ],
    targets: [
        .target(
            name: "FaceSlimCore",
            path: "Sources/FaceSlimCore"
        ),
        .target(
            name: "FaceSlimAppleKit",
            dependencies: ["FaceSlimCore"],
            path: "Sources/FaceSlimAppleKit"
        ),
        .target(
            name: "FaceSlimMetal",
            dependencies: ["FaceSlimCore"],
            path: "Sources/FaceSlimMetal",
            resources: [
                // Compiled into a .metallib by SwiftPM on Apple platforms and
                // ignored elsewhere, so the target still builds on Linux.
                .process("Shaders")
            ]
        ),
        .executableTarget(
            name: "FaceSlimCLI",
            dependencies: ["FaceSlimCore", "FaceSlimAppleKit"],
            path: "Sources/FaceSlimCLI"
        ),
        .testTarget(
            name: "FaceSlimCoreTests",
            dependencies: ["FaceSlimCore"],
            path: "Tests/FaceSlimCoreTests",
            resources: [
                .copy("Fixtures")
            ]
        )
    ]
)
