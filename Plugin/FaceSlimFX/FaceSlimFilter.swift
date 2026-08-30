// FaceSlimFilter.swift — the Final Cut Pro / Motion effect.
//
// FxPlug 4 runs plug-ins out of process over XPC. Frames arrive as FxImageTile
// backed by an IOSurface, parameters are read through FxParameterRetrievalAPI,
// and the host may render frames in any order and several at once.
//
// That last point drives the whole design: the engine runs in `.image` mode, so
// the One-Euro landmark filter, the temporal mask EMA, and the optical-flow
// propagator are all nil, exactly as they are in the Python's image path.
// Rendering frame 100 gives the same pixels whether or not frame 99 was
// rendered first, which is what scrubbing and background rendering require.
//
// This file is built by the Xcode project in this directory, not by SwiftPM:
// the FxPlug SDK ships with Motion and cannot be vendored. See README.md.

import Foundation
import FaceSlimCore

#if canImport(FxPlug)
import FxPlug
import Metal
import CoreVideo

@objc(FaceSlimFilter)
public class FaceSlimFilter: NSObject, FxTileableEffect {

    private let apiManager: PROAPIAccessing

    /// One engine per plug-in instance. It holds the parsing session and model
    /// handles, which are expensive to build and safe to reuse across frames
    /// precisely because image mode carries no frame-to-frame state.
    private var engine: FaceWarpEngine?
    private var engineMaxFaces = 0
    private var engineParserModel = ""
    private var engineProvider = ""

    @objc(initWithAPIManager:)
    public init(apiManager: PROAPIAccessing) {
        self.apiManager = apiManager
        super.init()
        FaceSlimAppleKit.install()
    }

    // MARK: - Plug-in description

    public func properties(_ properties: AutoreleasingUnsafeMutablePointer<NSDictionary?>) throws {
        properties.pointee = [
            // The pipeline needs the whole frame: a face ROI, its parsing mask,
            // and the TPS anchors all reach well outside any one tile.
            kFxPropertyKey_MayRemapTime: false,
            kFxPropertyKey_PixelTransformSupport: kFxPixelTransform_ScaleTranslate,
            kFxPropertyKey_VariesWhenParamsAreStatic: false,
            kFxPropertyKey_SupportedRenderProperties: kFxRenderProperty_RequiresFullFrame
        ] as NSDictionary
    }

    // MARK: - Parameters

    public func addParameters() throws {
        guard let parameterAPI = apiManager.api(for: FxParameterCreationAPI_v5.self)
                as? FxParameterCreationAPI_v5 else {
            throw NSError(domain: "FaceSlim", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "No parameter creation API"])
        }

        // Sliders, grouped exactly as the desktop UI groups them. The catalog
        // is the single source of truth; adding a slider there adds it here.
        for group in SliderGroup.allCases {
            parameterAPI.startParameterSubGroup(
                group.rawValue,
                parameterID: ParameterID.group(for: group),
                parameterFlags: FxParameterFlags(kFxParameterFlag_DEFAULT))

            for (index, slider) in UICatalog.sliders.enumerated() where slider.group == group {
                parameterAPI.addFloatSlider(
                    withName: slider.label,
                    parameterID: ParameterID.slider(at: index),
                    defaultValue: Double(slider.defaultValue),
                    parameterMin: Double(slider.minimum),
                    parameterMax: Double(slider.maximum),
                    sliderMin: Double(slider.minimum),
                    sliderMax: Double(slider.maximum),
                    delta: 1.0,
                    parameterFlags: FxParameterFlags(kFxParameterFlag_DEFAULT))
            }
            parameterAPI.endParameterSubGroup()
        }

        // Post-stage model, as a popup in the catalog's declared order.
        parameterAPI.addPopupMenu(
            withName: "Post-Stage",
            parameterID: ParameterID.postStageModel,
            defaultValue: 0,
            menuEntries: postStageOptionsOrdered.map { $0.label } as NSArray,
            parameterFlags: FxParameterFlags(kFxParameterFlag_DEFAULT))

        parameterAPI.addIntSlider(
            withName: "Max Faces",
            parameterID: ParameterID.maximumFaces,
            defaultValue: 1,
            parameterMin: Int32(UICatalog.minimumFaces),
            parameterMax: Int32(UICatalog.maximumFaces),
            sliderMin: Int32(UICatalog.minimumFaces),
            sliderMax: Int32(UICatalog.maximumFaces),
            delta: 1,
            parameterFlags: FxParameterFlags(kFxParameterFlag_DEFAULT))

        parameterAPI.addPopupMenu(
            withName: "Parser Model",
            parameterID: ParameterID.parserModel,
            defaultValue: 0,
            menuEntries: ModelRegistry.parserModelsOrdered.map { $0.label } as NSArray,
            parameterFlags: FxParameterFlags(kFxParameterFlag_DEFAULT))

