// Image.swift — the numpy array stand-ins.
//
// The Python pipeline passes exactly two buffer shapes around:
//   * RGB frames  — `np.ndarray` uint8 of shape (h, w, 3)
//   * masks/maps  — `np.ndarray` float32 of shape (h, w)
// `Image` and `FloatImage` mirror those. Both store row-major, tightly packed
// data so a row starts at `y * width * channels`.

import Foundation

// MARK: - Border handling

/// OpenCV border modes used by the pipeline.
public enum BorderMode {
    /// `cv2.BORDER_REFLECT_101` — gfedcb|abcdefgh|gfedcba (edge not repeated).
    /// This is OpenCV's default for GaussianBlur and what remap() is called with.
    case reflect101
    /// `cv2.BORDER_REPLICATE` — aaaaaa|abcdefgh|hhhhhhh
    case replicate
    /// `cv2.BORDER_CONSTANT` with value 0.
    case constant

    /// Maps a possibly out-of-range coordinate into [0, extent).
    @inline(__always)
    public func clampIndex(_ index: Int, _ extent: Int) -> Int? {
        if extent <= 0 { return nil }
        if index >= 0 && index < extent { return index }
        switch self {
        case .constant:
            return nil
        case .replicate:
            return index < 0 ? 0 : extent - 1
        case .reflect101:
            if extent == 1 { return 0 }
            let period = 2 * extent - 2
            var value = index % period
            if value < 0 { value += period }
            return value < extent ? value : period - value
        }
    }
}

// MARK: - RGB8

/// An 8-bit interleaved RGB image. Channel order is RGB throughout the
/// pipeline; conversion to/from BGR happens only at the codec boundary, exactly
/// as in the Python where `cv2.imread` is immediately `cvtColor`-ed.
public struct Image: Equatable {

    public static let channels = 3

    public private(set) var width: Int
    public private(set) var height: Int
    public var data: [UInt8]

    public init(width: Int, height: Int, data: [UInt8]) {
        precondition(data.count == width * height * Image.channels,
                     "Image buffer must be width * height * 3")
        self.width = width
        self.height = height
        self.data = data
    }

    public init(width: Int, height: Int, fill: UInt8 = 0) {
        self.width = width
        self.height = height
        self.data = [UInt8](repeating: fill, count: max(0, width * height * Image.channels))
    }

    public var isEmpty: Bool { return width <= 0 || height <= 0 }
    /// `frame.size` in numpy terms.
    public var count: Int { return width * height * Image.channels }
    /// `frame.shape[:2]`
    public var shape: (height: Int, width: Int) { return (height, width) }

    @inline(__always)
    public func offset(x: Int, y: Int) -> Int {
        return (y * width + x) * Image.channels
    }

    @inline(__always)
    public func pixel(x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8) {
        let index = offset(x: x, y: y)
        return (data[index], data[index + 1], data[index + 2])
    }

    @inline(__always)
    public mutating func setPixel(x: Int, y: Int, r: UInt8, g: UInt8, b: UInt8) {
        let index = offset(x: x, y: y)
        data[index] = r
        data[index + 1] = g
        data[index + 2] = b
    }

    /// Reads a channel with border extension — the sampling primitive shared by
    /// resize, remap, and the separable filters.
    @inline(__always)
    public func sample(x: Int, y: Int, channel: Int, border: BorderMode) -> UInt8 {
        guard let sx = border.clampIndex(x, width), let sy = border.clampIndex(y, height) else {
            return 0
        }
        return data[(sy * width + sx) * Image.channels + channel]
    }

