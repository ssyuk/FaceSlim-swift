// FaceWarpEngine.swift — 1:1 port of `FaceWarpEngine` from faceslim/pipeline.py.
//
// Orchestration only: detect, build control points, warp inside an isolated
// ROI, composite back, then run the parsing-based effects in a fixed order, and
// finally the optional restore/upscale post-stage.
//
// The effect order is NOT commutative and matches the Python exactly:
//   skin smooth -> skin tone even -> teeth -> eye sharpen -> lip color
//   -> under-eye -> hair -> blush -> lip gloss -> eye shadow
//
// Three ROI paddings are in play, and they differ on purpose:
//   0.40  the warp itself
//   0.36  the restoration post-stage
//   0.30  the post-warp effects and the teeth hint

import Foundation

public enum EngineMode {
    case image
    case video
}

/// Per-face scratch state. The Python keeps this in a plain dict and clears
/// specific keys each frame; the same lifecycle is reproduced here.
struct FaceCache {
    /// Geometry-keyed TPS results for the ROI path.
    var roiKey: String?
    var roiSize: (width: Int, height: Int)?
    var roiMaps: (x: FloatImage, y: FloatImage)?

    /// Geometry-keyed TPS results for the full-frame path.
    var fullKey: String?
    var fullSize: (width: Int, height: Int)?
    var fullMaps: (x: FloatImage, y: FloatImage)?

    /// Landmark-polygon mask cache.
    var maskKey: String?
    var mask: FloatImage?

    /// Frame-dependent, cleared at the top of every face iteration.
    var parsingROI: LabelImage?
    var skinMaskROI: FloatImage?
    var roiBounds: ROI?

    /// The Python pops exactly these three keys each frame so stale parsing
    /// from a previous frame can never be reused.
    mutating func clearFrameDependent() {
        parsingROI = nil
        skinMaskROI = nil
        roiBounds = nil
    }
}

public final class FaceWarpEngine {

    public let mode: EngineMode
    public let maximumFaces: Int
    public let parserModel: String
    public let onnxProvider: String

    /// `self.grid_scale` — 4 for preview, raised to 6 for export.
    public var gridScale: Int = 4

    private var detector: FaceLandmarkDetecting?
    private var landmarkFilters: [OneEuroFilter]
    private var caches: [FaceCache]
    private var videoTimestamp = 0

    public private(set) var parser: FaceParsingEngine?
    private var matter: MattingRefinementEngine?
    private var faceRestorer: FaceRestorationPostStage?
    private var upscaler: UpscalePostStage?

    let maskSmoother: TemporalMaskSmoother?
    let flowPropagator: OpticalFlowPropagator?

    public init(mode: EngineMode,
                maximumFaces: Int = 1,
                parserModel: String? = nil,
                onnxProvider: String? = nil) {
        self.mode = mode
        self.maximumFaces = max(1, maximumFaces)
        self.parserModel = ModelRegistry.parserModelKey(parserModel)
        self.onnxProvider = onnxProviderKey(onnxProvider)

        self.landmarkFilters = (0..<self.maximumFaces).map { _ in
            OneEuroFilter(frequency: 30, minCutoff: 1.5, beta: 0.01)
        }
        self.caches = (0..<self.maximumFaces).map { _ in FaceCache() }

        // The landmark detector is optional so the engine can be constructed
        // (and unit-tested) without MediaPipe present.
        if let factory = FaceLandmarkBackend.make {
            let runningMode: LandmarkRunningMode = (mode == .video) ? .video : .image
            self.detector = try? factory(ModelRegistry.landmarkPath, runningMode, self.maximumFaces)
        }

        // Parsing is best-effort; failure falls back to the landmark polygon.
        //
        // The Python calls ensure_parsing_model() unconditionally, which
        // downloads ~53 MB. There is no point paying that when no ONNX runtime
        // is registered to execute the model — the engine would fall back to
        // the landmark polygon regardless — so the fetch is gated on a backend
        // being present.
        if ONNXBackend.makeSession != nil, ensureParsingModel(self.parserModel) {
            do {
                self.parser = try FaceParsingEngine(modelKey: self.parserModel,
                                                    onnxProvider: self.onnxProvider)
            } catch {
                FaceSlimLog.write("  Face parsing init failed: \(error) (using landmark fallback)")
                self.parser = nil
            }
        }

        // Temporal state is video-only. Leaving these nil in image mode is what
        // makes rendering deterministic for out-of-order hosts like Final Cut.
        self.maskSmoother = (mode == .video) ? TemporalMaskSmoother(alpha: 0.35) : nil
        self.flowPropagator = (mode == .video) ? OpticalFlowPropagator(keyframeInterval: 4) : nil
    }

