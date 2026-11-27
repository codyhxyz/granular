import Foundation
import GranularShaderTypes

/// Host-side AUTHORING of the temperature plane (docs/HEAT.md).
///
/// PRINCIPLES 7: the kernel only ever TRANSPORTS temperature (commit_step's
/// pc_emit copies it from the same index as the cell). Every temperature that
/// enters the world from outside -- scene generation, the brush -- is written by
/// `author(_:)`, and by nothing else. One function, so there is one rule.
///
/// The `init` column is read off the GPU (palette_dump's third block), never
/// retyped here. There is deliberately no fallback: a world authored from a
/// stale or missing table is wrong in a way no later check could localise, so
/// failing to read the table fails the run.
struct Thermal {
    /// gThermal[m].init, indexed by material id, 0 ..< GR_MAT_MAX.
    let initTemp: [UInt16]

    /// GR_TEMP_PROBE=1 -- THE TRANSPORT INSTRUMENT. Author every non-void cell
    /// at `probeTemp(regA)` instead of its material's init. regA is a per-cell
    /// byte that the kernels never rewrite and every reaction preserves, so as
    /// long as nothing but transport touches the plane, `temp == probeTemp(regA)`
    /// must hold for EVERY non-void cell at EVERY step, in every scene. That is a
    /// per-cell proof that heat travels with matter -- far stronger than a sum.
    /// Verify prints the violation count as THERMAL ... mismatch=N.
    let probe: Bool

    /// GR_SURFACE=0 -- the POSITIVE CONTROL for diffusion's conservation claim
    /// (Kernels/Thermal.h). Void edges become insulating, so the non-void
    /// temperature sum must be exactly constant wherever no matter becomes void.
    let surface: Bool

    static let ambient = UInt16(GR_T_AMBIENT_K * GR_T_ONE)

    init(ctx: GPUContext,
         env: [String: String] = ProcessInfo.processInfo.environment) throws {
        self.initTemp = try Palette.read(ctx: ctx).initTemp
        self.probe = env["GR_TEMP_PROBE"] == "1"
        self.surface = env["GR_SURFACE"] != "0"
    }

    /// Injective in regA and never equal to ambient, so a cell that wrongly
    /// picked up a void's temperature is caught too.
    static func probeTemp(regA: UInt32) -> UInt16 {
        ambient &+ UInt16(regA & 0xFF) &* 8 &+ 1
    }

    /// The temperature a freshly authored `cell` starts at.
    func author(_ cell: UInt32) -> UInt16 {
        let m = Int(cell & UInt32(GR_MAT_MAX - 1))
        if m == Int(GR_EMPTY) { return Thermal.ambient }   // void: see pc_emit
        return probe ? Thermal.probeTemp(regA: (cell >> 8) & 0xFF) : initTemp[m]
    }

    /// Author `count` temperatures from the cells beside them.
    func authorAll(cells: UnsafePointer<UInt32>, temps: UnsafeMutablePointer<UInt16>,
                   count: Int) {
        for i in 0..<count { temps[i] = author(cells[i]) }
    }
}
