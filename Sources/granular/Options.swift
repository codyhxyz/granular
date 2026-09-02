import Foundation

/// Hand-rolled argv parsing. No package dependencies on purpose: SwiftPM's
/// plugin/build sandbox has no network, and a spike that cannot `swift build`
/// on a cold checkout is worthless.
struct Options {
    enum Mode {
        case bench
        case verify
        case window
    }

    var mode: Mode = .window
    var scheme: Scheme = .passthrough

    var size: Int = 1024
    var steps: Int = 200
    var warmup: Int = 20
    var seed: UInt32 = 1

    /// Steps packed into one command buffer. 1 exposes per-dispatch submission
    /// overhead (wall vs gpu gap); 8 is what a real frame would do.
    var batch: Int = 1

    /// WALL ring thickness. Must be even and >= chainDepth.
    var halo: Int = 16
    var chainDepth: Int = 16

    /// nil = use the scheme's default threadgroup shape.
    var threadgroup: (w: Int, h: Int)? = nil
    var sweepThreadgroups: Bool = false

    /// Margolus only: force the ping-pong variant for A/B checksum comparison.
    var doubleBuffer: Bool = false

    /// Emit a VERIFY line every N steps. 0 = only before and after the run.
    var verifyEvery: Int = 0

    /// Per-pass GPU timestamps via MTLCounterSampleBuffer. Splits the encoder
    /// per pass, so it costs a little; off by default.
    var perPass: Bool = false

    /// Print the kernel debug counter slots after the run.
    var dbg: Bool = false

    var windowScale: Int = 1

    static let usage = """
    granular -- GPU falling sand spike (Metal, Apple Silicon, unified memory)

    USAGE
      granular [--bench | --verify] [options]
      granular                              # opens a window (human inspection only)

    MODES
      --bench            Headless. No window. Times a fixed number of steps and
                         prints machine-readable RESULT lines. ALL performance
                         claims must come from this mode.
      --verify           Headless. No window. Prints per-material counts and
                         checksums so mass conservation can be diffed across
                         steps and across runs.
      (neither)          Opens an AppKit window with an MTKView. For a human to
                         look at. Never use as an automated check.

    OPTIONS
      --scheme NAME      null | passthrough | margolus | propose-commit
                         (default: passthrough)
      --size N           Interior grid edge length, N x N cells (default 1024)
      --steps N          Measured steps (default 200)
      --warmup N         Steps run and discarded before measuring (default 20)
      --seed N           Scene generation seed (default 1)
      --batch N          Steps per command buffer (default 1)
      --halo N           WALL border thickness, even, >= chain depth (default 16)
      --chain-depth N    propose/commit downward scan depth (default 16)
      --tg WxH           Threadgroup shape override, e.g. --tg 32x8
      --sweep-tg         Bench a set of threadgroup shapes, one RESULT each
      --double-buffer    Margolus: use ping-pong instead of in-place
      --verify-every N   Emit a VERIFY line every N steps (0 = start and end)
      --per-pass         Per-pass GPU timestamps (splits encoders; adds overhead)
      --dbg              Print kernel debug counters after the run
      --scale N          Window mode: screen pixels per cell (default 1)
      -h, --help         This text

    EXAMPLES
      granular --bench --scheme passthrough --size 4096 --steps 200
      granular --bench --scheme margolus --size 4096 --sweep-tg
      granular --verify --scheme margolus --steps 200 --seed 1
    """

    static func parse(_ argv: [String]) throws -> Options {
        var o = Options()
        var i = 0

        func next(_ flag: String) throws -> String {
            i += 1
            guard i < argv.count else { throw OptError("\(flag) requires a value") }
            return argv[i]
        }
        func nextInt(_ flag: String) throws -> Int {
            let s = try next(flag)
            guard let v = Int(s) else { throw OptError("\(flag) expects an integer, got '\(s)'") }
            return v
        }

        while i < argv.count {
            let a = argv[i]
            switch a {
            case "--bench":         o.mode = .bench
            case "--verify":        o.mode = .verify
            case "--scheme":
                let s = try next("--scheme")
                guard let sc = Scheme(argument: s) else {
                    throw OptError("unknown scheme '\(s)'. Expected one of: \(Scheme.allNames)")
                }
                o.scheme = sc
            case "--size":          o.size = try nextInt("--size")
            case "--steps":         o.steps = try nextInt("--steps")
            case "--warmup":        o.warmup = try nextInt("--warmup")
            case "--seed":          o.seed = UInt32(truncatingIfNeeded: try nextInt("--seed"))
            case "--batch":         o.batch = try nextInt("--batch")
            case "--halo":          o.halo = try nextInt("--halo")
            case "--chain-depth":   o.chainDepth = try nextInt("--chain-depth")
            case "--verify-every":  o.verifyEvery = try nextInt("--verify-every")
            case "--scale":         o.windowScale = try nextInt("--scale")
            case "--double-buffer": o.doubleBuffer = true
            case "--sweep-tg":      o.sweepThreadgroups = true
            case "--per-pass":      o.perPass = true
            case "--dbg":           o.dbg = true
            case "--tg":
                let s = try next("--tg")
                let parts = s.lowercased().split(separator: "x")
                guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]), w > 0, h > 0 else {
                    throw OptError("--tg expects WxH, e.g. --tg 32x8 (got '\(s)')")
                }
                o.threadgroup = (w, h)
            case "-h", "--help":
                print(usage)
                exit(0)
            default:
                throw OptError("unknown argument '\(a)'\n\n\(usage)")
            }
            i += 1
        }

        try o.validate()
        return o
    }

    private func validate() throws {
        guard size >= 32 else { throw OptError("--size must be at least 32") }
        guard size % 2 == 0 else { throw OptError("--size must be even (Margolus needs 2x2 blocks)") }
        guard steps > 0 else { throw OptError("--steps must be positive") }
        guard warmup >= 0 else { throw OptError("--warmup must be non-negative") }
        guard batch >= 1 else { throw OptError("--batch must be at least 1") }
        guard halo >= 1 else { throw OptError("--halo must be at least 1") }
        guard halo % 2 == 0 else {
            throw OptError("--halo must be even, so the Margolus block lattice keeps a fixed parity")
        }
        guard halo >= chainDepth else {
            throw OptError("--halo (\(halo)) must be >= --chain-depth (\(chainDepth)) so a full "
                         + "downward scan from any interior cell stays in bounds")
        }
        guard windowScale >= 1 else { throw OptError("--scale must be at least 1") }
    }
}

struct OptError: Error, CustomStringConvertible {
    let description: String
    init(_ d: String) { description = d }
}
