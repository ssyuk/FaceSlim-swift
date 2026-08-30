// Engines.swift — the four ONNX-backed engines from faceslim/pipeline.py:
// FaceParsingEngine, MattingRefinementEngine, FaceRestorationPostStage, and
// UpscalePostStage.
//
// Preprocessing, output handling, and the bounded caches all match the Python.

import Foundation

/// A small insertion-ordered cache, matching the Python's
/// `if len(self._cache) > 8: del self._cache[next(iter(self._cache))]`
/// (which evicts the oldest inserted entry, not the least recently used).
struct BoundedCache<Key: Hashable, Value> {
    private var storage: [Key: Value] = [:]
    private var order: [Key] = []
    private let limit: Int

    init(limit: Int = 8) {
        self.limit = limit
    }

    subscript(key: Key) -> Value? {
        get { return storage[key] }
        set {
            guard let newValue = newValue else {
                storage.removeValue(forKey: key)
                order.removeAll { $0 == key }
                return
            }
            if storage[key] == nil {
                order.append(key)
            }
            storage[key] = newValue
            if order.count > limit, let oldest = order.first {
                order.removeFirst()
                storage.removeValue(forKey: oldest)
            }
        }
    }

    mutating func removeAll() {
        storage.removeAll()
        order.removeAll()
    }

    var count: Int { return storage.count }
}

/// A cache key built from the frame size plus an optional caller-supplied
/// discriminator, mirroring the Python's `(h, w, cache_key)` tuples.
struct EngineCacheKey: Hashable {
    let height: Int
    let width: Int
    let token: String
}

// MARK: - Face parsing (BiSeNet)

/// Port of `FaceParsingEngine`. 19-class CelebAMask-HQ segmentation.
public final class FaceParsingEngine {

    static let inputSize = 512
    static let mean: (Float, Float, Float) = (0.485, 0.456, 0.406)
    static let std: (Float, Float, Float) = (0.229, 0.224, 0.225)

    public let modelKey: String
    public let onnxProvider: String
    private let session: ONNXSession
    private var cache = BoundedCache<EngineCacheKey, LabelImage>(limit: 8)

    public var providerResolution: ProviderResolution { return session.resolution }

    /// Throws when the model cannot be fetched or no ONNX backend is
    /// registered, matching `raise RuntimeError(f"{label} unavailable")`.
    public init(modelKey: String? = nil, onnxProvider: String? = nil) throws {
        self.modelKey = ModelRegistry.parserModelKey(modelKey)
        self.onnxProvider = onnxProviderKey(onnxProvider)
        let label = ModelRegistry.parserModelLabel(self.modelKey)

        guard ensureParsingModel(self.modelKey) else {
            throw FaceSlimError.modelUnavailable(label)
        }
        guard let session = ONNXBackend.session(
            modelPath: ModelRegistry.parserModelPath(self.modelKey),
            providerPreference: self.onnxProvider,
            modelLabel: label) else {
            throw FaceSlimError.modelUnavailable(label)
        }
        self.session = session
        FaceSlimLog.write("  Face parsing: \(label) loaded "
            + "(\(session.resolution.selectedProvider ?? "none"); \(session.resolution.fallbackReason))")
    }

