import Foundation
import Metal

/// One pass = one compute dispatch.
struct PassSpec {
    /// Metal entry point name.
    let function: String
    /// Threads dispatched, derived from the interior edge length.
    let threads: (Int) -> MTLSize
    /// Default threadgroup shape; overridable with --tg.
    let defaultThreadgroup: (w: Int, h: Int)
    /// Swap the src/dst grids after this pass completes.
    let swapAfter: Bool
    /// Swap the medium's ping-pong pair after this pass completes.
    let swapFieldAfter: Bool
    /// Swap the temperature plane's ping-pong pair after this pass completes.
    /// Every pass that WRITES buffer 10 must set this, and only those.
    let swapTempAfter: Bool

    init(function: String, threads: @escaping (Int) -> MTLSize,
         defaultThreadgroup: (w: Int, h: Int),
         swapAfter: Bool, swapFieldAfter: Bool = false, swapTempAfter: Bool = false) {
        self.function = function
        self.threads = threads
        self.defaultThreadgroup = defaultThreadgroup
        self.swapAfter = swapAfter
        self.swapFieldAfter = swapFieldAfter
        self.swapTempAfter = swapTempAfter
    }
}

enum Scheme: String, CaseIterable {
    /// Pure dispatch overhead. Touches no grid memory.
    case null
    /// Verbatim src -> dst copy. The memory-traffic floor for any
    /// double-buffered scheme.
    case passthrough
    /// Margolus 2x2 block permutation. One pass, in-place by default.
    case margolus
    /// Two-pass propose then commit, ping-pong, plus an intent buffer.
    case proposeCommit

    init?(argument: String) {
        switch argument.lowercased() {
        case "null":                         self = .null
        case "passthrough", "pass":          self = .passthrough
        case "margolus":                     self = .margolus
        case "propose-commit", "proposecommit", "pc":
                                             self = .proposeCommit
        default: return nil
        }
    }

    var name: String {
        switch self {
        case .null:          return "null"
        case .passthrough:   return "passthrough"
        case .margolus:      return "margolus"
        case .proposeCommit: return "propose-commit"
        }
    }

    static var allNames: String {
        allCases.map(\.name).joined(separator: ", ")
    }

    /// Schemes that still compile and dispatch but do not simulate anything.
    /// Say so LOUDLY on every run rather than letting a flat checksum read as
    /// a correctness result.
    static func warnIfUnsupported(_ s: Scheme) {
        if s == .margolus {
            print("WARN scheme=margolus status=unsupported "
                + "reason=not_ported_to_32bit_cell effect=identity_no_op "
                + "see=Sources/granular/Kernels/Margolus.metal")
        }
    }

    /// Does this scheme write into a separate destination grid?
    /// Margolus is the exception: in-place unless --double-buffer.
    func usesDoubleBuffer(forced: Bool) -> Bool {
        switch self {
        case .null:          return false
        case .passthrough:   return true
        case .margolus:      return forced
        case .proposeCommit: return true
        }
    }

    /// Per-cell kernels dispatch (size, size). Margolus dispatches one thread
    /// per 2x2 block, plus one extra block per axis so the phase-shifted
    /// lattice still covers the whole interior.
    func passes(doubleBuffer: Bool) -> [PassSpec] {
        let perCell: (Int) -> MTLSize = { n in MTLSize(width: n, height: n, depth: 1) }
        let perBlock: (Int) -> MTLSize = { n in
            MTLSize(width: n / 2 + 1, height: n / 2 + 1, depth: 1)
        }
        // ONE THREAD PER FIELD CELL, over the interior only. 4:1, so 2048^2
        // dispatches 512^2 -- 1/16th the threads of a per-cell pass.
        let perField: (Int) -> MTLSize = { n in
            let c = (n + Grid.fieldRatio - 1) / Grid.fieldRatio
            return MTLSize(width: c, height: c, depth: 1)
        }

        switch self {
        case .null:
            return [PassSpec(function: "null_step", threads: perCell,
                             defaultThreadgroup: (32, 8), swapAfter: false)]

        case .passthrough:
            return [PassSpec(function: "passthrough_step", threads: perCell,
                             defaultThreadgroup: (32, 8), swapAfter: true)]

        case .margolus:
            // In-place: src and dst alias, so there is nothing to swap.
            return [PassSpec(function: "margolus_step", threads: perBlock,
                             defaultThreadgroup: (32, 2), swapAfter: doubleBuffer)]

        case .proposeCommit:
            // THE PASS ORDER IS THE CONTRACT, not a convenience. propose and
            // commit both evaluate the move ordering over the SAME immutable
            // inputs (L1), and the medium is now one of those inputs, so the
            // field advance must be STRICTLY AFTER COMMIT AND STRICTLY BEFORE
            // THE NEXT PROPOSE. The whole list is encoded into one
            // MTLComputeCommandEncoder with dispatchType .serial, so Metal's
            // implicit inter-dispatch barrier is the separation. See the header
            // block of Kernels/Field.metal.
            return [
                PassSpec(function: "propose_step", threads: perCell,
                         defaultThreadgroup: (32, 16), swapAfter: false),
                PassSpec(function: "commit_step", threads: perCell,
                         defaultThreadgroup: (32, 8), swapAfter: true,
                         swapTempAfter: true),
                PassSpec(function: "field_reduce", threads: perField,
                         defaultThreadgroup: (32, 8), swapAfter: false),
                PassSpec(function: "field_advance", threads: perField,
                         defaultThreadgroup: (32, 8), swapAfter: false,
                         swapFieldAfter: true),
            ]
        }
    }
}
