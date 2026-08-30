// ControlPoints.swift — 1:1 port of `FaceWarpEngine._compute_control_points`.
//
// Builds the source/target pairs that drive the TPS warp. The structure is:
//
//   1. radial slimming toward the face centre  (jaw, cheeks, chin, width, forehead)
//   2. horizontal-only slimming toward the nose centreline  (nose)
//   3. blendshape-guided expression dampening  (brows, mouth corners)
//   4. radial eye enlargement from the iris
//   5. directional lip plumping from the lip centre
//   6. identity anchors on landmarks that must not move
//   7. identity anchors well outside the face, to pin the background
//
// Anchors matter: without them the spline's affine tail is free to translate
// the whole frame.

import Foundation

/// One detected face: landmarks in pixel coordinates, a confidence, and the
/// MediaPipe blendshape scores.
public struct DetectedFace {
    public var landmarks: [Point2]
    public var confidence: Double
    public var blendshapes: [String: Double]

    public init(landmarks: [Point2], confidence: Double, blendshapes: [String: Double] = [:]) {
        self.landmarks = landmarks
        self.confidence = confidence
        self.blendshapes = blendshapes
    }
}

/// `blend_score(blendshapes, *names)` — the max over the named scores.
public func blendScore(_ blendshapes: [String: Double], _ names: String...) -> Double {
    var best = 0.0
    var found = false
    for name in names {
        if let value = blendshapes[name] {
            best = found ? Swift.max(best, value) : value
            found = true
        }
    }
    return found ? best : 0.0
}

/// `scale_faces_for_frame` — rescales landmarks when the preview was processed
/// at a different resolution than the frame being drawn.
public func scaleFaces(_ faces: [DetectedFace],
                       from source: (height: Int, width: Int),
                       to target: (height: Int, width: Int)) -> [DetectedFace] {
    if faces.isEmpty { return faces }
    if source.height <= 0 || source.width <= 0 { return faces }
    if source.height == target.height && source.width == target.width { return faces }
    let scaleX = Double(target.width) / Double(source.width)
    let scaleY = Double(target.height) / Double(source.height)
    return faces.map { face in
        DetectedFace(landmarks: face.landmarks.map { Point2($0.x * scaleX, $0.y * scaleY) },
                     confidence: face.confidence,
                     blendshapes: face.blendshapes)
    }
}

public struct ControlPointSet {
    public var source: [Point2]
    public var target: [Point2]

    public init(source: [Point2] = [], target: [Point2] = []) {
        self.source = source
        self.target = target
    }

    public var count: Int { return source.count }

    public var displacements: [Point2] {
        return zip(source, target).map { $1 - $0 }
    }

    /// `np.max(np.linalg.norm(tgt - src, axis=1))`
    public var maximumDisplacement: Double {
        var best = 0.0
        for index in source.indices {
            best = Swift.max(best, (target[index] - source[index]).norm)
        }
        return best
    }

    /// The gate the engine uses before bothering to warp.
    public var isWarpWorthwhile: Bool {
        return count >= 4 && maximumDisplacement >= 0.5
    }

    mutating func append(source sourcePoint: Point2, target targetPoint: Point2) {
        source.append(sourcePoint)
        target.append(targetPoint)
    }
}

public enum ControlPoints {