    /// `set_temporal_beta`
    public func setTemporalBeta(_ beta: Double) {
        for filter in landmarkFilters {
            filter.setBeta(beta)
        }
    }

    // MARK: - Detection

    /// `detect(frame_rgb)`
    public func detect(_ frame: Image) -> [DetectedFace] {
        guard let detector = detector else { return [] }
        var timestamp: Int?
        if mode == .video {
            videoTimestamp += FaceLandmarkBackend.videoTimestampStepMilliseconds
            timestamp = videoTimestamp
        }
        var faces = detector.detect(frame, timestampMilliseconds: timestamp)
        // One-Euro smoothing, one filter per face slot.
        let now = Date().timeIntervalSince1970
        for index in faces.indices where index < landmarkFilters.count {
            faces[index].landmarks = landmarkFilters[index].filter(points: faces[index].landmarks,
                                                                   timestamp: now)
        }
        return faces
    }

    // MARK: - Cache keys

    /// `_cache_key(src, tgt)` — quantises the displacement field to 5px so tiny
    /// landmark jitter reuses the cached solve.
    static func cacheKey(_ set: ControlPointSet) -> String {
        var parts: [String] = []
        parts.reserveCapacity(set.count)
        for index in set.source.indices {
            let displacement = set.target[index] - set.source[index]
            parts.append("\(Int(displacement.x / 5.0)),\(Int(displacement.y / 5.0))")
        }
        return parts.joined(separator: ";")
    }

    /// `(lms[:10] / 8.0).astype(np.int16).tobytes()` — the cheap parsing hash.
    static func landmarkHash(_ landmarks: [Point2], count: Int, divisor: Double) -> String {
        var parts: [String] = []
        for index in 0..<min(count, landmarks.count) {
            parts.append("\(Int(landmarks[index].x / divisor)),\(Int(landmarks[index].y / divisor))")
        }
        return parts.joined(separator: ";")
    }

    // MARK: - Warp

    /// Solves the TPS for a control-point set and produces the remap tables.
    /// Port of `_warp_cpu`: solve on a coarse grid, upscale cubically, blur, and
    /// build `(mx - dx, my - dy)`.
    func buildMaps(_ set: ControlPointSet,
                   width: Int,
                   height: Int,
                   params: Params) throws -> (x: FloatImage, y: FloatImage) {
        let smoothing = max(0.1, Double(params.value("smoothing", default: 50)) / 100.0 * 50.0)
        let spline = try ThinPlateSpline.solve(source: set.source,
                                               displacement: set.displacements,
                                               smoothing: smoothing)
        let coarse = spline.evaluateGrid(width: width, height: height, step: gridScale)
        let dx = Blur.gaussian(
            Resize.resize(coarse.dx, width: width, height: height, interpolation: .cubic),
            ksize: 7, sigma: 0)
        let dy = Blur.gaussian(
            Resize.resize(coarse.dy, width: width, height: height, interpolation: .cubic),
            ksize: 7, sigma: 0)

        var mapX = FloatImage(width: width, height: height)
        var mapY = FloatImage(width: width, height: height)
        for y in 0..<height {
            for x in 0..<width {
                mapX[x, y] = Float(x) - dx[x, y]
                mapY[x, y] = Float(y) - dy[x, y]
            }
        }
        return (mapX, mapY)
    }