    /// `parse(face_rgb, cache_key=None)` — per-pixel class labels 0-18.
    public func parse(_ faceRGB: Image, cacheKey: String? = nil) throws -> LabelImage {
        let height = faceRGB.height
        let width = faceRGB.width
        if width <= 0 || height <= 0 {
            return LabelImage(width: max(0, width), height: max(0, height), data: [])
        }

        var key: EngineCacheKey?
        if let token = cacheKey {
            let candidate = EngineCacheKey(height: height, width: width, token: token)
            if let cached = cache[candidate] { return cached }
            key = candidate
        }

        let resized = Resize.resize(faceRGB,
                                    width: FaceParsingEngine.inputSize,
                                    height: FaceParsingEngine.inputSize,
                                    interpolation: .linear)
        let input = TensorConvert.nchw(resized,
                                       scale: 1.0 / 255.0,
                                       mean: FaceParsingEngine.mean,
                                       std: FaceParsingEngine.std)
        let output = try session.run(input: input)

        // (1, 19, 512, 512) -> argmax over the class axis.
        let logits = output.droppingBatch()
        guard logits.shape.count == 3 else {
            throw FaceSlimError.modelUnavailable("BiSeNet output shape \(output.shape)")
        }
        let classes = logits.shape[0]
        let outHeight = logits.shape[1]
        let outWidth = logits.shape[2]
        let plane = outHeight * outWidth

        var parsing = LabelImage(width: outWidth, height: outHeight)
        for pixel in 0..<plane {
            var bestClass = 0
            var bestValue = -Float.greatestFiniteMagnitude
            for classIndex in 0..<classes {
                let value = logits.data[classIndex * plane + pixel]
                if value > bestValue {
                    bestValue = value
                    bestClass = classIndex
                }
            }
            parsing.data[pixel] = UInt8(clamping: bestClass)
        }

        if outWidth != width || outHeight != height {
            parsing = Resize.resize(parsing, width: width, height: height)
        }

        if let key = key {
            cache[key] = parsing
        }
        return parsing
    }

    /// `get_mask(parsing, label_set, feather=0)`
    public func mask(_ parsing: LabelImage, labels: Set<Int>, feather: Int = 0) -> FloatImage {
        let mask = parsing.mask(labels: labels)
        if feather <= 0 { return mask }
        return Blur.gaussian(mask, ksize: Blur.featherKernelSize(feather), sigma: 0)
    }

    public func clearCache() {
        cache.removeAll()
    }
}

// MARK: - Matting (MODNet)

/// Port of `MattingRefinementEngine`.
public final class MattingRefinementEngine {

    static let inputSize = 512

    public let onnxProvider: String
    private let session: ONNXSession
    private var cache = BoundedCache<EngineCacheKey, FloatImage>(limit: 8)

    public var providerResolution: ProviderResolution { return session.resolution }

    public init(onnxProvider: String? = nil) throws {
        self.onnxProvider = onnxProviderKey(onnxProvider)
        guard ensureMattingModel() else {
            throw FaceSlimError.modelUnavailable("MODNet matting model")
        }
        guard let session = ONNXBackend.session(modelPath: ModelRegistry.mattePath,
                                                providerPreference: self.onnxProvider,
                                                modelLabel: ModelRegistry.matte.label) else {
            throw FaceSlimError.modelUnavailable("MODNet matting model")
        }
        self.session = session
        FaceSlimLog.write("  Matting refinement: MODNet loaded "
            + "(\(session.resolution.selectedProvider ?? "none"); \(session.resolution.fallbackReason))")
    }

    /// Port of `_preprocess`: scale the long side to 512, then floor both
    /// dimensions to a multiple of 32.
    static func preprocessSize(width: Int, height: Int) -> (width: Int, height: Int) {
        var newWidth = width
        var newHeight = height
        let longest = max(height, width)
        let shortest = min(height, width)
        if longest < inputSize || shortest > inputSize {
            if width >= height {
                newHeight = inputSize
                newWidth = Int(Double(width) / Double(max(height, 1)) * Double(inputSize))
            } else {
                newWidth = inputSize
                newHeight = Int(Double(height) / Double(max(width, 1)) * Double(inputSize))
            }
        }
        newHeight = max(32, newHeight - (newHeight % 32))
        newWidth = max(32, newWidth - (newWidth % 32))
        return (newWidth, newHeight)
    }