    /// Port of `_compute_control_points`.
    public static func compute(landmarks: [Point2],
                               params: Params,
                               blendshapes: [String: Double] = [:]) -> ControlPointSet {
        var set = ControlPointSet()
        if landmarks.isEmpty { return set }

        // Face centre: the mean of the nose-bridge cluster.
        var centerSum = Point2(0, 0)
        var centerCount = 0
        for index in Landmarks.faceCenter where index < landmarks.count {
            centerSum = centerSum + landmarks[index]
            centerCount += 1
        }
        if centerCount == 0 { return set }
        let center = Point2(centerSum.x / Double(centerCount), centerSum.y / Double(centerCount))

        let jaw = Double(params["jaw"]) / 100.0
        let cheeks = Double(params["cheeks"]) / 100.0
        let chin = Double(params["chin"]) / 100.0
        let faceWidth = Double(params["face_width"]) / 100.0
        let forehead = Double(params["forehead"]) / 100.0
        let nose = Double(params["nose"]) / 100.0
        let neutralize = Double(params["expression_neutralize"]) / 100.0

        /// Radial pull toward the face centre, with an optional vertical bias.
        func shift(_ indices: [Int], _ strength: Double, verticalBias: Double = 0) {
            for index in indices {
                if index >= landmarks.count { continue }
                let point = landmarks[index]
                let vector = center - point
                let distance = vector.norm
                if distance < 1 { continue }
                var displacement = (vector * (1.0 / distance)) * (strength * Swift.min(distance / 100.0, 1.0) * 15.0)
                if verticalBias != 0 {
                    displacement.y += verticalBias * strength * 8.0
                }
                set.append(source: point, target: point + displacement)
            }
        }

        /// Horizontal-only pull toward the nose centreline.
        func shiftHorizontal(_ indices: [Int], _ strength: Double) {
            var sum = 0.0
            var count = 0
            for index in Landmarks.noseTip where index < landmarks.count {
                sum += landmarks[index].x
                count += 1
            }
            if count == 0 { return }
            let noseCenterX = sum / Double(count)
            for index in indices {
                if index >= landmarks.count { continue }
                let point = landmarks[index]
                let dx = noseCenterX - point.x
                set.append(source: point, target: Point2(point.x + dx * strength * 0.3, point.y))
            }
        }

        if abs(jaw) > 0.01 {
            shift(Landmarks.leftJaw, jaw)
            shift(Landmarks.rightJaw, jaw)
        }
        if abs(cheeks) > 0.01 {
            shift(Landmarks.leftCheek, cheeks)
            shift(Landmarks.rightCheek, cheeks)
        }
        if abs(chin) > 0.01 {
            shift(Landmarks.chin, chin * 0.5, verticalBias: -1.0)
        }
        if abs(faceWidth) > 0.01 {
            // `list(set(JAW_CONTOUR) - set(FOREHEAD))` — Python set difference,
            // whose iteration order does not affect the result because every
            // point contributes independently.
            let foreheadSet = Set(Landmarks.forehead)
            let widthIndices = Array(Set(Landmarks.jawContour).subtracting(foreheadSet)).sorted()
            shift(widthIndices, faceWidth)
        }
        if abs(forehead) > 0.01 {
            shift(Landmarks.forehead, forehead * 0.5)
        }
        if abs(nose) > 0.01 {
            shiftHorizontal(Landmarks.noseSides, nose)
        }

        // ── Expression neutralize ─────────────────────────────────────────
        if neutralize > 0.01 && !blendshapes.isEmpty {
            let limit = Swift.min(Landmarks.faceMeshPointCount, landmarks.count)
            var minY = Double.greatestFiniteMagnitude
            var maxY = -Double.greatestFiniteMagnitude
            for index in 0..<limit {
                minY = Swift.min(minY, landmarks[index].y)
                maxY = Swift.max(maxY, landmarks[index].y)
            }
            let faceHeight = Swift.max(24.0, limit > 0 ? maxY - minY : 0)

            func expressionShift(_ indices: [Int], _ dy: Double) {
                if abs(dy) < 0.1 { return }
                for index in indices where index < landmarks.count {
                    let point = landmarks[index]
                    set.append(source: point, target: Point2(point.x, point.y + dy))
                }
            }

            let leftBrowDown = blendScore(blendshapes, "browDownLeft")
            let rightBrowDown = blendScore(blendshapes, "browDownRight")
            let browInnerUp = blendScore(blendshapes, "browInnerUp")
            let leftBrowUp = Swift.max(browInnerUp, blendScore(blendshapes, "browOuterUpLeft"))
            let rightBrowUp = Swift.max(browInnerUp, blendScore(blendshapes, "browOuterUpRight"))

            expressionShift(Landmarks.leftEyeBrow,
                            neutralize * faceHeight * (leftBrowUp * 0.025 - leftBrowDown * 0.030))
            expressionShift(Landmarks.rightEyeBrow,
                            neutralize * faceHeight * (rightBrowUp * 0.025 - rightBrowDown * 0.030))

            let leftFrown = blendScore(blendshapes, "mouthFrownLeft")
            let rightFrown = blendScore(blendshapes, "mouthFrownRight")
            expressionShift(Landmarks.leftMouthFrown,
                            -neutralize * faceHeight * leftFrown * 0.030)
            expressionShift(Landmarks.rightMouthFrown,
                            -neutralize * faceHeight * rightFrown * 0.030)
        }

        // ── Eye enlargement ───────────────────────────────────────────────
        let eyeEnlarge = Double(params["eye_enlarge"]) / 100.0
        if abs(eyeEnlarge) > 0.01 {
            let eyes = [
                (Landmarks.leftEyeContour, Landmarks.leftIrisCenter),
                (Landmarks.rightEyeContour, Landmarks.rightIrisCenter)
            ]
            for (contour, irisIndices) in eyes {
                let valid = contour.filter { $0 < landmarks.count }
                if valid.count < 3 { continue }
                let iris = irisIndices.filter { $0 < landmarks.count }

                let eyeCenter: Point2
                if let irisIndex = iris.first {
                    eyeCenter = landmarks[irisIndex]
                } else {
                    var sum = Point2(0, 0)
                    for index in valid { sum = sum + landmarks[index] }
                    eyeCenter = Point2(sum.x / Double(valid.count), sum.y / Double(valid.count))
                }

                for index in valid {
                    let point = landmarks[index]
                    let vector = point - eyeCenter          // outward
                    let distance = vector.norm
                    if distance < 0.5 { continue }
                    let magnitude = eyeEnlarge * Swift.min(distance * 0.5, 8.0)
                    let displacement = vector * (magnitude / distance)
                    set.append(source: point, target: point + displacement)
                }
            }
        }

        // ── Lip plumping ──────────────────────────────────────────────────
        let lipPlump = Double(params["lip_plump"]) / 100.0
        if abs(lipPlump) > 0.01 {
            let allLip = (Landmarks.upperLipOuter + Landmarks.lowerLipOuter)
                .filter { $0 < landmarks.count }
            if allLip.count >= 6 {
                var sum = Point2(0, 0)
                for index in allLip { sum = sum + landmarks[index] }
                let lipCenter = Point2(sum.x / Double(allLip.count), sum.y / Double(allLip.count))

                /// `verticalBias` is negative for the upper lip (pushes up) and
                /// positive for the lower lip (pushes down).
                func plump(_ indices: [Int], verticalBias: Double) {
                    for index in indices {
                        if index >= landmarks.count { continue }
                        let point = landmarks[index]
                        let vector = point - lipCenter
                        let distance = vector.norm
                        if distance < 0.5 { continue }
                        let radial = vector * (lipPlump * Swift.min(distance * 0.3, 4.0) / distance)
                        let displacement = Point2(radial.x, verticalBias * lipPlump * 4.0 + radial.y)
                        set.append(source: point, target: point + displacement)
                    }
                }
                plump(Landmarks.upperLipOuter, verticalBias: -1.0)
                plump(Landmarks.lowerLipOuter, verticalBias: 1.0)
            }
        }

        // ── Identity anchors ──────────────────────────────────────────────
        // The nose bridge and forehead are pinned so the warp cannot drag them,
        // unless the corresponding slider is itself moving them.
        var anchors = Set(Landmarks.noseBridge).union(Landmarks.forehead)
        if abs(forehead) > 0.01 {
            anchors.subtract(Landmarks.forehead)
        }
        if abs(nose) > 0.01 {
            anchors.subtract(Landmarks.noseBridge)
        }
        for index in anchors.sorted() where index < landmarks.count {
            set.append(source: landmarks[index], target: landmarks[index])
        }

        // ── Edge anchors ──────────────────────────────────────────────────
        // Identity control points well outside the face bounding box, so the
        // spline decays to identity rather than translating the background.
        var minX = Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude
        for point in landmarks {
            minX = Swift.min(minX, point.x); maxX = Swift.max(maxX, point.x)
            minY = Swift.min(minY, point.y); maxY = Swift.max(maxY, point.y)
        }
        let margin = 80.0
        let corners = [
            Point2(minX - margin, minY - margin),
            Point2(maxX + margin, minY - margin),
            Point2(minX - margin, maxY + margin),
            Point2(maxX + margin, maxY + margin),
            Point2(center.x, minY - margin * 2),
            Point2(center.x, maxY + margin * 2),
            Point2(minX - margin * 2, center.y),
            Point2(maxX + margin * 2, center.y)
        ]
        for corner in corners {
            set.append(source: corner, target: corner)
        }

        return set
    }

