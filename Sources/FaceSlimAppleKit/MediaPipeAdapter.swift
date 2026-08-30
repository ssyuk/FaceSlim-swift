// MediaPipeAdapter.swift — bridges MediaPipe Face Landmarker into FaceSlimCore.
//
// MediaPipe is not vendored here. To enable it, add MediaPipeTasksVision to
// whichever target links FaceSlimAppleKit (CocoaPods `MediaPipeTasksVision`, or
// the XCFramework Google publishes). The `canImport` guard then compiles the
// real adapter.
//
// Without it `installMediaPipe()` is a no-op, `FaceWarpEngine.detect` returns
// no faces, and the pipeline passes frames through untouched. That is a
// deliberate degradation, not a crash: the FxPlug host must keep rendering.

import Foundation
import FaceSlimCore

#if canImport(MediaPipeTasksVision)
import MediaPipeTasksVision

/// Wraps `MPPFaceLandmarker`.
final class MediaPipeFaceLandmarkDetector: FaceLandmarkDetecting {

    let maximumFaces: Int
    private let landmarker: FaceLandmarker
    private let runningMode: LandmarkRunningMode

    init(modelPath: String, mode: LandmarkRunningMode, maximumFaces: Int) throws {
        self.maximumFaces = maximumFaces
        self.runningMode = mode

        let options = FaceLandmarkerOptions()
        options.baseOptions.modelAssetPath = modelPath
        options.runningMode = (mode == .video) ? .video : .image
        options.numFaces = maximumFaces
        // The confidences the Python passes explicitly.
        options.minFaceDetectionConfidence = 0.5
        options.minFacePresenceConfidence = 0.5
        options.minTrackingConfidence = 0.5
        options.outputFaceBlendshapes = true
        options.outputFacialTransformationMatrixes = false

        landmarker = try FaceLandmarker(options: options)
    }

    func detect(_ image: Image, timestampMilliseconds: Int?) -> [DetectedFace] {
        guard let mpImage = MediaPipeImageBridge.makeMPImage(from: image) else { return [] }

        let result: FaceLandmarkerResult?
        if runningMode == .video, let timestamp = timestampMilliseconds {
            result = try? landmarker.detect(videoFrame: mpImage,
                                            timestampInMilliseconds: timestamp)
        } else {
            result = try? landmarker.detect(image: mpImage)
        }
        guard let result = result else { return [] }

        let width = Double(image.width)
        let height = Double(image.height)
        var faces: [DetectedFace] = []

        for (index, landmarks) in result.faceLandmarks.enumerated() {
            // MediaPipe emits normalized coordinates; the pipeline works in pixels.
            let points = landmarks.map { Point2(Double($0.x) * width, Double($0.y) * height) }

            // `conf = float(np.mean(pvals)) if pvals else 0.9`
            var presenceValues: [Double] = []
            for landmark in landmarks {
                if let presence = landmark.presence {
                    presenceValues.append(Double(presence.floatValue))
                }
            }
            let confidence = presenceValues.isEmpty
                ? FaceLandmarkBackend.defaultConfidence
                : presenceValues.reduce(0, +) / Double(presenceValues.count)

            var blendshapes: [String: Double] = [:]
            if index < result.faceBlendshapes.count {
                for category in result.faceBlendshapes[index].categories {
                    if let name = category.categoryName {
                        blendshapes[name] = Double(category.score)
                    }
                }
            }

            faces.append(DetectedFace(landmarks: points,
                                      confidence: confidence,
                                      blendshapes: blendshapes))
        }
        return faces
    }

    func close() {
        // FaceLandmarker releases its graph on deinit.
    }
}

func installMediaPipe() {
    FaceLandmarkBackend.make = { modelPath, mode, maximumFaces in
        return try MediaPipeFaceLandmarkDetector(modelPath: modelPath,
                                                 mode: mode,
                                                 maximumFaces: maximumFaces)
    }
}

#else

/// MediaPipe is not linked, so no faces are detected and frames pass through.
func installMediaPipe() {}

#endif

#if canImport(MediaPipeTasksVision) && canImport(CoreVideo) && canImport(CoreGraphics)
import CoreVideo
import CoreGraphics
import MediaPipeTasksVision

enum MediaPipeImageBridge {
    /// Wraps an RGB buffer as an `MPImage` via a CGImage.
    static func makeMPImage(from image: Image) -> MPImage? {
        guard let cgImage = CoreGraphicsBridge.makeCGImage(from: image) else { return nil }
        return try? MPImage(cgImage: cgImage)
    }
}
#endif