    private func applyMaps(_ frame: Image, maps: (x: FloatImage, y: FloatImage)) -> Image {
        return Remap.remap(frame, mapX: maps.x, mapY: maps.y,
                           interpolation: .cubic, border: .reflect101)
    }

    /// Port of `_warp_full_frame` (the `bg_protect == 0` path).
    func warpFullFrame(_ frame: Image,
                       set: ControlPointSet,
                       params: Params,
                       cache: inout FaceCache) -> Image {
        let key = FaceWarpEngine.cacheKey(set)
        let size = (width: frame.width, height: frame.height)
        if cache.fullKey == key,
           let cachedSize = cache.fullSize,
           cachedSize == size,
           let maps = cache.fullMaps {
            return applyMaps(frame, maps: maps)
        }
        guard let maps = try? buildMaps(set, width: frame.width, height: frame.height,
                                        params: params) else {
            return frame
        }
        cache.fullKey = key
        cache.fullSize = size
        cache.fullMaps = maps
        return applyMaps(frame, maps: maps)
    }

    /// Port of `_warp_with_roi`.
    func warpWithROI(_ frame: Image,
                     landmarks: [Point2],
                     set: ControlPointSet,
                     params: Params,
                     cache: inout FaceCache,
                     backgroundProtect: Int,
                     faceIndex: Int) -> Image {
        let roi = ControlPoints.computeROI(landmarks: landmarks,
                                           frameWidth: frame.width,
                                           frameHeight: frame.height,
                                           padRatio: 0.40)
        if roi.isEmpty { return frame }
        let roiCrop = frame.cropped(roi)
        if roiCrop.isEmpty { return frame }

        let roiSet = ControlPoints.translateToROI(set, roi: roi)
        if roiSet.count < 4 { return frame }

        let key = FaceWarpEngine.cacheKey(roiSet) + "|\(roi.width)x\(roi.height)"
        let size = (width: roi.width, height: roi.height)

        var warpedROI: Image
        if cache.roiKey == key, cache.roiSize.map({ $0 == size }) == true, let maps = cache.roiMaps {
            warpedROI = applyMaps(roiCrop, maps: maps)
        } else {
            guard let maps = try? buildMaps(roiSet, width: roi.width, height: roi.height,
                                            params: params) else {
                return frame
            }
            cache.roiKey = key
            cache.roiSize = size
            cache.roiMaps = maps
            warpedROI = applyMaps(roiCrop, maps: maps)
        }

        // Mask: prefer BiSeNet parsing of the *pre-warp* crop.
        var maskROI: FloatImage?
        if let parser = parser {
            do {
                let parseKey = FaceWarpEngine.landmarkHash(landmarks, count: 10, divisor: 8.0)
                let parsing = try parser.parse(roiCrop, cacheKey: parseKey)
                var mask = parser.mask(parsing,
                                       labels: ParseLabelSet.faceMask,
                                       feather: Int(15 + Double(backgroundProtect) * 0.2))
                if let smoother = maskSmoother {
                    mask = smoother.smooth(mask, faceIndex: faceIndex)
                }
                maskROI = mask
                cache.parsingROI = parsing
                cache.skinMaskROI = parser.mask(parsing,
                                                labels: ParseLabelSet.skinSmooth,
                                                feather: 5)
                cache.roiBounds = roi
            } catch {
                FaceSlimLog.write("Parsing fallback: \(error)")
                maskROI = nil
            }
        }

        if maskROI == nil {
            // Landmark polygon fallback, cached on the oval geometry.
            let ovalHash = FaceWarpEngine.landmarkHash(
                Landmarks.faceOval.filter { $0 < landmarks.count }.map { landmarks[$0] },
                count: Landmarks.faceOval.count, divisor: 4.0)
            let maskKey = "\(backgroundProtect)|\(roi.width)|\(roi.height)|\(ovalHash)"
            if cache.maskKey == maskKey, let cached = cache.mask {
                maskROI = cached
            } else {
                let computed = ControlPoints.faceMask(landmarks: landmarks,
                                                      width: roi.width,
                                                      height: roi.height,
                                                      backgroundProtect: backgroundProtect,
                                                      roiOffset: Point2(Double(roi.x1), Double(roi.y1)))
                if let computed = computed {
                    cache.maskKey = maskKey
                    cache.mask = computed
                }
                maskROI = computed
            }
        }

        guard var mask = maskROI else {
            var result = frame
            result.paste(warpedROI, at: roi)
            return result
        }

        // Optional MODNet edge refinement.
        let mattingRefine = params["matting_refine"]
        if mattingRefine > 0 {
            do {
                if matter == nil {
                    matter = try MattingRefinementEngine(onnxProvider: onnxProvider)
                }
                if let matter = matter {
                    let matteKey = FaceWarpEngine.landmarkHash(landmarks, count: 10, divisor: 8.0)
                    let matte = try matter.matte(roiCrop, cacheKey: matteKey)
                    if matte.width == mask.width && matte.height == mask.height {
                        let strength = Float(min(max(Double(mattingRefine) / 100.0, 0.0), 1.0))
                        var refined = mask
                        for index in refined.data.indices {
                            let blended = mask.data[index] * (1 - strength)
                                + (mask.data[index] * matte.data[index]) * strength
                            refined.data[index] = min(1, max(0, blended))
                        }
                        mask = refined
                    }
                }
            } catch {
                FaceSlimLog.write("Matting refinement fallback: \(error)")
            }
        }

        return Poisson.seamlessClone(warpedROI: warpedROI, frame: frame, mask: mask, roi: roi)
    }

