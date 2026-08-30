// main.swift — entry point, mirroring FaceSlim_v1.py / faceslim/cli.py `main()`.

import Foundation
import FaceSlimCore

Runtime.bootstrap()

// Phase 11 replaces this with the full argparse-equivalent front end in
// FaceSlimCore/CLI.swift. Until then the executable reports build identity so
// the target stays compilable and linkable at every phase boundary.
let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.contains("--version") || arguments.isEmpty {
    print("FaceSlim v\(Runtime.version) (Swift port)")
    print("  config: \(Runtime.configDir)")
    print("  models: \(Runtime.modelDir)")
} else {
    FileHandle.standardError.write(Data("faceslim: CLI front end lands in Phase 11\n".utf8))
    exit(2)
}