    /// Port of `_compute_roi` — the face bounding box with padding, clamped to
    /// the frame. Falls back to the whole frame when the padded box is tiny.
    public static func computeROI(landmarks: [Point2],
                                  frameWidth: Int,
                                  frameHeight: Int,
                                  padRatio: Double) -> ROI {
        let limit = Swift.min(Landmarks.faceMeshPointCount, landmarks.count)
        if limit == 0 { return ROI(x1: 0, y1: 0, x2: frameWidth, y2: frameHeight) }

        var minX = Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude
        for index in 0..<limit {
            minX = Swift.min(minX, landmarks[index].x); maxX = Swift.max(maxX, landmarks[index].x)
            minY = Swift.min(minY, landmarks[index].y); maxY = Swift.max(maxY, landmarks[index].y)
        }
        let faceWidth = maxX - minX
        let faceHeight = maxY - minY
        let pad = Swift.max(faceWidth, faceHeight) * padRatio

        let x1 = Swift.max(0, Int(minX - pad))
        let y1 = Swift.max(0, Int(minY - pad))
        let x2 = Swift.min(frameWidth, Int(maxX + pad))
        let y2 = Swift.min(frameHeight, Int(maxY + pad))

        if x2 - x1 < 64 || y2 - y1 < 64 {
            return ROI(x1: 0, y1: 0, x2: frameWidth, y2: frameHeight)
        }
        return ROI(x1: x1, y1: y1, x2: x2, y2: y2)
    }