    // MARK: - Teeth hint (preview only)

    /// `teeth_hint_rois(frame, faces)`
    public func teethHintROIs(_ frame: Image, faces: [DetectedFace]) -> [(roi: ROI, mask: FloatImage)] {
        guard let parser = parser, !faces.isEmpty else { return [] }
        var hints: [(roi: ROI, mask: FloatImage)] = []
        for (index, face) in faces.enumerated() {
            let roi = ControlPoints.computeROI(landmarks: face.landmarks,
                                               frameWidth: frame.width,
                                               frameHeight: frame.height,
                                               padRatio: 0.30)
            let region = frame.cropped(roi)
            if region.isEmpty { continue }
            do {
                let parsing = try parser.parse(region)
                if let mask = Effects.teethTargetMask(parsing, feather: 5), mask.maximum >= 0.01 {
                    hints.append((roi, mask))
                }
            } catch {
                FaceSlimLog.write("Teeth hint mask error face \(index): \(error)")
            }
        }
        return hints
    }

    // MARK: - Main entry point

    /// Port of `warp(frame, faces, params)`.
    public func warp(_ frame: Image, faces: [DetectedFace], params: Params) -> Image {
        var result = frame

        // Decide the optical-flow keyframe at frame level, not per face.
        var hasAnyWarp = false
        for (index, face) in faces.enumerated() {
            let faceParams = params.forFace(index)
            let set = ControlPoints.compute(landmarks: face.landmarks,
                                            params: faceParams,
                                            blendshapes: face.blendshapes)
            if set.isWarpWorthwhile {
                hasAnyWarp = true
                break
            }
        }

        var usedFlowThisFrame = false
        if hasAnyWarp, let propagator = flowPropagator {
            if !propagator.shouldComputeFull() {
                let gray = ColorConvert.rgbToGrayBytes(result)
                if let propagated = propagator.propagate(gray: gray,
                                                         width: result.width,
                                                         height: result.height,
                                                         originalFrame: result) {
                    result = propagated
                    usedFlowThisFrame = true
                }
            }
        }

        let preWarp: Image? = (hasAnyWarp && !usedFlowThisFrame && flowPropagator != nil)
            ? result : nil

        for (index, face) in faces.enumerated() {
            let faceParams = params.forFace(index)
            let cacheIndex = min(index, caches.count - 1)
            if cacheIndex < 0 { break }

            // Stale parsing/masks from a prior frame must never be reused. The
            // TPS grid caches survive because their keys encode the geometry.
            caches[cacheIndex].clearFrameDependent()

            let set = ControlPoints.compute(landmarks: face.landmarks,
                                            params: faceParams,
                                            blendshapes: face.blendshapes)
            let hasWarp = set.isWarpWorthwhile

            if hasWarp && !usedFlowThisFrame {
                let backgroundProtect = faceParams["bg_protect"]
                if backgroundProtect > 0 {
                    result = warpWithROI(result,
                                         landmarks: face.landmarks,
                                         set: set,
                                         params: faceParams,
                                         cache: &caches[cacheIndex],
                                         backgroundProtect: backgroundProtect,
                                         faceIndex: index)
                } else {
                    result = warpFullFrame(result,
                                           set: set,
                                           params: faceParams,
                                           cache: &caches[cacheIndex])
                }
            }

            result = applyPostWarpEffects(result,
                                          landmarks: face.landmarks,
                                          params: faceParams,
                                          cache: &caches[cacheIndex],
                                          faceIndex: index)
        }

        // Store the keyframe only after every face has been warped.
        if let preWarp = preWarp, hasAnyWarp, !usedFlowThisFrame, let propagator = flowPropagator {
            let gray = ColorConvert.rgbToGrayBytes(preWarp)
            propagator.storeKeyframe(gray: gray,
                                     width: preWarp.width,
                                     height: preWarp.height,
                                     warped: result,
                                     original: preWarp)
        }

        return applyPostStage(original: frame, processed: result, faces: faces, params: params)
    }

