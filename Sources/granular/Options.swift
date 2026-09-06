import Foundation

/// Hand-rolled argv parsing. No package dependencies on purpose: SwiftPM's
/// plugin/build sandbox has no network, and a spike that cannot `swift build`
/// on a cold checkout is worthless.
struct Options {
    enum Mode {
        case bench
        case verify
        case window
        /// Headless exercise of the BRUSH path -- the one path that neither
        /// --verify (never paints) nor an agent (may not open the window) could
        /// reach. See PaintTest.swift.
        case paintTest
    }

    var mode: Mode = .window

    /// THE ONLY SCHEME WITH PHYSICS. It was `.passthrough` while propose/commit
    /// was still being built, which meant a bare `granular` -- the exact command
    /// a first-time human runs -- opened a world that renders correctly and
    /// never moves. Nothing about that reads as "wrong scheme"; it reads as
    /// "this project is broken". Now that propose/commit is the shipped kernel,
    /// the default names it. `--scheme passthrough` still gets the old
    /// behaviour, and the HUD names whichever scheme is live.
    var scheme: Scheme = .proposeCommit

    /// Which world to build. `default` is reaction-free, so per-material counts
    /// are exactly invariant in it; `soup` fires reaction rows on purpose.
    var scene: SceneKind = .standard

    /// PRD criterion 11 is written about the DEFAULT grid ("Default grid >=
    /// 2048^2 (4.2M cells) sustaining >= 60 sim steps/sec"), so the default is
    /// 2048 and the headline claim is a claim about what actually ships. It was
    /// 1024, which quietly made the criterion a statement about a flag nobody
    /// passes. Measured on an idle M5: 0.97 ms/step, 1028 steps/sec, 17x the
    /// requirement, and 1.9 ms of a 16.67 ms frame at the window's 2 steps/frame.
    var size: Int = 2048
    var steps: Int = 200
    var warmup: Int = 20
    var seed: UInt32 = 1

    /// Steps packed into one command buffer. 1 exposes per-dispatch submission
    /// overhead (wall vs gpu gap); 8 is what a real frame would do.
    var batch: Int = 1

    /// WALL ring thickness. Must be even and >= chainDepth.
    var halo: Int = 16
    var chainDepth: Int = 16

    /// HOW FAR THE WIDEST-DISPERSING MATERIAL MAY SEE along its own row, in
    /// cells. 0 means "derive from --size", which is the right answer for every
    /// ordinary run: a liquid surface only flattens as far as it can see, so a
    /// reach short of the world's width settles a wide basin into a RAMP of one
    /// cell per `reach` columns instead of levelling it.
    ///
    /// The flag exists so that fact is MEASURABLE rather than argued. It is the
    /// positive control for the reach: shorten it and the ramp must appear, in
    /// proportion. A knob whose effect no instrument can see is exactly what
    /// PRINCIPLES 12 says to delete, and this reach was a compile-time constant
    /// with no instrument for its whole life.
    var dispReach: Int = 0

    /// DOES THE MEDIUM BIAS THE LADDER? (Kernels/Field.metal.)
    ///
    /// The field is advanced and rendered either way; this switch only decides
    /// whether propose reads its bias byte. It is therefore the POSITIVE
    /// CONTROL for every claim this project makes about the medium coupling
    /// out -- a band that does not fail with `GR_MEDIUM=0` is not measuring the
    /// medium. `scenes-regress.sh` runs it on every invocation for exactly
    /// that reason, and it is env-configured rather than a flag so the harness
    /// can set it without perturbing anybody's argv.
    var medium: Bool = true

    /// COUNT THE MEDIUM'S COUPLING EVENTS into the debug counters. Set by
    /// --verify and by nothing else: the tally is a device atomic whose
    /// contention scales with how much the medium is doing, so leaving it on
    /// under --bench would put an instrument inside a performance claim.
    var instrument: Bool = false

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
      granular [--bench | --verify | --paint-test] [options]
      granular                              # opens a window (human inspection only)

    MODES
      --bench            Headless. No window. Times a fixed number of steps and
                         prints machine-readable RESULT lines. ALL performance
                         claims must come from this mode.
      --verify           Headless. No window. Prints per-material counts and
                         checksums so mass conservation can be diffed across
                         steps and across runs.
      --paint-test       Headless. No window. Drives the BRUSH -- paints every
                         material, erases, strokes over the world edge, then
                         steps the kernel and asserts the world is still legal.
                         Covers the one path --verify cannot reach, because
                         --verify never paints. Exit 1 on any failure.
      (neither)          Opens an AppKit window with an MTKView. For a human to
                         look at. Never use as an automated check.