    /// Port of `_translate_control_points_to_roi`: move into ROI-local space,
    /// drop points far outside it, and pin the ROI border with identity anchors.
    public static func translateToROI(_ set: ControlPointSet, roi: ROI) -> ControlPointSet {
        let width = roi.width
        let height = roi.height
        let offset = Point2(Double(roi.x1), Double(roi.y1))
        let margin = 30.0

        var result = ControlPointSet()
        for index in set.source.indices {
            let source = set.source[index] - offset
            if source.x <= -margin || source.x >= Double(width) + margin { continue }
            if source.y <= -margin || source.y >= Double(height) + margin { continue }
            result.append(source: source, target: set.target[index] - offset)
        }

        let w = Double(width)
        let h = Double(height)
        let edges = [
            Point2(0, 0), Point2(w - 1, 0), Point2(0, h - 1), Point2(w - 1, h - 1),
            Point2(Double(width / 2), 0), Point2(Double(width / 2), h - 1),
            Point2(0, Double(height / 2)), Point2(w - 1, Double(height / 2)),
            Point2(Double(width / 4), 0), Point2(Double(3 * width / 4), 0),
            Point2(Double(width / 4), h - 1), Point2(Double(3 * width / 4), h - 1),
            Point2(0, Double(height / 4)), Point2(0, Double(3 * height / 4)),
            Point2(w - 1, Double(height / 4)), Point2(w - 1, Double(3 * height / 4))
        ]
        for edge in edges {
            result.append(source: edge, target: edge)
        }
        return result
    }

    /// Port of `_compute_face_mask` — the landmark-polygon fallback used when
    /// BiSeNet parsing is unavailable.
    public static func faceMask(landmarks: [Point2],
                                width: Int,
                                height: Int,
                                backgroundProtect: Int,
                                roiOffset: Point2? = nil) -> FloatImage? {
        var ovalPoints: [Point2] = []
        for index in Landmarks.faceOval where index < landmarks.count {
            var point = landmarks[index]
            if let offset = roiOffset { point = point - offset }
            ovalPoints.append(point)
        }
        if ovalPoints.count < 10 { return nil }

        var centroid = Point2(0, 0)
        for point in ovalPoints { centroid = centroid + point }
        centroid = Point2(centroid.x / Double(ovalPoints.count), centroid.y / Double(ovalPoints.count))

        let spanX = (ovalPoints.map { $0.x }.max() ?? 0) - (ovalPoints.map { $0.x }.min() ?? 0)
        let spanY = (ovalPoints.map { $0.y }.max() ?? 0) - (ovalPoints.map { $0.y }.min() ?? 0)
        let faceSize = Swift.max(spanX, spanY)

        // Lower background protection expands the blended region further.
        let expandRatio = 0.12 + (1.0 - Double(backgroundProtect) / 100.0) * 0.25
        let expanded = ovalPoints.map { point -> Point2 in
            let vector = point - centroid
            let moved = point + vector * expandRatio
            return Point2(Double(Int(moved.x)), Double(Int(moved.y)))
        }

        var mask = FloatImage(width: width, height: height)
        Draw.fillPolygon(&mask, points: expanded, value: 1.0)

        var blurRadius = Int(faceSize * (0.06 + Double(backgroundProtect) / 100.0 * 0.16))
        blurRadius = Swift.max(5, blurRadius) | 1
        return Blur.gaussian(mask, ksize: blurRadius, sigma: 0)
    }
}
