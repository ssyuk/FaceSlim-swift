// ONNXRuntimeAdapter.swift — bridges ONNX Runtime into FaceSlimCore.
//
// ONNX Runtime is not vendored here. To enable it, add the Objective-C package
// to whichever target links FaceSlimAppleKit:
//
//   .package(url: "https://github.com/microsoft/onnxruntime-swift-package-manager",
//            from: "1.18.0")
//
// and add "onnxruntime" to that target's dependencies. The `canImport` guard
// below then compiles the real adapter; without it `installONNXRuntime()` is a
// no-op and every ONNX-backed feature degrades exactly as it does in the
// Python when the import fails — parsing falls back to the landmark polygon
// and the post-stages report themselves unavailable.

import Foundation
import FaceSlimCore

#if canImport(onnxruntime)
import onnxruntime

/// Wraps an `ORTSession`.
final class ORTSessionAdapter: ONNXSession {

    let inputName: String
    let outputNames: [String]
    let resolution: ProviderResolution

    private let session: ORTSession
    private let environment: ORTEnv

    init(modelPath: String, providerPreference: String?, modelLabel: String) throws {
        let requested = resolveONNXProviders(providerPreference)

        environment = try ORTEnv(loggingLevel: .warning)
        let options = try ORTSessionOptions()
        try options.setLogSeverityLevel(.warning)

        // CoreML is the Apple-platform analogue of the CUDA/DirectML providers
        // the Python selects; the preference key still round-trips unchanged so
        // saved settings and CLI flags keep working.
        var selected = "CPUExecutionProvider"
        var reason = requested.fallbackReason
        if requested.preference != "cpu" {
            do {
                let coreML = ORTCoreMLExecutionProviderOptions()
                try options.appendCoreMLExecutionProvider(with: coreML)
                selected = "CoreMLExecutionProvider"
                reason = "CoreML execution provider enabled"
            } catch {
                reason = "CoreML unavailable (\(error)); using CPUExecutionProvider"
            }
        }

        session = try ORTSession(env: environment, modelPath: modelPath, sessionOptions: options)
        inputName = try session.inputNames().first ?? "input"
        outputNames = try session.outputNames()
        resolution = ProviderResolution(preference: requested.preference,
                                        preferenceLabel: requested.preferenceLabel,
                                        available: requested.available,
                                        providers: [selected],
                                        selectedProvider: selected,
                                        fallbackReason: reason)
    }

    func run(input: ONNXTensor) throws -> ONNXTensor {
        let shape = input.shape.map { NSNumber(value: $0) }
        let data = NSMutableData(bytes: input.data, length: input.data.count * MemoryLayout<Float>.size)
        let value = try ORTValue(tensorData: data,
                                 elementType: .float,
                                 shape: shape)

        let outputs = try session.run(withInputs: [inputName: value],
                                      outputNames: Set(outputNames),
                                      runOptions: nil)
        guard let first = outputNames.first, let output = outputs[first] else {
            throw FaceSlimError.modelUnavailable("ONNX session produced no output")
        }

        let info = try output.tensorTypeAndShapeInfo()
        let outputShape = info.shape.map { $0.intValue }
        let tensorData = try output.tensorData() as Data
        let count = outputShape.reduce(1, *)
        var floats = [Float](repeating: 0, count: count)
        _ = floats.withUnsafeMutableBytes { destination in
            tensorData.copyBytes(to: destination, count: min(tensorData.count, count * MemoryLayout<Float>.size))
        }
        return ONNXTensor(shape: outputShape, data: floats)
    }
}

func installONNXRuntime() {
    ONNXBackend.makeSession = { modelPath, providerPreference, modelLabel in
        return try ORTSessionAdapter(modelPath: modelPath,
                                     providerPreference: providerPreference,
                                     modelLabel: modelLabel)
    }
    ONNXRuntimeInfo.probeAvailableProviders = {
        // ONNX Runtime on Apple platforms offers CPU and CoreML. The preference
        // keys stay as the Python defines them; CoreML stands in for the
        // hardware-accelerated slot.
        return ["CoreMLExecutionProvider", "CPUExecutionProvider"]
    }
    ONNXBenchmarking.run = { modelPath, preference, label in
        guard let session = ONNXBackend.session(modelPath: modelPath,
                                                providerPreference: preference,
                                                modelLabel: label) else {
            return nil
        }
        // `np.zeros((1, 3, 512, 512), dtype=np.float32)`, one warm-up plus
        // three timed runs, exactly as `benchmark_onnx_model` does.
        let sample = ONNXTensor(shape: [1, 3, 512, 512],
                                data: [Float](repeating: 0, count: 3 * 512 * 512))
        guard (try? session.run(input: sample)) != nil else { return nil }

        var timings: [Double] = []
        for _ in 0..<3 {
            let started = Date()
            guard (try? session.run(input: sample)) != nil else { return nil }
            timings.append(Date().timeIntervalSince(started) * 1000.0)
        }
        let mean = timings.reduce(0, +) / Double(timings.count)
        return ONNXBenchmark(model: label,
                             provider: session.resolution.selectedProvider,
                             preference: session.resolution.preference,
                             fallbackReason: session.resolution.fallbackReason,
                             msPerFrame: mean)
    }
}

#else

/// ONNX Runtime is not linked. Parsing, matting, and the post-stages report
/// themselves unavailable, and the engine falls back to the landmark polygon —
/// the same degradation the Python has when `import onnxruntime` fails.
func installONNXRuntime() {}

#endif