    OPTIONS
      --scheme NAME      null | passthrough | margolus | propose-commit
                         (default: propose-commit -- the only one with physics)
                         null/passthrough are performance floors, not sims:
                         they render a world that never moves.
                         NOTE: margolus is currently UNSUPPORTED -- it is a
                         compiling no-op, see Kernels/Margolus.metal.
      --scene NAME       default | mixed | soup | pile | tank | vessel |
                         layers | lavawater | lavaash | oilfire | garden
                         (default: default)
                         default   = stone/sand/water, NO reaction can fire, so
                                     per-material counts are exactly invariant.
                                     This is the scene the conservation claim is
                                     made on, and its step-0 bytes are frozen.
                         mixed     = default plus lava/oil/fire/plant pockets
                         soup      = 92% occupancy, nine materials, every
                                     reaction row under pressure. Bench WORST
                                     CASE: ~2.9x the default scene's cost.
                         pile      = hopper onto a floor; --verify prints REPOSE
                         tank      = 256-wide basin;      --verify prints LEVEL
                         vessel    = sealed 45-deg diamond; --verify prints LEAK
                         layers    = inverted oil/water/sand; prints ORDER
                         lavawater | lavaash | oilfire | garden = reaction
                         scenes; TRAJ
      --size N           Interior grid edge length, N x N cells (default 2048)
      --steps N          Measured steps (default 200)
      --warmup N         Steps run and discarded before measuring (default 20)
      --seed N           Scene generation seed (default 1)
      --batch N          Steps per command buffer (default 1)
      --halo N           WALL border thickness, a multiple of 4, >= chain depth
                         (default 16)
      --chain-depth N    propose/commit downward scan depth (default 16)
      --disp-reach N     how far a class-7 (dead-levelling) liquid may SEE
                         along its own row, in cells. 0 = derive from --size,
                         which is the default and what you want. Set it short
                         to make the terminal ramp appear: a basin W wide
                         settles to a spread of about W/reach.
      --tg WxH           Threadgroup shape override, e.g. --tg 32x8
      --sweep-tg         Bench a set of threadgroup shapes, one RESULT each
      --double-buffer    Margolus: use ping-pong instead of in-place
      --verify-every N   Emit a VERIFY line every N steps (0 = start and end)
      --per-pass         Per-pass GPU timestamps (splits encoders; adds overhead)
      --dbg              Print kernel debug counters after the run
      --scale N          Window mode: screen pixels per cell (default 1)
      -h, --help         This text

    MEASUREMENT -- --verify runs whatever the scene declares. Env-configured, so
    no flag of yours moved:
      GR_MEASURE=1       Run every measurement the geometry supports
      GR_PER_STEP=1      Emit REPOSE/LEVEL/ORDER every sampled step, i.e. a
                         convergence curve rather than an endpoint
      GR_QUIESCE_N=n     Identical samples required for quiesced=1 (default 8)
      GR_ASCII=cols      ASCII dump at end of run   GR_ASCII_ROWS=rows
      GR_PNG=path        PNG at end of run          GR_PNG_EVERY=n
      GR_PNG_MAXDIM=n    Long side in pixels (default 1024)
      GR_REGION=x,y,w,h  Interior region for both dumps
      GR_SEAL_SHRINK=n   Positive control: shrink the radius the vessel LEAK
                         check treats as sealed. MUST report escaped > 0.
      GR_OILFIRE_FULL=1  Positive control: build `oilfire` with its pool filled
                         to the lid, the pre-PRD_PARITY-5 geometry. MUST fail
                         the four oilfire PLUME bands.
      GR_MEDIUM=0        Positive control for THE MEDIUM: advance and display
                         the pressure field exactly as usual, but do not let it
                         bias the ladder. Every SHOVE band must fail under it.
      GR_VIEW=NAME       Which VIEW MODE the PNG dump renders.
                         material (default) | pressure | velocity
                         pressure shows the coarse field's scalar: red for
                         compression, blue for rarefaction, grey for rock.
                         velocity shows the other two numbers: direction is
                         hue (amber right, indigo left, mint up, rose down)
                         and speed is brightness.
                         In the window, `v` cycles the same three modes.

    EXAMPLES
      granular                                       # window, 2048^2, physics on
      granular --bench  --size 2048 --steps 200 --batch 8
      granular --bench  --scene soup --size 2048 --steps 100 --batch 8   # worst case
      granular --verify --scene soup --size 256 --steps 500 --verify-every 1
      granular --verify --scene pile --size 512 --steps 12000            # repose
      ./scenes-regress.sh                            # 10 scenes, all invariants
    """

    static func parse(_ argv: [String],
                      env: [String: String] = ProcessInfo.processInfo.environment)
    throws -> Options {
        var o = Options()
        if let v = env["GR_MEDIUM"], v == "0" { o.medium = false }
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
            case "--paint-test":    o.mode = .paintTest
            case "--scheme":
                let s = try next("--scheme")
                guard let sc = Scheme(argument: s) else {
                    throw OptError("unknown scheme '\(s)'. Expected one of: \(Scheme.allNames)")
                }
                o.scheme = sc
            case "--scene":
                let s = try next("--scene")
                guard let sk = SceneKind(argument: s) else {
                    throw OptError("unknown scene '\(s)'. Expected one of: \(SceneKind.allNames)")
                }
                o.scene = sk
            case "--size":          o.size = try nextInt("--size")
            case "--steps":         o.steps = try nextInt("--steps")
            case "--warmup":        o.warmup = try nextInt("--warmup")
            case "--seed":          o.seed = UInt32(truncatingIfNeeded: try nextInt("--seed"))
            case "--batch":         o.batch = try nextInt("--batch")
            case "--halo":          o.halo = try nextInt("--halo")
            case "--chain-depth":   o.chainDepth = try nextInt("--chain-depth")
        case "--disp-reach":    o.dispReach  = try nextInt("--disp-reach")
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
        guard halo % 4 == 0 else {
            throw OptError("--halo must be a multiple of 4, so the Margolus block lattice keeps a "
                         + "fixed parity AND the medium's 4:1 reduction can gather four "
                         + "consecutive cells as one aligned vector load "
                         + "(see field_reduce in Kernels/Field.metal)")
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