    /// `frame[y1:y2, x1:x2]` — a copy, matching how the Python slices ROIs and
    /// then writes them back.
    public func cropped(x: Int, y: Int, width cropWidth: Int, height cropHeight: Int) -> Image {
        let x1 = max(0, min(x, width))
        let y1 = max(0, min(y, height))
        let x2 = max(x1, min(x + cropWidth, width))
        let y2 = max(y1, min(y + cropHeight, height))
        let outWidth = x2 - x1
        let outHeight = y2 - y1
        if outWidth <= 0 || outHeight <= 0 {
            return Image(width: 0, height: 0, data: [])
        }
        var out = [UInt8](repeating: 0, count: outWidth * outHeight * Image.channels)
        let rowBytes = outWidth * Image.channels
        for row in 0..<outHeight {
            let source = ((y1 + row) * width + x1) * Image.channels
            let destination = row * rowBytes
            out.replaceSubrange(destination..<(destination + rowBytes),
                                with: data[source..<(source + rowBytes)])
        }
        return Image(width: outWidth, height: outHeight, data: out)
    }

    public func cropped(_ rect: ROI) -> Image {
        return cropped(x: rect.x1, y: rect.y1, width: rect.width, height: rect.height)
    }

    /// `frame[y1:y2, x1:x2] = patch`
    public mutating func paste(_ patch: Image, x: Int, y: Int) {
        if patch.isEmpty { return }
        for row in 0..<patch.height {
            let destinationY = y + row
            if destinationY < 0 || destinationY >= height { continue }
            for column in 0..<patch.width {
                let destinationX = x + column
                if destinationX < 0 || destinationX >= width { continue }
                let source = patch.offset(x: column, y: row)
                let destination = offset(x: destinationX, y: destinationY)
                data[destination] = patch.data[source]
                data[destination + 1] = patch.data[source + 1]
                data[destination + 2] = patch.data[source + 2]
            }
        }
    }

    public mutating func paste(_ patch: Image, at rect: ROI) {
        paste(patch, x: rect.x1, y: rect.y1)
    }
}

// MARK: - Float plane

/// A single-channel float32 plane: parsing masks, alpha mattes, and the TPS
/// displacement fields all use this.
public struct FloatImage: Equatable {

    public private(set) var width: Int
    public private(set) var height: Int
    public var data: [Float]

    public init(width: Int, height: Int, data: [Float]) {
        precondition(data.count == width * height, "FloatImage buffer must be width * height")
        self.width = width
        self.height = height
        self.data = data
    }

    public init(width: Int, height: Int, fill: Float = 0) {
        self.width = width
        self.height = height
        self.data = [Float](repeating: fill, count: max(0, width * height))
    }

    public var isEmpty: Bool { return width <= 0 || height <= 0 }
    public var count: Int { return width * height }
    public var shape: (height: Int, width: Int) { return (height, width) }

    @inline(__always)
    public subscript(x: Int, y: Int) -> Float {
        get { return data[y * width + x] }
        set { data[y * width + x] = newValue }
    }

    @inline(__always)
    public func sample(x: Int, y: Int, border: BorderMode) -> Float {
        guard let sx = border.clampIndex(x, width), let sy = border.clampIndex(y, height) else {
            return 0
        }
        return data[sy * width + sx]
    }

    /// `mask.max()` — the pipeline gates most effects on this being >= 0.01.
    public var maximum: Float { return data.max() ?? 0 }
    public var minimum: Float { return data.min() ?? 0 }
    /// `mask.sum()`
    public var sum: Double {
        var total = 0.0
        for value in data { total += Double(value) }
        return total
    }

    /// `np.clip(mask, low, high)`
    public func clipped(_ low: Float = 0, _ high: Float = 1) -> FloatImage {
        var out = self
        for index in out.data.indices {
            out.data[index] = Swift.min(high, Swift.max(low, out.data[index]))
        }
        return out
    }

    /// Elementwise multiply, used for `mask *= skin` and matte refinement.
    public func multiplied(by other: FloatImage) -> FloatImage {
        precondition(width == other.width && height == other.height)
        var out = self
        for index in out.data.indices {
            out.data[index] *= other.data[index]
        }
        return out
    }

    public func multiplied(by scalar: Float) -> FloatImage {
        var out = self
        for index in out.data.indices {
            out.data[index] *= scalar
        }
        return out
    }

