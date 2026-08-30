// InferenceProtocols.swift — the seams where MediaPipe and ONNX Runtime plug in.
//
// FaceSlimCore stays dependency-free so the numeric pipeline builds and tests
// anywhere. The two model runtimes the Python imports directly — mediapipe and
// onnxruntime — are reached through these protocols instead, and implemented in
// FaceSlimAppleKit against MediaPipeTasksVision and onnxruntime-objc.
//
// Nothing here decides *what* to run; the tensor layouts, normalisation, and
// post-processing all live in the engines, matching the Python exactly. A
// backend only has to move float arrays in and out.

import Foundation

// MARK: - Face landmarks

/// `vision.RunningMode`
public enum LandmarkRunningMode {
    case image
    case video
}

/// A backend for `mediapipe.tasks.python.vision.FaceLandmarker`.
///
/// Implementations must emit the 478-point Face Mesh topology in pixel
/// coordinates, with blendshapes enabled — the expression-neutralize warp reads
/// `browDownLeft`, `browDownRight`, `browInnerUp`, `browOuterUpLeft`,
/// `browOuterUpRight`, `mouthFrownLeft`, and `mouthFrownRight`.
public protocol FaceLandmarkDetecting: AnyObject {

    /// `FaceLandmarkerOptions(num_faces=...)`
    var maximumFaces: Int { get }

    /// `landmarker.detect(image)` / `detect_for_video(image, timestampMs)`.
    ///
    /// The Python advances the video timestamp by a fixed 33 ms per frame
    /// regardless of the real frame rate; callers reproduce that.
    func detect(_ image: Image, timestampMilliseconds: Int?) -> [DetectedFace]

    /// `landmarker.close()`
    func close()
}

/// Constructs a detector, so the engine can be built without knowing the
/// backend. Set by the platform layer at startup.
public enum FaceLandmarkBackend {
    public static var make: ((_ modelPath: String,
                             _ mode: LandmarkRunningMode,
                             _ maximumFaces: Int) throws -> FaceLandmarkDetecting)?

    /// The confidence used when a landmark carries no presence value —
    /// `conf = 0.9` in the Python fallback.
    public static let defaultConfidence = 0.9

    /// `self.ts += 33`
    public static let videoTimestampStepMilliseconds = 33
}

// MARK: - ONNX

/// A loaded ONNX model. One `run` call per inference, mirroring
/// `session.run(output_names, {input_name: tensor})`.
public protocol ONNXSession: AnyObject {

    /// `session.get_inputs()[0].name`
    var inputName: String { get }
    /// `[o.name for o in session.get_outputs()]`
    var outputNames: [String] { get }
    /// Which provider ONNX Runtime actually selected.
    var resolution: ProviderResolution { get }

    /// Runs the model on a single NCHW float tensor and returns the first
    /// output, with its shape.
    func run(input: ONNXTensor) throws -> ONNXTensor
}

/// A dense float tensor in NCHW order.
public struct ONNXTensor {
    /// e.g. `[1, 3, 512, 512]`
    public var shape: [Int]
    public var data: [Float]

    public init(shape: [Int], data: [Float]) {
        precondition(shape.reduce(1, *) == data.count,
                     "ONNXTensor shape \(shape) does not match \(data.count) elements")
        self.shape = shape
        self.data = data
    }

    public var elementCount: Int { return data.count }

    /// Drops a leading batch dimension of 1, like `arr[0]`.
    public func droppingBatch() -> ONNXTensor {
        guard shape.count == 4, shape[0] == 1 else { return self }
        return ONNXTensor(shape: Array(shape.dropFirst()), data: data)
    }
}

/// Builds sessions. Set by the platform layer; nil means no ONNX runtime is
/// available, and every engine that needs one reports itself unavailable —
/// which is the same path the Python takes when a model fails to load.
public enum ONNXBackend {
    public static var makeSession: ((_ modelPath: String,
                                     _ providerPreference: String?,
                                     _ modelLabel: String) throws -> ONNXSession)?

