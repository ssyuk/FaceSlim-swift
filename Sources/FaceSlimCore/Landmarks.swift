// Landmarks.swift — 1:1 port of the index tables in faceslim/pipeline.py:48-83
// plus the CelebAMask-HQ parsing labels from faceslim/models.py:129-154.
//
// Indices address the MediaPipe Face Mesh 478-point topology. Points 468-477
// are the iris refinement landmarks, which only exist because the landmarker
// runs with refine_landmarks; anything that must exclude them slices to
// `min(468, count)`, exactly as the Python does.

import Foundation

public enum Landmarks {

    /// Ordered face-oval contour. Used both as TPS control points and, via
    /// `faceOval`, as the polygon for the landmark-fallback face mask.
    public static let jawContour: [Int] = [
        10, 338, 297, 332, 284, 251, 389, 356, 454, 323, 361, 288,
        397, 365, 379, 378, 400, 377, 152, 148, 176, 149, 150, 136,
        172, 58, 132, 93, 234, 127, 162, 21, 54, 103, 67, 109
    ]

    public static let leftCheek: [Int] = [330, 329, 328, 326, 427, 411, 376, 352, 345, 372, 383, 353]
    public static let rightCheek: [Int] = [101, 100, 99, 97, 207, 187, 147, 123, 116, 143, 156, 124]

    public static let chin: [Int] = [152, 148, 176, 149, 150, 136, 172, 58, 132, 377, 378, 400, 379, 365, 397]

    public static let leftJaw: [Int] = [454, 323, 361, 288, 397, 365, 379, 378, 400]
    public static let rightJaw: [Int] = [234, 93, 132, 58, 172, 136, 150, 149, 176]

    public static let noseBridge: [Int] = [6, 197, 195, 5, 4, 1, 19, 94, 2]
    public static let forehead: [Int] = [10, 338, 297, 109, 67, 103, 54, 21, 162, 127]
    public static let faceCenter: [Int] = [1, 4, 5, 6, 168, 197, 195]

    public static let leftEyeBrow: [Int] = [336, 296, 334, 293, 300, 276, 283, 282, 295, 285]
    public static let rightEyeBrow: [Int] = [107, 66, 105, 63, 70, 46, 53, 52, 65, 55]

    public static let noseTip: [Int] = [1, 2, 98, 327, 168]

    /// Nose side landmarks used by the horizontal nose-slim warp. The bridge
    /// centreline is deliberately excluded — those act as anchors.
    public static let noseSides: [Int] = [
        48, 64, 98, 327, 278, 294,
        129, 358, 236, 456, 198, 420, 131, 360
    ]

    // ── Eyes ──────────────────────────────────────────────────────────────
    public static let leftEyeContour: [Int] = [362, 385, 387, 263, 373, 380, 374, 386, 388, 466, 249, 390]
    public static let rightEyeContour: [Int] = [33, 160, 158, 133, 153, 144, 145, 159, 157, 246, 7, 161]
    public static let leftIrisCenter: [Int] = [468]
    public static let rightIrisCenter: [Int] = [473]

    // ── Lips ──────────────────────────────────────────────────────────────
    // Corner landmarks 61 and 291 are shared between the upper and lower
    // contours; they appear only in the upper set so the TPS solve never sees
    // duplicate control points (a duplicate makes the kernel matrix singular).
    public static let upperLipOuter: [Int] = [61, 185, 40, 39, 37, 0, 267, 269, 270, 409, 291]
    public static let lowerLipOuter: [Int] = [146, 91, 181, 84, 17, 314, 405, 321, 375]
    public static let upperLipInner: [Int] = [78, 191, 80, 81, 82, 13, 312, 311, 310, 415, 308]
    public static let lowerLipInner: [Int] = [95, 88, 178, 87, 14, 317, 402, 318, 324]

    /// Mouth-corner groups dampened by the expression-neutralize warp.
    public static let leftMouthFrown: [Int] = [61, 146, 91, 181]
    public static let rightMouthFrown: [Int] = [291, 375, 321, 405]

    /// `FACE_OVAL = JAW_CONTOUR`
    public static var faceOval: [Int] { jawContour }

    /// Landmarks beyond this index are iris refinement points.
    public static let faceMeshPointCount = 468
}

// MARK: - Face parsing labels (CelebAMask-HQ, 19 classes)

/// Port of the `PARSE_*` constants in models.py. Kept next to the landmark
/// tables because every consumer needs both; `Docs/PORTING.md` records the
/// module move.
public enum ParseLabel {
    public static let background = 0
    public static let skin = 1
    public static let leftBrow = 2
    public static let rightBrow = 3
    public static let leftEye = 4
    public static let rightEye = 5
    public static let glasses = 6
    public static let leftEar = 7
    public static let rightEar = 8
    public static let earring = 9
    public static let nose = 10
    public static let mouth = 11
    public static let upperLip = 12
    public static let lowerLip = 13
    public static let neck = 14
    public static let necklace = 15
    public static let cloth = 16
    public static let hair = 17
    public static let hat = 18

    /// Number of classes the BiSeNet head emits.
    public static let classCount = 19
}

public enum ParseLabelSet {

    /// Labels that constitute the "face surface" for warp masking.
    public static let faceMask: Set<Int> = [
        ParseLabel.skin, ParseLabel.leftBrow, ParseLabel.rightBrow,
        ParseLabel.leftEye, ParseLabel.rightEye, ParseLabel.glasses,
        ParseLabel.nose, ParseLabel.mouth, ParseLabel.upperLip, ParseLabel.lowerLip
    ]

    /// Skin smoothing targets skin only — never eyes, lips, or brows.
    public static let skinSmooth: Set<Int> = [ParseLabel.skin]

    /// Eye sharpening covers both eyes and both brows.
    public static let eyeSharpen: Set<Int> = [
        ParseLabel.leftEye, ParseLabel.rightEye, ParseLabel.leftBrow, ParseLabel.rightBrow
    ]

    public static let lips: Set<Int> = [ParseLabel.upperLip, ParseLabel.lowerLip]

    /// Dilated to form the procedural eye-shadow mask.
    public static let eyeShadowSource: Set<Int> = [
        ParseLabel.leftBrow, ParseLabel.rightBrow, ParseLabel.leftEye, ParseLabel.rightEye
    ]
}