    /// The parsing-based beautification block. Order is fixed and load-bearing.
    private func applyPostWarpEffects(_ frame: Image,
                                      landmarks: [Point2],
                                      params: Params,
                                      cache: inout FaceCache,
                                      faceIndex: Int) -> Image {
        let skinSmooth = params["skin_smooth"]
        let teethWhiten = params["teeth_whiten"]
        let eyeSharpen = params["eye_sharpen"]
        let skinToneEven = params["skin_tone_even"]
        let lipColor = params["lip_color"]
        let underEye = params["under_eye"]
        let hairHue = params["hair_hue"]
        let hairSaturation = params["hair_saturation"]
        let hairDensity = params["hair_density"]
        let blush = params["blush"]
        let lipGloss = params["lip_gloss"]
        let eyeShadow = params["eye_shadow"]

        let needsParsing = (skinSmooth > 0 || teethWhiten > 0 || eyeSharpen > 0
            || skinToneEven > 0 || lipColor > 0 || underEye > 0
            || hairHue > 0 || hairSaturation > 0 || hairDensity > 0
            || blush > 0 || lipGloss > 0 || eyeShadow > 0)
        guard needsParsing, let parser = parser else { return frame }

        var result = frame
        do {
            let roi = cache.roiBounds ?? ControlPoints.computeROI(landmarks: landmarks,
                                                                  frameWidth: frame.width,
                                                                  frameHeight: frame.height,
                                                                  padRatio: 0.30)
            cache.roiBounds = roi
            var region = result.cropped(roi)
            if region.isEmpty { return frame }

            let parsing: LabelImage
            if let cached = cache.parsingROI,
               cached.width == region.width, cached.height == region.height {
                parsing = cached
            } else {
                parsing = try parser.parse(region)
                cache.parsingROI = parsing
            }

            /// The skin mask is shared by smoothing and tone evening; the
            /// smoother is applied only on first computation, as in the Python.
            func skinMask(applySmoother: Bool) -> FloatImage {
                if let cached = cache.skinMaskROI,
                   cached.width == region.width, cached.height == region.height {
                    return cached
                }
                var mask = parser.mask(parsing, labels: ParseLabelSet.skinSmooth, feather: 5)
                if applySmoother, let smoother = maskSmoother {
                    mask = smoother.smooth(mask, faceIndex: faceIndex)
                }
                cache.skinMaskROI = mask
                return mask
            }

            if skinSmooth > 0 {
                region = Effects.skinSmoothing(region,
                                               skinMask: skinMask(applySmoother: true),
                                               strength: skinSmooth)
            }
            if skinToneEven > 0 {
                region = Effects.skinToneEven(region,
                                              skinMask: skinMask(applySmoother: false),
                                              strength: skinToneEven)
            }
            if teethWhiten > 0 {
                region = Effects.teethWhitening(region, parsing: parsing, strength: teethWhiten)
            }
            if eyeSharpen > 0 {
                region = Effects.eyeSharpen(region, parsing: parsing, strength: eyeSharpen)
            }
            if lipColor > 0 {
                region = Effects.lipColor(region, parsing: parsing, strength: lipColor)
            }
            if underEye > 0 {
                let mask = Effects.underEyeMask(landmarks: landmarks,
                                                roi: roi,
                                                width: region.width,
                                                height: region.height,
                                                parsing: parsing)
                region = Effects.skinSmoothing(region, skinMask: mask, strength: underEye)
            }
            if hairHue > 0 || hairSaturation > 0 || hairDensity > 0 {
                region = Effects.hairControls(region,
                                              parsing: parsing,
                                              hueShift: hairHue,
                                              saturation: hairSaturation,
                                              density: hairDensity)
            }
            if blush > 0 {
                let mask = Effects.blushMask(landmarks: landmarks,
                                             roi: roi,
                                             width: region.width,
                                             height: region.height)
                region = Effects.colorOverlay(region, mask: mask,
                                              color: (255, 130, 150),
                                              opacity: Double(blush) * 0.28)
            }
            if lipGloss > 0 {
                region = Effects.lipGloss(region, parsing: parsing, strength: lipGloss)
            }
            if eyeShadow > 0 {
                let mask = Effects.eyeShadowMask(parsing)
                region = Effects.colorOverlay(region, mask: mask,
                                              color: (112, 92, 160),
                                              opacity: Double(eyeShadow) * 0.22)
            }

            result.paste(region, at: roi)
        } catch {
            FaceSlimLog.write("Post-warp effects error face \(faceIndex): \(error)")
            return frame
        }
        return result
    }

