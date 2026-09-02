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
            return [
                PassSpec(function: "propose_step", threads: perCell,
                         defaultThreadgroup: (32, 16), swapAfter: false),
                PassSpec(function: "commit_step", threads: perCell,
                         defaultThreadgroup: (32, 8), swapAfter: true),
            ]
        }
    }
}
