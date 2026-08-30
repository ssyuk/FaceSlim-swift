// ColorConvert.swift — the `cv2.cvtColor` codes the pipeline uses.
//
// Channel ranges follow OpenCV's 8-bit conventions, which the Python arithmetic
// assumes throughout:
//   HSV : H in [0, 180), S and V in [0, 255]
//   LAB : L, a, b all in [0, 255], with a and b offset by +128
//
// RGB2GRAY and RGB2HSV reproduce OpenCV's exact fixed-point integer paths, so
// they are bit-identical. RGB<->LAB uses the float reference formula; OpenCV
// evaluates it through interpolated lookup tables, so results can differ by a
// unit in the last place. `Docs/PORTING.md` records that.

import Foundation

public enum ColorConvert {

    // MARK: - Gray

    // OpenCV's fixed-point luma weights (yuv_shift = 14).
    private static let yuvShift = 14
    private static let r2y = 4899
    private static let g2y = 9617
    private static let b2y = 1868

    /// `cv2.cvtColor(rgb, cv2.COLOR_RGB2GRAY)` — bit-exact with OpenCV.
    public static func rgbToGray(_ image: Image) -> FloatImage {
        var out = FloatImage(width: image.width, height: image.height)
        let rounding = 1 << (yuvShift - 1)
        for index in 0..<(image.width * image.height) {
            let base = index * Image.channels
            let r = Int(image.data[base])
            let g = Int(image.data[base + 1])
            let b = Int(image.data[base + 2])
            let y = (r * r2y + g * g2y + b * b2y + rounding) >> yuvShift
            out.data[index] = Float(y)
        }
        return out
    }