        parameterAPI.addToggleButton(
            withName: "AI Disclosure Watermark",
            parameterID: ParameterID.disclosureWatermark,
            defaultValue: false,
            parameterFlags: FxParameterFlags(kFxParameterFlag_DEFAULT))
    }

    /// Reads every parameter at `time` into the params object the pipeline uses.
    private func readParams(at time: CMTime) -> (params: Params,
                                                 maxFaces: Int,
                                                 parserModel: String,
                                                 watermark: Bool) {
        var params = UICatalog.defaultParams()
        var maxFaces = 1
        var parserModel = ModelRegistry.defaultParserModel
        var watermark = false

        guard let retrieval = apiManager.api(for: FxParameterRetrievalAPI_v6.self)
                as? FxParameterRetrievalAPI_v6 else {
            return (params, maxFaces, parserModel, watermark)
        }

        for (index, slider) in UICatalog.sliders.enumerated() {
            var value: Double = Double(slider.defaultValue)
            retrieval.getFloatValue(&value, fromParm: ParameterID.slider(at: index), at: time)
            // The pipeline clamps the same way the CLI does.
            params[slider.key] = max(slider.minimum, min(slider.maximum, Int(value.rounded())))
        }

        var postStageIndex: Int32 = 0
        retrieval.getIntValue(&postStageIndex, fromParm: ParameterID.postStageModel, at: time)
        let clampedPostStage = Int(max(0, min(Int32(postStageOptionsOrdered.count - 1), postStageIndex)))
        params.postStageModel = postStageOptionsOrdered[clampedPostStage].key

        var faces: Int32 = 1
        retrieval.getIntValue(&faces, fromParm: ParameterID.maximumFaces, at: time)
        maxFaces = Int(max(Int32(UICatalog.minimumFaces),
                           min(Int32(UICatalog.maximumFaces), faces)))

        var parserIndex: Int32 = 0
        retrieval.getIntValue(&parserIndex, fromParm: ParameterID.parserModel, at: time)
        let clampedParser = Int(max(0, min(Int32(ModelRegistry.parserModelsOrdered.count - 1),
                                           parserIndex)))
        parserModel = ModelRegistry.parserModelsOrdered[clampedParser].key

        var watermarkValue: Bool = false
        retrieval.getBoolValue(&watermarkValue, fromParm: ParameterID.disclosureWatermark, at: time)
        watermark = watermarkValue

        return (params, maxFaces, parserModel, watermark)
    }

    // MARK: - Render

    public func frameSetup(_ renderInfo: FxRenderInfo,
                           inputWidth: Int,
                           inputHeight: Int,
                           pluginState: AutoreleasingUnsafeMutablePointer<NSData?>) throws {
        // Parameters are read per frame in renderOutput, so nothing is cached
        // here. Doing otherwise would reintroduce cross-frame state.
        pluginState.pointee = NSData()
    }

    public func destinationImageRect(_ destinationImageRect: UnsafeMutablePointer<FxRect>,
                                     sourceImages: [FxImageTile],
                                     destinationImage: FxImageTile,
                                     pluginState: Data?,
                                     at renderTime: CMTime) throws {
        // The effect never changes the frame size in the host: the Real-ESRGAN
        // post-stage doubles resolution internally, and the result is scaled
        // back so Final Cut's timeline geometry is untouched.
        destinationImageRect.pointee = destinationImage.imagePixelBounds
    }

    public func sourceTileRect(_ sourceTileRect: UnsafeMutablePointer<FxRect>,
                               sourceImageIndex: UInt,
                               sourceImages: [FxImageTile],
                               destinationTileRect: FxRect,
                               destinationImage: FxImageTile,
                               pluginState: Data?,
                               at renderTime: CMTime) throws {
        // Always request the whole frame; see `properties`.
        sourceTileRect.pointee = sourceImages[Int(sourceImageIndex)].imagePixelBounds
    }

    public func renderOutput(_ outputTile: FxImageTile,
                             sourceTiles: [FxImageTile],
                             pluginState: Data?,
                             at renderTime: CMTime) throws {
        guard let sourceTile = sourceTiles.first else { return }

        let settings = readParams(at: renderTime)

        // Nothing enabled: pass the frame through untouched rather than paying
        // for a detect + round trip.
        if !hasEffectiveProcessing(settings.params) && !settings.watermark {
            try FxImageTileBridge.copy(from: sourceTile, to: outputTile)
            return
        }

        guard var frame = FxImageTileBridge.makeImage(from: sourceTile) else {
            try FxImageTileBridge.copy(from: sourceTile, to: outputTile)
            return
        }

        let engine = self.engine(maxFaces: settings.maxFaces,
                                 parserModel: settings.parserModel)
        let (processed, _) = engine.warpSingleImage(frame, params: settings.params)
        frame = Compare.applyDisclosureWatermark(processed, enabled: settings.watermark)

        // The Real-ESRGAN post-stage doubles the frame; scale back so the host
        // geometry is unchanged.
        if frame.width != sourceTile.imagePixelBounds.width
            || frame.height != sourceTile.imagePixelBounds.height {
            frame = Resize.resize(frame,
                                  width: Int(sourceTile.imagePixelBounds.width),
                                  height: Int(sourceTile.imagePixelBounds.height),
                                  interpolation: .area)
        }

        try FxImageTileBridge.write(frame, to: outputTile)
    }

    /// Rebuilds the engine only when a setting it was constructed with changes.
    private func engine(maxFaces: Int, parserModel: String) -> FaceWarpEngine {
        let provider = defaultONNXProvider
        if let existing = engine,
           engineMaxFaces == maxFaces,
           engineParserModel == parserModel,
           engineProvider == provider {
            return existing
        }
        engine?.close()
        let created = FaceWarpEngine(mode: .image,
                                     maximumFaces: maxFaces,
                                     parserModel: parserModel,
                                     onnxProvider: provider)
        engine = created
        engineMaxFaces = maxFaces
        engineParserModel = parserModel
        engineProvider = provider
        return created
    }

    deinit {
        engine?.close()
    }
}
#endif
