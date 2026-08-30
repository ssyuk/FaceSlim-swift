// Compare.swift — 1:1 port of `compose_compare_frame`,
// `apply_disclosure_watermark`, and `draw_landmarks`.
//
// The Catppuccin palette values are given in RGB order because every frame in
// the pipeline is RGB; the Python passes the same literals to OpenCV calls on
// RGB buffers.

import Foundation

public enum Compare {

    // Palette, matching the Python literals.
    static let mauve: (UInt8, UInt8, UInt8) = (203, 166, 247)
    static let green: (UInt8, UInt8, UInt8) = (166, 227, 161)
    static let yellow: (UInt8, UInt8, UInt8) = (249, 226, 175)
    static let red: (UInt8, UInt8, UInt8) = (243, 139, 168)
    static let blue: (UInt8, UInt8, UInt8) = (137, 180, 250)
    static let surface: (UInt8, UInt8, UInt8) = (30, 30, 46)
    static let crust: (UInt8, UInt8, UInt8) = (17, 17, 27)
    static let textColor: (UInt8, UInt8, UInt8) = (205, 214, 244)

    /// `compose_compare_frame`
    public static func composeCompareFrame(original: Image,
                                           processed: Image,
                                           mode: CompareMode) -> Image {
        var reference = original
        if original.width != processed.width || original.height != processed.height {
            reference = Resize.resize(original,
                                      width: processed.width,
                                      height: processed.height,
                                      interpolation: .cubic)
        }

        switch mode {
        case .none:
            return processed

        case .sideBySide:
            var out = Image(width: reference.width + processed.width, height: processed.height)
            out.paste(reference, x: 0, y: 0)
            out.paste(processed, x: reference.width, y: 0)
            return out

        case .split:
            let width = reference.width
            let height = reference.height
            let splitX = max(1, min(width - 1, width / 2))
            var out = processed
            for y in 0..<height {
                for x in 0..<splitX {
                    let pixel = reference.pixel(x: x, y: y)
                    out.setPixel(x: x, y: y, r: pixel.r, g: pixel.g, b: pixel.b)
                }
            }
            Draw.line(&out, x0: splitX, y0: 0, x1: splitX, y1: height,
                      color: mauve, thickness: 3)
            return out
        }
    }

    /// `apply_disclosure_watermark` — the "AI modified" badge.
    ///
    /// Needs a drawing backend for the text. Without one the badge plate is
    /// still drawn, so the disclosure remains visible; the omission is logged
    /// rather than silently dropping the disclosure entirely.
    public static func applyDisclosureWatermark(_ frame: Image, enabled: Bool = true) -> Image {
        if !enabled { return frame }
        var out = frame
        let text = "AI modified"
        let width = frame.width
        let height = frame.height

        let scale = max(0.45, Double(min(width, height)) / 900.0)
        let thickness = max(1, Int((scale * 2).rounded()))
        let padding = max(6, Int(8 * scale))

        let metrics = Platform.drawing?.textSize(text, scale: scale, thickness: thickness)
            ?? (width: Int(Double(text.count) * 11 * scale), height: Int(16 * scale), baseline: 4)

        let x1 = max(0, width - metrics.width - padding * 2 - 10)
        let y1 = max(0, height - metrics.height - metrics.baseline - padding * 2 - 10)

        // `overlay = out.copy(); rectangle(overlay, ...); addWeighted(overlay, 0.68, out, 0.32, 0)`
        var overlay = out
        Draw.fillRectangle(&overlay, x0: x1, y0: y1, x1: width - 10, y1: height - 10, color: crust)
        for index in out.data.indices {
            out.data[index] = clampToByte(Float(overlay.data[index]) * 0.68
                + Float(out.data[index]) * 0.32)
        }

        if let drawing = Platform.drawing {
            drawing.drawText(text,
                             into: &out,
                             originX: x1 + padding,
                             originY: height - 10 - padding - metrics.baseline,
                             scale: scale,
                             thickness: thickness,
                             color: textColor)
        } else {
            FaceSlimLog.write("Watermark plate drawn without text: no drawing backend registered")
        }
        return out
    }

    /// `draw_landmarks` — the preview overlay.
    public static func drawLandmarks(_ frame: Image,
                                     faces: [DetectedFace],
                                     showConfidence: Bool = false,
                                     showLandmarks: Bool = true) -> Image {
        var overlay = frame

        let groups: [([Int], (UInt8, UInt8, UInt8))] = [
            (Landmarks.leftJaw, green),
            (Landmarks.rightJaw, green),
            (Landmarks.leftCheek, yellow),
            (Landmarks.rightCheek, yellow),
            (Landmarks.chin, red),
            (Landmarks.noseTip, blue)
        ]

        for (faceIndex, face) in faces.enumerated() {
            if showLandmarks {
                for (group, color) in groups {
                    let points = group.filter { $0 < face.landmarks.count }
                        .map { face.landmarks[$0] }
                    for point in points {
                        Draw.fillCircle(&overlay,
                                        centerX: Int(point.x), centerY: Int(point.y),
                                        radius: 2, color: color)
                    }
                    for index in 0..<max(0, points.count - 1) {
                        Draw.line(&overlay,
                                  x0: Int(points[index].x), y0: Int(points[index].y),
                                  x1: Int(points[index + 1].x), y1: Int(points[index + 1].y),
                                  color: color, thickness: 1)
                    }
                }
            }

            if showConfidence, let drawing = Platform.drawing, !face.landmarks.isEmpty {
                let meanX = face.landmarks.reduce(0.0) { $0 + $1.x } / Double(face.landmarks.count)
                let minY = face.landmarks.map { $0.y }.min() ?? 0
                let color: (UInt8, UInt8, UInt8) = face.confidence > 0.7
                    ? green
                    : (face.confidence > 0.4 ? yellow : red)
                let label = "Face \(faceIndex + 1): \(Int((face.confidence * 100).rounded()))%"
                drawing.drawText(label,
                                 into: &overlay,
                                 originX: Int(meanX) - 50,
                                 originY: Int(minY) - 15,
                                 scale: 0.5,
                                 thickness: 1,
                                 color: color)
            }
        }

        // `cv2.addWeighted(ov, 0.7, frame, 0.3, 0)`
        var out = Image(width: frame.width, height: frame.height)
        for index in out.data.indices {
            out.data[index] = clampToByte(Float(overlay.data[index]) * 0.7
                + Float(frame.data[index]) * 0.3)
        }
        return out
    }
}