    // MARK: - Post-stage

    /// `_face_restore_mask`
    private func faceRestoreMask(_ roiRGB: Image,
                                 landmarks: [Point2],
                                 roi: ROI,
                                 faceIndex: Int) -> FloatImage {
        if let parser = parser {
            do {
                let parsing = try parser.parse(roiRGB)
                var mask = parser.mask(parsing, labels: ParseLabelSet.faceMask, feather: 17)
                if let smoother = maskSmoother {
                    mask = smoother.smooth(mask, faceIndex: faceIndex)
                }
                return mask.clipped(0, 1)
            } catch {
                FaceSlimLog.write("Post-stage parsing fallback: \(error)")
            }
        }
        let fallback = ControlPoints.faceMask(landmarks: landmarks,
                                              width: roiRGB.width,
                                              height: roiRGB.height,
                                              backgroundProtect: 70,
                                              roiOffset: Point2(Double(roi.x1), Double(roi.y1)))
        return (fallback ?? FloatImage(width: roiRGB.width, height: roiRGB.height, fill: 1))
            .clipped(0, 1)
    }

    /// `_apply_face_restoration_post_stage`
    private func applyFaceRestoration(_ frame: Image,
                                      faces: [DetectedFace],
                                      params: Params) -> Image {
        if faces.isEmpty { return frame }
        let strength = max(0.0, min(1.0, Double(params.value("post_stage_strength", default: 50)) / 100.0))
        let fidelity = max(0.0, min(1.0, Double(params.value("post_stage_fidelity", default: 70)) / 100.0))
        // Higher fidelity keeps more original pixels.
        let blendStrength = strength * (1.0 - fidelity * 0.75)
        if blendStrength <= 0.01 { return frame }

        guard let restorer = try? restorerInstance() else { return frame }

        var result = frame
        for (index, face) in faces.enumerated() {
            let roi = ControlPoints.computeROI(landmarks: face.landmarks,
                                               frameWidth: result.width,
                                               frameHeight: result.height,
                                               padRatio: 0.36)
            let region = result.cropped(roi)
            if region.isEmpty { continue }

            var restored = restorer.restore(region)
            if restored.width != region.width || restored.height != region.height {
                restored = Resize.resize(restored, width: region.width, height: region.height,
                                         interpolation: .cubic)
            }
            let mask = faceRestoreMask(region, landmarks: face.landmarks, roi: roi, faceIndex: index)

            var blended = Image(width: region.width, height: region.height)
            for pixel in 0..<(region.width * region.height) {
                let alpha = Float(Double(mask.data[pixel]) * blendStrength)
                let base = pixel * Image.channels
                for channel in 0..<Image.channels {
                    blended.data[base + channel] = clampToByte(
                        Float(restored.data[base + channel]) * alpha
                            + Float(region.data[base + channel]) * (1 - alpha))
                }
            }
            result.paste(blended, at: roi)
        }
        return result
    }

