// ParameterIDs.swift — the FxPlug parameter ID scheme.
//
// FxPlug identifies every parameter by a UInt32 that Final Cut and Motion store
// inside the user's project. An ID must therefore never change meaning: doing
// so silently remaps the settings of every project already using the plug-in.
//
// IDs are derived from the position of each entry in `UICatalog.sliders`, which
// is documented as append-only, and are offset from a base so the non-slider
// controls can occupy their own block.

import Foundation
import FaceSlimCore

public enum ParameterID {

    /// Sliders occupy [sliderBase, sliderBase + count).
    public static let sliderBase: UInt32 = 1000

    /// Non-slider controls get a separate block so adding a slider can never
    /// collide with them.
    public static let postStageModel: UInt32 = 2000
    public static let maximumFaces: UInt32 = 2001
    public static let parserModel: UInt32 = 2002
    public static let onnxProvider: UInt32 = 2003
    public static let disclosureWatermark: UInt32 = 2004

    /// Group headings, which FxPlug needs IDs for as well.
    public static let groupFaceReshaping: UInt32 = 3000
    public static let groupAIBeauty: UInt32 = 3001
    public static let groupQuality: UInt32 = 3002

    public static func group(for group: SliderGroup) -> UInt32 {
        switch group {
        case .faceReshaping: return groupFaceReshaping
        case .aiBeauty: return groupAIBeauty
        case .quality: return groupQuality
        }
    }

    /// The ID for a slider, by catalog position.
    public static func slider(at index: Int) -> UInt32 {
        return sliderBase + UInt32(index)
    }

    /// The ID for a slider, by params key.
    public static func slider(forKey key: String) -> UInt32? {
        guard let index = UICatalog.sliders.firstIndex(where: { $0.key == key }) else {
            return nil
        }
        return slider(at: index)
    }

    /// The params key a slider ID refers to.
    public static func key(forSlider identifier: UInt32) -> String? {
        guard identifier >= sliderBase else { return nil }
        let index = Int(identifier - sliderBase)
        guard index < UICatalog.sliders.count else { return nil }
        return UICatalog.sliders[index].key
    }
}
