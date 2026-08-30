// VisionOpticalFlow.swift — replaces cv2.calcOpticalFlowFarneback.
//
// The Python computes dense Farneback flow to push a cached warp displacement
// forward between TPS keyframes. Vision's VNGenerateOpticalFlowRequest does the
// same job natively and on the GPU.
//
// This is a video-preview optimisation only. When it is unavailable the
// propagator returns nil and the caller recomputes the full TPS solve, which is
// exactly what the Python's `except: return None` produces.

import Foundation
import FaceSlimCore

#if canImport(Vision) && canImport(CoreVideo) && canImport(CoreGraphics)
import Vision
import CoreVideo
import CoreGraphics

func installVisionOpticalFlow() {
    guard #available(macOS 11.0, iOS 14.0, *) else { return }

    OpticalFlowBackend.compute = { previous, next, width, height in
        guard width > 0, height > 0,
              previous.count == width * height,
              next.count == width * height else {
            return nil
        }
        guard let previousBuffer = makeGrayscaleBuffer(previous, width: width, height: height),
              let nextBuffer = makeGrayscaleBuffer(next, width: width, height: height) else {
            return nil
        }

        let request = VNGenerateOpticalFlowRequest(targetedCVPixelBuffer: nextBuffer)
        request.computationAccuracy = .high
        request.outputPixelFormat = kCVPixelFormatType_TwoComponent32Float

        let handler = VNImageRequestHandler(cvPixelBuffer: previousBuffer, options: [:])
        guard (try? handler.perform([request])) != nil,
              let observation = request.results?.first as? VNPixelBufferObservation else {
            return nil
        }

        let flowBuffer = observation.pixelBuffer
        CVPixelBufferLockBaseAddress(flowBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(flowBuffer, .readOnly) }

        let flowWidth = CVPixelBufferGetWidth(flowBuffer)
        let flowHeight = CVPixelBufferGetHeight(flowBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(flowBuffer)
        guard let base = CVPixelBufferGetBaseAddress(flowBuffer) else { return nil }

        var dx = FloatImage(width: width, height: height)
        var dy = FloatImage(width: width, height: height)
        // Vision may return the flow at a different resolution; scale as needed.
        let scaleX = Double(flowWidth) / Double(width)
        let scaleY = Double(flowHeight) / Double(height)

        for y in 0..<height {
            let sourceY = min(flowHeight - 1, Int(Double(y) * scaleY))
            let row = base.advanced(by: sourceY * bytesPerRow)
                .assumingMemoryBound(to: Float.self)
            for x in 0..<width {
                let sourceX = min(flowWidth - 1, Int(Double(x) * scaleX))
                dx[x, y] = row[sourceX * 2]
                dy[x, y] = row[sourceX * 2 + 1]
            }
        }
        return OpticalFlowField(dx: dx, dy: dy)
    }
}

/// Wraps an 8-bit grayscale plane as a pixel buffer Vision will accept.
private func makeGrayscaleBuffer(_ gray: [UInt8], width: Int, height: Int) -> CVPixelBuffer? {
    var pixelBuffer: CVPixelBuffer?
    let attributes: [CFString: Any] = [
        kCVPixelBufferCGImageCompatibilityKey: true,
        kCVPixelBufferCGBitmapContextCompatibilityKey: true
    ]
    let status = CVPixelBufferCreate(nil, width, height,
                                     kCVPixelFormatType_OneComponent8,
                                     attributes as CFDictionary,
                                     &pixelBuffer)
    guard status == kCVReturnSuccess, let buffer = pixelBuffer else { return nil }

    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
    let bytes = base.assumingMemoryBound(to: UInt8.self)
    let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)

    for y in 0..<height {
        let destination = y * bytesPerRow
        let source = y * width
        for x in 0..<width {
            bytes[destination + x] = gray[source + x]
        }
    }
    return buffer
}
#endif
