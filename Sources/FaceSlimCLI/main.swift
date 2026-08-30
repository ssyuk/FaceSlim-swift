// main.swift — the `faceslim` executable.
//
// Mirrors FaceSlim_v1.py / faceslim/cli.py `main()`. Platform backends are
// registered first so the CLI can read and write real media; on a non-Apple
// host FaceSlimAppleKit installs nothing and the media commands report the
// missing backend rather than crashing.

import Foundation
import FaceSlimCore
import FaceSlimAppleKit

FaceSlimAppleKit.install()

let exitCode = CLI.main(Array(CommandLine.arguments.dropFirst())) { line in
    print(line)
}
exit(Int32(exitCode))
