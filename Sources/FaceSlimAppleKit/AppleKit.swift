// AppleKit.swift — registers the platform backends.
//
// Every implementation in this target is guarded by `#if canImport(...)`, so
// the module compiles on Linux too — `install()` simply registers nothing and
// FaceSlimCore runs with its no-backend behaviour. That is what lets the whole
// numeric pipeline be built and tested off an Apple machine.

import Foundation
import FaceSlimCore

public enum FaceSlimAppleKit {

    /// Registers every backend this platform can provide. Safe to call twice.
    public static func install() {
        Runtime.bootstrap()

        #if canImport(ImageIO)
        Platform.imageCodec = ImageIOCodec()
        #endif

        #if canImport(CoreGraphics) && canImport(CoreText)
        Platform.drawing = CoreGraphicsDrawing()
        #endif

        #if canImport(AVFoundation)
        Platform.media = AVFoundationMedia()
        #endif

        #if canImport(Vision)
        installVisionOpticalFlow()
        #endif

        installONNXRuntime()
        installMediaPipe()
    }

    /// What actually got registered — surfaced by the CLI and useful in bug
    /// reports, since a missing backend changes behaviour rather than failing.
    public static func availability() -> [String: Bool] {
        return [
            "imageCodec": Platform.imageCodec != nil,
            "media": Platform.media != nil,
            "drawing": Platform.drawing != nil,
            "opticalFlow": OpticalFlowBackend.compute != nil,
            "onnx": ONNXBackend.makeSession != nil,
            "faceLandmarks": FaceLandmarkBackend.make != nil
        ]
    }

    public static func availabilityDescription() -> String {
        let entries = availability()
        return entries.keys.sorted()
            .map { "\($0): \(entries[$0]! ? "yes" : "no")" }
            .joined(separator: ", ")
    }
}
