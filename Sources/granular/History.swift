import Foundation

/// The complete simulation state at one instant: everything a later step reads.
///
/// Intent and fieldSrc are absent because every step rebuilds them before
/// reading them. The step counter is present because it feeds every probability
/// roll, so a restored world replays bit-identically (`--paint-test` checks it).
struct WorldSnapshot {
    let cells, temps, field, bias: Data
    let step: UInt64
    let scene: SceneKind

    /// Legal only while the GPU is idle on the grid, like every host access.
    init(grid: Grid, step: UInt64, scene: SceneKind) {
        cells = Data(bytes: grid.src.contents(), count: grid.bytes)
        temps = Data(bytes: grid.temps[grid.tempCurrent].contents(), count: grid.cells * 2)
        field = Data(bytes: grid.field.contents(), count: grid.field.length)
        bias  = Data(bytes: grid.fieldBias.contents(), count: grid.fieldBias.length)
        self.step = step
        self.scene = scene
    }

    /// Only the live half of each ping-pong pair is written. The other half is
    /// overwritten by the next step, except its halo, which never changes.
    func restore(into grid: Grid) {
        func copy(_ d: Data, _ p: UnsafeMutableRawPointer) {
            d.withUnsafeBytes { p.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        }
        copy(cells, grid.src.contents())
        copy(temps, grid.temps[grid.tempCurrent].contents())
        copy(field, grid.field.contents())
        copy(bias, grid.fieldBias.contents())
    }

    var bytes: Int { cells.count + temps.count + field.count + bias.count }
}

/// Undo / redo over whole-world snapshots.
///
/// The world keeps moving after a stroke, so there is no meaningful "remove just
/// that stroke": undo rewinds everything to the moment before it. Redo returns
/// to the moment undo was pressed, so an accidental undo loses nothing.
struct History {
    /// A 2048 world is about 28 MB a snapshot, so this is about 18 undos.
    static let byteBudget = 512 << 20

    private var past: [WorldSnapshot] = []
    private var future: [WorldSnapshot] = []

    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    /// Call with the world as it is just before the user changes it.
    mutating func record(_ s: WorldSnapshot) {
        future.removeAll()
        past.append(s)
        let keep = max(1, History.byteBudget / s.bytes)
        if past.count > keep { past.removeFirst(past.count - keep) }
    }

    /// `now` is an autoclosure so an empty history costs no copy.
    mutating func undo(now: @autoclosure () -> WorldSnapshot) -> WorldSnapshot? {
        guard let s = past.popLast() else { return nil }
        future.append(now())
        return s
    }

    mutating func redo(now: @autoclosure () -> WorldSnapshot) -> WorldSnapshot? {
        guard let s = future.popLast() else { return nil }
        past.append(now())
        return s
    }
}