    private func restorerInstance() throws -> FaceRestorationPostStage {
        if let existing = faceRestorer { return existing }
        let created = try FaceRestorationPostStage(onnxProvider: onnxProvider)
        faceRestorer = created
        return created
    }

    private func upscalerInstance() throws -> UpscalePostStage {
        if let existing = upscaler { return existing }
        let created = try UpscalePostStage(onnxProvider: onnxProvider)
        upscaler = created
        return created
    }

    /// `apply_post_stage`
    public func applyPostStage(original: Image,
                               processed: Image,
                               faces: [DetectedFace],
                               params: Params) -> Image {
        let modelKey = postStageModelKey(params.postStageModel)
        if modelKey == postStageOff { return processed }

        var result = processed
        let models = postStageModelKeys(modelKey)
        do {
            if models.contains("gfpgan_1.4") {
                result = applyFaceRestoration(result, faces: faces, params: params)
            }
            if models.contains("real_esrgan_x2") {
                let tile = params.value("post_stage_tile", default: 512)
                result = try upscalerInstance().upscale(result, tileSize: tile == 0 ? 512 : tile)
            }
        } catch {
            Runtime.logRenderEvent(
                kind: "post_stage_failed",
                message: "\(error)",
                context: [
                    "post_stage_model": .string(modelKey),
                    "original_shape": .array([.int(original.height), .int(original.width)]),
                    "processed_shape": .array([.int(processed.height), .int(processed.width)])
                ])
            FaceSlimLog.write("Post-stage failed: \(error)")
        }
        return result
    }

    /// `warp_single_image(frame_rgb, params)`
    public func warpSingleImage(_ frame: Image, params: Params) -> (image: Image, faces: [DetectedFace]) {
        let faces = detect(frame)
        if faces.isEmpty {
            let result = applyPostStage(original: frame, processed: frame, faces: [], params: params)
            return (result, [])
        }
        return (warp(frame, faces: faces, params: params), faces)
    }

    /// `close()`
    public func close() {
        detector?.close()
        detector = nil
        parser?.clearCache()
        matter?.clearCache()
    }
}
