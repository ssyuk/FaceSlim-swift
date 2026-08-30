// TPSMetalEngine.swift — the GPU warp path.
//
// The Python has two warp paths that do not agree numerically: scipy on CPU and
// torch on CUDA. This port keeps ONE definition — the CPU reference in
// FaceSlimCore — and holds Metal to it, so the two produce the same picture and
// a parity test can prove it. Rendering a project on a Mac with a discrete GPU
// must not look different from rendering it on one without.
//
// Only the evaluation and the resample run on the GPU. The linear solve stays
// on the CPU because the control-point count is ~60-140, where GPU setup costs
// more than it saves.

import Foundation
import FaceSlimCore

#if canImport(Metal)
import Metal

public enum TPSMetalError: Error, CustomStringConvertible {
    case unavailable(String)

    public var description: String {
        switch self {
        case .unavailable(let reason): return "Metal TPS unavailable: \(reason)"
        }
    }
}

/// GPU evaluation of an already-solved spline.
public final class TPSMetalEngine {

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let evaluatePipeline: MTLComputePipelineState

    /// Uniform layout must match `TPSUniforms` in TPS.metal.
    private struct Uniforms {
        var controlPointCount: UInt32
        var gridWidth: UInt32
        var gridHeight: UInt32
        var outputWidth: UInt32
        var outputHeight: UInt32
        var gridStep: UInt32
        var padding0: UInt32 = 0
        var padding1: UInt32 = 0
    }

    /// Returns nil when Metal or the shader library is unavailable, so callers
    /// can fall back to the CPU path rather than failing the render.
    public init?(bundle: Bundle = .main) {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            return nil
        }
        // Prefer the library compiled into this bundle; fall back to the
        // default one so the plug-in and a host app both work.
        let library: MTLLibrary?
        if let bundled = try? device.makeDefaultLibrary(bundle: bundle) {
            library = bundled
        } else {
            library = device.makeDefaultLibrary()
        }
        guard let library = library,
              let function = library.makeFunction(name: "tps_evaluate_grid"),
              let pipeline = try? device.makeComputePipelineState(function: function) else {
            return nil
        }
        self.device = device
        self.queue = queue
        self.evaluatePipeline = pipeline
    }

    /// Evaluates a solved spline on the coarse lattice.
    ///
    /// Mirrors `ThinPlateSpline.evaluateGrid`, and is asserted against it.
    public func evaluateGrid(_ spline: ThinPlateSpline,
                             width: Int,
                             height: Int,
                             step: Int) -> (dx: FloatImage, dy: FloatImage)? {
        let count = spline.controlPoints.count
        if count == 0 { return nil }

        let gridWidth = max(1, (width + step - 1) / step)
        let gridHeight = max(1, (height + step - 1) / step)

        // The shader works in Float; the solve is Double. The narrowing happens
        // once here so both paths see identical inputs.
        var points = [Float](repeating: 0, count: count * 2)
        var weightsX = [Float](repeating: 0, count: count)
        var weightsY = [Float](repeating: 0, count: count)
        for index in 0..<count {
            points[index * 2] = Float(spline.controlPoints[index].x)
            points[index * 2 + 1] = Float(spline.controlPoints[index].y)
            weightsX[index] = Float(spline.weightsX[index])
            weightsY[index] = Float(spline.weightsY[index])
        }
        // Two float3s, but laid out as float4 pairs to match Metal's alignment.
        var affine = [Float](repeating: 0, count: 8)
        affine[0] = Float(spline.affineX[0])
        affine[1] = Float(spline.affineX[1])
        affine[2] = Float(spline.affineX[2])
        affine[4] = Float(spline.affineY[0])
        affine[5] = Float(spline.affineY[1])
        affine[6] = Float(spline.affineY[2])

        let outputCount = gridWidth * gridHeight
        guard let pointBuffer = device.makeBuffer(bytes: points,
                                                  length: points.count * MemoryLayout<Float>.stride,
                                                  options: .storageModeShared),
              let weightXBuffer = device.makeBuffer(bytes: weightsX,
                                                    length: count * MemoryLayout<Float>.stride,
                                                    options: .storageModeShared),
              let weightYBuffer = device.makeBuffer(bytes: weightsY,
                                                    length: count * MemoryLayout<Float>.stride,
                                                    options: .storageModeShared),
              let affineBuffer = device.makeBuffer(bytes: affine,
                                                   length: affine.count * MemoryLayout<Float>.stride,
                                                   options: .storageModeShared),
              let dxBuffer = device.makeBuffer(length: outputCount * MemoryLayout<Float>.stride,
                                               options: .storageModeShared),
              let dyBuffer = device.makeBuffer(length: outputCount * MemoryLayout<Float>.stride,
                                               options: .storageModeShared) else {
            return nil
        }

        var uniforms = Uniforms(controlPointCount: UInt32(count),
                                gridWidth: UInt32(gridWidth),
                                gridHeight: UInt32(gridHeight),
                                outputWidth: UInt32(width),
                                outputHeight: UInt32(height),
                                gridStep: UInt32(step))

        guard let commandBuffer = queue.makeCommandBuffer(),
              let encoder = commandBuffer.makeComputeCommandEncoder() else {
            return nil
        }
        encoder.setComputePipelineState(evaluatePipeline)
        encoder.setBuffer(pointBuffer, offset: 0, index: 0)
        encoder.setBuffer(weightXBuffer, offset: 0, index: 1)
        encoder.setBuffer(weightYBuffer, offset: 0, index: 2)
        encoder.setBuffer(affineBuffer, offset: 0, index: 3)
        encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 4)
        encoder.setBuffer(dxBuffer, offset: 0, index: 5)
        encoder.setBuffer(dyBuffer, offset: 0, index: 6)

        let threadgroupSize = MTLSize(width: 16, height: 16, depth: 1)
        let threadgroups = MTLSize(
            width: (gridWidth + threadgroupSize.width - 1) / threadgroupSize.width,
            height: (gridHeight + threadgroupSize.height - 1) / threadgroupSize.height,
            depth: 1)
        encoder.dispatchThreadgroups(threadgroups, threadsPerThreadgroup: threadgroupSize)
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        if commandBuffer.error != nil { return nil }

        var dx = FloatImage(width: gridWidth, height: gridHeight)
        var dy = FloatImage(width: gridWidth, height: gridHeight)
        let dxPointer = dxBuffer.contents().bindMemory(to: Float.self, capacity: outputCount)
        let dyPointer = dyBuffer.contents().bindMemory(to: Float.self, capacity: outputCount)
        for index in 0..<outputCount {
            dx.data[index] = dxPointer[index]
            dy.data[index] = dyPointer[index]
        }
        return (dx, dy)
    }

    /// Largest per-sample disagreement with the CPU reference. The parity test
    /// on macOS asserts this stays small; a regression here means the two paths
    /// have diverged and a project would render differently per machine.
    public func gridParityError(_ spline: ThinPlateSpline,
                                width: Int,
                                height: Int,
                                step: Int) -> Float? {
        guard let gpu = evaluateGrid(spline, width: width, height: height, step: step) else {
            return nil
        }
        let cpu = spline.evaluateGrid(width: width, height: height, step: step)
        guard gpu.dx.data.count == cpu.dx.data.count else { return nil }

        var worst: Float = 0
        for index in cpu.dx.data.indices {
            worst = max(worst, abs(gpu.dx.data[index] - cpu.dx.data[index]))
            worst = max(worst, abs(gpu.dy.data[index] - cpu.dy.data[index]))
        }
        return worst
    }
}
#endif