    /// Same conversion, kept as bytes for the optical-flow path.
    public static func rgbToGrayBytes(_ image: Image) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: image.width * image.height)
        let rounding = 1 << (yuvShift - 1)
        for index in out.indices {
            let base = index * Image.channels
            let r = Int(image.data[base])
            let g = Int(image.data[base + 1])
            let b = Int(image.data[base + 2])
            out[index] = UInt8(clamping: (r * r2y + g * g2y + b * b2y + rounding) >> yuvShift)
        }
        return out
    }

    // MARK: - BGR <-> RGB

    /// `cv2.cvtColor(x, cv2.COLOR_BGR2RGB)` and its inverse — the same swap.
    public static func swapRedBlue(_ image: Image) -> Image {
        var out = image
        for index in 0..<(image.width * image.height) {
            let base = index * Image.channels
            out.data[base] = image.data[base + 2]
            out.data[base + 2] = image.data[base]
        }
        return out
    }

    // MARK: - HSV

    private static let hsvShift = 12

    /// `sdiv_table[i] = saturate_cast<int>((255 << 12) / i)`
    private static let sdivTable: [Int] = {
        var table = [Int](repeating: 0, count: 256)
        for i in 1..<256 {
            table[i] = Int((Double(255 << hsvShift) / Double(i)).rounded())
        }
        return table
    }()

    /// `hdiv_table180[i] = saturate_cast<int>((180 << 12) / (6 * i))`
    private static let hdivTable180: [Int] = {
        var table = [Int](repeating: 0, count: 256)
        for i in 1..<256 {
            table[i] = Int((Double(180 << hsvShift) / (6.0 * Double(i))).rounded())
        }
        return table
    }()

    /// `cv2.cvtColor(rgb, cv2.COLOR_RGB2HSV)` — reproduces OpenCV's integer path.
    public static func rgbToHSV(_ image: Image) -> Image {
        var out = Image(width: image.width, height: image.height)
        let rounding = 1 << (hsvShift - 1)
        for index in 0..<(image.width * image.height) {
            let base = index * Image.channels
            let r = Int(image.data[base])
            let g = Int(image.data[base + 1])
            let b = Int(image.data[base + 2])

            var v = b
            var vmin = b
            v = max(v, g); v = max(v, r)
            vmin = min(vmin, g); vmin = min(vmin, r)
            let diff = v - vmin

            // OpenCV uses -1/0 masks so the branches stay vectorizable.
            let vr = (v == r) ? -1 : 0
            let vg = (v == g) ? -1 : 0

            let s = (diff * sdivTable[v] + rounding) >> hsvShift

            var h = (vr & (g - b))
                + (~vr & ((vg & (b - r + 2 * diff)) + ((~vg) & (r - g + 4 * diff))))
            h = (h * hdivTable180[diff] + rounding) >> hsvShift
            if h < 0 { h += 180 }

            out.data[base] = UInt8(clamping: h)
            out.data[base + 1] = UInt8(clamping: s)
            out.data[base + 2] = UInt8(clamping: v)
        }
        return out
    }

    private static let hsvSectorData: [[Int]] = [
        [1, 3, 0], [1, 0, 2], [3, 0, 1], [0, 2, 1], [0, 1, 3], [2, 1, 0]
    ]

    /// `cv2.cvtColor(hsv, cv2.COLOR_HSV2RGB)`
    public static func hsvToRGB(_ image: Image) -> Image {
        var out = Image(width: image.width, height: image.height)
        let hscale: Float = 6.0 / 180.0
        for index in 0..<(image.width * image.height) {
            let base = index * Image.channels
            var h = Float(image.data[base])
            let s = Float(image.data[base + 1]) * (1.0 / 255.0)
            let v = Float(image.data[base + 2]) * (1.0 / 255.0)

            var blue = v, green = v, red = v
            if s != 0 {
                h *= hscale
                while h < 0 { h += 6 }
                while h >= 6 { h -= 6 }
                var sector = Int(h.rounded(.down))
                h -= Float(sector)
                if sector < 0 || sector >= 6 {
                    sector = 0
                    h = 0
                }
                let tab: [Float] = [
                    v,
                    v * (1 - s),
                    v * (1 - s * h),
                    v * (1 - s * (1 - h))
                ]
                blue = tab[hsvSectorData[sector][0]]
                green = tab[hsvSectorData[sector][1]]
                red = tab[hsvSectorData[sector][2]]
            }
            out.data[base] = clampToByte(red * 255)
            out.data[base + 1] = clampToByte(green * 255)
            out.data[base + 2] = clampToByte(blue * 255)
        }
        return out
    }

    // MARK: - LAB

    // sRGB -> linear, D65 white point, matching OpenCV's RGB2Lab constants.
    private static let labWhiteX: Float = 0.950456
    private static let labWhiteZ: Float = 1.088754

    @inline(__always)
    private static func srgbToLinear(_ value: Float) -> Float {
        return value <= 0.04045 ? value / 12.92 : powf((value + 0.055) / 1.055, 2.4)
    }

    @inline(__always)
    private static func linearToSRGB(_ value: Float) -> Float {
        return value <= 0.0031308 ? value * 12.92 : 1.055 * powf(value, 1.0 / 2.4) - 0.055
    }

    @inline(__always)
    private static func labForward(_ t: Float) -> Float {
        return t > 0.008856 ? cbrtf(t) : (7.787 * t + 16.0 / 116.0)
    }

    @inline(__always)
    private static func labInverse(_ t: Float) -> Float {
        let cubed = t * t * t
        return cubed > 0.008856 ? cubed : (t - 16.0 / 116.0) / 7.787
    }

    /// `cv2.cvtColor(rgb, cv2.COLOR_RGB2LAB)` — L scaled to [0,255], a/b offset +128.
    public static func rgbToLAB(_ image: Image) -> Image {
        var out = Image(width: image.width, height: image.height)
        for index in 0..<(image.width * image.height) {
            let base = index * Image.channels
            let r = srgbToLinear(Float(image.data[base]) / 255.0)
            let g = srgbToLinear(Float(image.data[base + 1]) / 255.0)
            let b = srgbToLinear(Float(image.data[base + 2]) / 255.0)

            let x = (r * 0.412453 + g * 0.357580 + b * 0.180423) / labWhiteX
            let y = r * 0.212671 + g * 0.715160 + b * 0.072169
            let z = (r * 0.019334 + g * 0.119193 + b * 0.950227) / labWhiteZ

            let fx = labForward(x)
            let fy = labForward(y)
            let fz = labForward(z)

            let l = y > 0.008856 ? (116.0 * fy - 16.0) : (903.3 * y)
            let aStar = 500.0 * (fx - fy)
            let bStar = 200.0 * (fy - fz)

            out.data[base] = clampToByte(l * 255.0 / 100.0)
            out.data[base + 1] = clampToByte(aStar + 128.0)
            out.data[base + 2] = clampToByte(bStar + 128.0)
        }
        return out
    }

    /// `cv2.cvtColor(lab, cv2.COLOR_LAB2RGB)`
    public static func labToRGB(_ image: Image) -> Image {
        var out = Image(width: image.width, height: image.height)
        for index in 0..<(image.width * image.height) {
            let base = index * Image.channels
            let l = Float(image.data[base]) * 100.0 / 255.0
            let aStar = Float(image.data[base + 1]) - 128.0
            let bStar = Float(image.data[base + 2]) - 128.0

            let fy = (l + 16.0) / 116.0
            let fx = fy + aStar / 500.0
            let fz = fy - bStar / 200.0

            let x = labInverse(fx) * labWhiteX
            let y = l > 903.3 * 0.008856 ? labInverse(fy) : l / 903.3
            let z = labInverse(fz) * labWhiteZ

            let r = x * 3.240479 + y * -1.537150 + z * -0.498535
            let g = x * -0.969256 + y * 1.875992 + z * 0.041556
            let b = x * 0.055648 + y * -0.204043 + z * 1.057311

            out.data[base] = clampToByte(linearToSRGB(max(0, min(1, r))) * 255.0)
            out.data[base + 1] = clampToByte(linearToSRGB(max(0, min(1, g))) * 255.0)
            out.data[base + 2] = clampToByte(linearToSRGB(max(0, min(1, b))) * 255.0)
        }
        return out
    }
}