    /// `matte(rgb, cache_key=None)` — an alpha matte in [0, 1].
    public func matte(_ rgb: Image, cacheKey: String? = nil) throws -> FloatImage {
        let height = rgb.height
        let width = rgb.width
        if width <= 0 || height <= 0 { return FloatImage(width: 0, height: 0, data: []) }

        var key: EngineCacheKey?
        if let token = cacheKey {
            let candidate = EngineCacheKey(height: height, width: width, token: token)
            if let cached = cache[candidate] { return cached }
            key = candidate
        }

        let size = MattingRefinementEngine.preprocessSize(width: width, height: height)
        let resized = Resize.resize(rgb, width: size.width, height: size.height, interpolation: .area)
        // `(x/255 - 0.5) / 0.5`
        let input = TensorConvert.nchw(resized,
                                       scale: 1.0 / 255.0,
                                       mean: (0.5, 0.5, 0.5),
                                       std: (0.5, 0.5, 0.5))
        let output = try session.run(input: input)

        // np.squeeze -> a single plane.
        let squeezed = output.shape.filter { $0 != 1 }
        guard squeezed.count >= 2 else {
            throw FaceSlimError.modelUnavailable("MODNet output shape \(output.shape)")
        }
        let matteHeight = squeezed[squeezed.count - 2]
        let matteWidth = squeezed[squeezed.count - 1]
        guard output.data.count >= matteHeight * matteWidth else {
            throw FaceSlimError.modelUnavailable("MODNet output too small")
        }
        var plane = FloatImage(width: matteWidth, height: matteHeight,
                               data: Array(output.data.prefix(matteHeight * matteWidth)))
        if matteWidth != width || matteHeight != height {
            plane = Resize.resize(plane, width: width, height: height, interpolation: .area)
        }
        let result = plane.clipped(0, 1)

        if let key = key {
            cache[key] = result
        }
        return result
    }

    public func clearCache() {
        cache.removeAll()
    }
}

// MARK: - Post-stage: GFPGAN

/// Port of `FaceRestorationPostStage`.
public final class FaceRestorationPostStage {

    static let inputSize = 512

    public let onnxProvider: String
    private let session: ONNXSession

    public init(onnxProvider: String? = nil) throws {
        self.onnxProvider = onnxProviderKey(onnxProvider)
        guard ensureRestorationModel("gfpgan_1.4"),
              let config = ModelRegistry.restorationModels["gfpgan_1.4"] else {
            throw FaceSlimError.modelUnavailable("GFPGAN post-stage model")
        }
        guard let session = ONNXBackend.session(modelPath: config.cachePath,
                                                providerPreference: self.onnxProvider,
                                                modelLabel: config.label) else {
            throw FaceSlimError.modelUnavailable("GFPGAN post-stage model")
        }
        self.session = session
    }

    /// `restore(face_rgb)` — returns the input unchanged if the model produces
    /// nothing usable, like the Python.
    public func restore(_ faceRGB: Image) -> Image {
        if faceRGB.isEmpty { return faceRGB }
        let width = faceRGB.width
        let height = faceRGB.height

        let resized = Resize.resize(faceRGB,
                                    width: FaceRestorationPostStage.inputSize,
                                    height: FaceRestorationPostStage.inputSize,
                                    interpolation: .area)
        let input = TensorConvert.nchwSignedUnit(resized)
        guard let output = try? session.run(input: input),
              var restored = TensorConvert.rgbImage(from: output) else {
            return faceRGB
        }
        if restored.width != width || restored.height != height {
            restored = Resize.resize(restored, width: width, height: height, interpolation: .cubic)
        }
        return restored
    }
}

// MARK: - Post-stage: Real-ESRGAN

/// Port of `UpscalePostStage`, including the overlap-accumulate tiling.
public final class UpscalePostStage {

    public let onnxProvider: String
    private let session: ONNXSession?

    public init(onnxProvider: String? = nil) throws {
        self.onnxProvider = onnxProviderKey(onnxProvider)
        guard ensureRestorationModel("real_esrgan_x2"),
              let config = ModelRegistry.restorationModels["real_esrgan_x2"] else {
            throw FaceSlimError.modelUnavailable("Real-ESRGAN post-stage model")
        }
        guard let session = ONNXBackend.session(modelPath: config.cachePath,
                                                providerPreference: self.onnxProvider,
                                                modelLabel: config.label) else {
            throw FaceSlimError.modelUnavailable("Real-ESRGAN post-stage model")
        }
        self.session = session
    }

