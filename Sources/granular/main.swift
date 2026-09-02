import Foundation

// granular -- GPU falling sand spike.
//
//   --bench    headless timing, the only source of performance claims
//   --verify   headless material counts + checksums, for mass conservation
//   (default)  AppKit window, for a human to look at

func fail(_ message: String, code: Int32) -> Never {
    FileHandle.standardError.write(Data(("granular: " + message + "\n").utf8))
    exit(code)
}

do {
    let opts = try Options.parse(Array(CommandLine.arguments.dropFirst()))
    switch opts.mode {
    case .bench:     try Bench.run(opts: opts)
    case .verify:    try VerifyMode.run(opts: opts)
    case .window:    try WindowMode.run(opts: opts)
    case .paintTest: try PaintTest.run(opts: opts)
    }
} catch let e as OptError {
    fail(e.description, code: 2)
} catch let e as GRError {
    fail(e.description, code: 1)
} catch {
    fail(String(describing: error), code: 1)
}