    /// `create_onnx_session` — returns nil when no backend is registered.
    public static func session(modelPath: String,
                               providerPreference: String?,
                               modelLabel: String) -> ONNXSession? {
        guard let factory = makeSession else { return nil }
        do {
            return try factory(modelPath, providerPreference, modelLabel)
        } catch {
            FaceSlimLog.write("  \(modelLabel) failed to load: \(error)")
            return nil
        }
    }
}

// MARK: - Tensor helpers shared by the engines

public enum TensorConvert {

    /// HWC uint8 -> NCHW float with per-channel mean/std normalisation.
    /// `img = img/255; img = (img - mean)/std; img.transpose(2,0,1)[np.newaxis]`
    public static func nchw(_ image: Image,
                            scale: Float,
                            mean: (Float, Float, Float),
                            std: (Float, Float, Float)) -> ONNXTensor {
        let width = image.width
        let height = image.height
        let plane = width * height
        var data = [Float](repeating: 0, count: 3 * plane)
        let means: [Float] = [mean.0, mean.1, mean.2]
        let stds: [Float] = [std.0, std.1, std.2]
        for pixel in 0..<plane {
            let base = pixel * Image.channels
            for channel in 0..<3 {
                let value = Float(image.data[base + channel]) * scale
                data[channel * plane + pixel] = (value - means[channel]) / stds[channel]
            }
        }
        return ONNXTensor(shape: [1, 3, height, width], data: data)
    }

    /// `x = x/127.5 - 1.0` in NCHW (GFPGAN's preprocessing).
    public static func nchwSignedUnit(_ image: Image) -> ONNXTensor {
        return nchw(image, scale: 1.0 / 127.5, mean: (1, 1, 1), std: (1, 1, 1))
    }

    /// `x = x/255.0` in NCHW (Real-ESRGAN's preprocessing).
    public static func nchwUnit(_ image: Image) -> ONNXTensor {
        return nchw(image, scale: 1.0 / 255.0, mean: (0, 0, 0), std: (1, 1, 1))
    }

    /// Port of `_onnx_output_to_rgb`.
    ///
    /// The range of a restoration model's output is not declared anywhere, so
    /// the Python sniffs it: a negative minimum means [-1, 1], a maximum at or
    /// below 2 means [0, 1], and anything else is already [0, 255]. Reproduced
    /// exactly, including the -0.05 and 2.0 thresholds.
    public static func rgbImage(from tensor: ONNXTensor) -> Image? {
        var shape = tensor.shape
        var data = tensor.data
        if shape.count == 4 {
            shape = Array(shape.dropFirst())
        }
        guard shape.count == 3 else { return nil }
        guard data.count > 0 else { return nil }

        // (C, H, W) with C in {1, 3, 4} -> take the first 3 and transpose.
        let channels = shape[0]
        guard channels == 1 || channels == 3 || channels == 4 else { return nil }
        let height = shape[1]
        let width = shape[2]
        let plane = width * height

        var minimum = Float.greatestFiniteMagnitude
        var maximum = -Float.greatestFiniteMagnitude
        let usable = min(3, channels) * plane
        for index in 0..<usable {
            let value = data[index]
            if value < minimum { minimum = value }
            if value > maximum { maximum = value }
        }

        if minimum < -0.05 {
            for index in 0..<usable { data[index] = (data[index] + 1.0) * 127.5 }
        } else if maximum <= 2.0 {
            for index in 0..<usable { data[index] = data[index] * 255.0 }
        }

        var out = Image(width: width, height: height)
        for pixel in 0..<plane {
            let base = pixel * Image.channels
            for channel in 0..<Image.channels {
                // A single-channel output replicates across RGB.
                let sourceChannel = channels == 1 ? 0 : channel
                out.data[base + channel] = clampToByte(data[sourceChannel * plane + pixel])
            }
        }
        return out
    }
}