    /// Test seam: lets the tiling be exercised without a real model, the way
    /// the Python test subclasses `UpscalePostStage` and overrides `_run_tile`.
    init(stubbedSession: ONNXSession?) {
        self.onnxProvider = defaultONNXProvider
        self.session = stubbedSession
    }

    /// `_run_tile` — 2x by default, falling back to a cubic upscale.
    func runTile(_ tile: Image) -> Image {
        guard let session = session else {
            return Resize.resize(tile, width: tile.width * 2, height: tile.height * 2,
                                 interpolation: .cubic)
        }
        let input = TensorConvert.nchwUnit(tile)
        guard let output = try? session.run(input: input),
              let upscaled = TensorConvert.rgbImage(from: output) else {
            return Resize.resize(tile, width: tile.width * 2, height: tile.height * 2,
                                 interpolation: .cubic)
        }
        return upscaled
    }

    /// Overridable so tests can substitute a deterministic 2x.
    var tileRunner: ((Image) -> Image)?

    private func processTile(_ tile: Image) -> Image {
        if let runner = tileRunner { return runner(tile) }
        return runTile(tile)
    }

    /// Port of `upscale(rgb, tile_size=512)`.
    ///
    /// The scale factor is inferred from the first tile's output ratio, and the
    /// last row and column are covered because the loop clamps each tile to the
    /// image bounds — a regression the Python test pins explicitly.
    public func upscale(_ rgb: Image, tileSize: Int = 512) -> Image {
        let height = rgb.height
        let width = rgb.width
        if rgb.isEmpty { return rgb }

        let tile = max(128, min(2048, tileSize <= 0 ? 512 : tileSize))
        if height <= tile && width <= tile {
            return processTile(rgb)
        }

        let overlap = min(32, max(8, tile / 8))
        let firstWidth = min(tile, width)
        let firstHeight = min(tile, height)
        let first = rgb.cropped(x: 0, y: 0, width: firstWidth, height: firstHeight)
        let firstUp = processTile(first)
        let scaleY = max(1, Int((Double(firstUp.height) / Double(max(first.height, 1))).rounded()))
        let scaleX = max(1, Int((Double(firstUp.width) / Double(max(first.width, 1))).rounded()))

        let outHeight = height * scaleY
        let outWidth = width * scaleX
        var accumulator = [Float](repeating: 0, count: outWidth * outHeight * Image.channels)
        var weight = [Float](repeating: 0, count: outWidth * outHeight)
        let step = max(1, tile - overlap)

        var y0 = 0
        while y0 < height {
            var x0 = 0
            while x0 < width {
                let y1 = min(height, y0 + tile)
                let x1 = min(width, x0 + tile)
                let patch = rgb.cropped(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
                let up = (y0 == 0 && x0 == 0) ? firstUp : processTile(patch)

                let outY = y0 * scaleY
                let outX = x0 * scaleX
                for row in 0..<up.height {
                    let destinationY = outY + row
                    if destinationY >= outHeight { continue }
                    for column in 0..<up.width {
                        let destinationX = outX + column
                        if destinationX >= outWidth { continue }
                        let source = up.offset(x: column, y: row)
                        let destination = (destinationY * outWidth + destinationX)
                        for channel in 0..<Image.channels {
                            accumulator[destination * Image.channels + channel] +=
                                Float(up.data[source + channel])
                        }
                        weight[destination] += 1
                    }
                }
                x0 += step
            }
            y0 += step
        }

        var out = Image(width: outWidth, height: outHeight)
        for pixel in 0..<(outWidth * outHeight) {
            let divisor = max(weight[pixel], 1.0)
            let base = pixel * Image.channels
            for channel in 0..<Image.channels {
                out.data[base + channel] = clampToByte(accumulator[base + channel] / divisor)
            }
        }
        return out
    }
}