    public func cropped(x: Int, y: Int, width cropWidth: Int, height cropHeight: Int) -> FloatImage {
        let x1 = max(0, min(x, width))
        let y1 = max(0, min(y, height))
        let x2 = max(x1, min(x + cropWidth, width))
        let y2 = max(y1, min(y + cropHeight, height))
        let outWidth = x2 - x1
        let outHeight = y2 - y1
        if outWidth <= 0 || outHeight <= 0 {
            return FloatImage(width: 0, height: 0, data: [])
        }
        var out = [Float](repeating: 0, count: outWidth * outHeight)
        for row in 0..<outHeight {
            let source = (y1 + row) * width + x1
            let destination = row * outWidth
            out.replaceSubrange(destination..<(destination + outWidth),
                                with: data[source..<(source + outWidth)])
        }
        return FloatImage(width: outWidth, height: outHeight, data: out)
    }
}

// MARK: - Label plane

/// The BiSeNet argmax output: `np.ndarray` uint8 of class indices 0-18.
public struct LabelImage: Equatable {

    public private(set) var width: Int
    public private(set) var height: Int
    public var data: [UInt8]

    public init(width: Int, height: Int, data: [UInt8]) {
        precondition(data.count == width * height)
        self.width = width
        self.height = height
        self.data = data
    }

    public init(width: Int, height: Int, fill: UInt8 = 0) {
        self.width = width
        self.height = height
        self.data = [UInt8](repeating: fill, count: max(0, width * height))
    }

    public var shape: (height: Int, width: Int) { return (height, width) }

    @inline(__always)
    public subscript(x: Int, y: Int) -> UInt8 {
        get { return data[y * width + x] }
        set { data[y * width + x] = newValue }
    }

    /// `np.isin(parsing, list(labels)).astype(np.float32)`
    public func mask(labels: Set<Int>) -> FloatImage {
        var out = FloatImage(width: width, height: height)
        for index in data.indices {
            out.data[index] = labels.contains(Int(data[index])) ? 1 : 0
        }
        return out
    }

    /// `(parsing == label).astype(np.float32)`
    public func mask(label: Int) -> FloatImage {
        var out = FloatImage(width: width, height: height)
        let target = UInt8(clamping: label)
        for index in data.indices {
            out.data[index] = data[index] == target ? 1 : 0
        }
        return out
    }
}

// MARK: - ROI

/// The `(rx1, ry1, rx2, ry2)` tuple used throughout `FaceWarpEngine`.
public struct ROI: Equatable {
    public var x1: Int
    public var y1: Int
    public var x2: Int
    public var y2: Int

    public init(x1: Int, y1: Int, x2: Int, y2: Int) {
        self.x1 = x1
        self.y1 = y1
        self.x2 = x2
        self.y2 = y2
    }

    public var width: Int { return x2 - x1 }
    public var height: Int { return y2 - y1 }
    public var isEmpty: Bool { return width <= 0 || height <= 0 }
    public var centerX: Int { return (x1 + x2) / 2 }
    public var centerY: Int { return (y1 + y2) / 2 }
}

// MARK: - Shared numeric helpers

@inline(__always)
public func clampToByte(_ value: Float) -> UInt8 {
    if value <= 0 { return 0 }
    if value >= 255 { return 255 }
    return UInt8(value.rounded())
}

@inline(__always)
public func clampToByte(_ value: Double) -> UInt8 {
    if value <= 0 { return 0 }
    if value >= 255 { return 255 }
    return UInt8(value.rounded())
}

/// `np.clip(x, 0, 255).astype(np.uint8)` — note numpy truncates on astype while
/// OpenCV saturate_cast rounds. Every conversion in the Python pipeline goes
/// through arithmetic that OpenCV rounds, so rounding is the faithful choice;
/// `Docs/PORTING.md` records the distinction.
@inline(__always)
public func saturateCast(_ value: Float) -> UInt8 {
    return clampToByte(value)
}
