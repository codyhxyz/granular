import Foundation
import Metal
import GranularShaderTypes

/// Double-buffered grid storage plus the intent scratch buffer.
///
/// THE CELL IS FOUR BYTES (GranularShaderTypes.h): `material:8 | regA:8 |
/// regB:8 | flags:8`. On the Swift side that is a little-endian `UInt32` with
/// the material in the low byte; on the Metal side it is a `uchar4`. The two
/// are the same bytes.
///
/// UNIFIED MEMORY IS THE WHOLE POINT HERE. Every allocation is
/// `.storageModeShared`, so:
///   * the CPU scene generator writes the initial state straight into the
///     buffer the GPU will read -- no staging buffer, no blit, no upload;
///   * `--verify` counts materials by walking `buffer.contents()` directly
///     after `waitUntilCompleted` -- no readback, no synchronize, no copy;
///   * the renderer reads the same physical pages the compute kernel wrote.
///
/// Each buffer additionally carries a LINEAR TEXTURE VIEW over the identical
/// bytes: `rgba8Uint` for the grids, `r8Uint` for the one-byte-per-cell intent
/// scratch. Buffers and textures are two views of one allocation.
final class Grid {
    /// Bytes per cell in the grid buffers. The intent buffer is 1 byte/cell.
    static let cellBytes = 4

    /// Interior edge length -- the number the bench reports.
    let size: Int
    /// STONE ring thickness on every side.
    let halo: Int
    /// Padded dimensions actually allocated.
    let width: Int
    let height: Int
    /// CELLS per row (not bytes). >= width, rounded up so that both the
    /// rgba8Uint grid view (stride * 4 bytes per row) and the r8Uint intent
    /// view (stride bytes per row) are legally aligned. Kernels index with
    /// y*stride + x, in CELLS.
    let stride: Int

    /// Total cells in the padded allocation.
    let cells: Int
    /// Bytes in one grid buffer.
    let bytes: Int
    /// Bytes in the intent buffer.
    let intentBytes: Int

    /// grids[0] and grids[1] ping-pong. `current` indexes the live one.
    private(set) var grids: [MTLBuffer]
    private(set) var gridTextures: [MTLTexture]
    let intent: MTLBuffer
    let intentTexture: MTLTexture
    /// 16 uints the kernels may bump for their own instrumentation.
    let debug: MTLBuffer

    private(set) var current: Int = 0

    var src: MTLBuffer { grids[current] }
    var srcTexture: MTLTexture { gridTextures[current] }

    init(device: MTLDevice, size: Int, halo: Int) throws {
        let w = size + 2 * halo
        let h = size + 2 * halo

        // Linear textures need their bytesPerRow aligned, and there are now TWO
        // formats over the same geometry. Round the row stride (in cells) up to
        // a common multiple so both views are legal, rather than constraining
        // --size.
        func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
        let alignR8   = max(1, device.minimumLinearTextureAlignment(for: .r8Uint))
        let alignRGBA = max(1, device.minimumLinearTextureAlignment(for: .rgba8Uint))
        // stride cells must satisfy: stride % alignR8 == 0  (intent row bytes)
        //                        and (stride * 4) % alignRGBA == 0 (grid row bytes)
        let needRGBA = max(1, alignRGBA / gcd(alignRGBA, Grid.cellBytes))
        let unit = alignR8 / gcd(alignR8, needRGBA) * needRGBA        // lcm
        let rowStride = ((w + unit - 1) / unit) * unit

        self.size = size
        self.halo = halo
        self.width = w
        self.height = h
        self.stride = rowStride
        self.cells = rowStride * h
        self.bytes = rowStride * h * Grid.cellBytes
        self.intentBytes = rowStride * h

        let gridByteCount = rowStride * h * Grid.cellBytes
        let intentByteCount = rowStride * h

        // Locals only in these helpers -- nothing on `self` is readable until
        // every stored property is initialised.
        func makeBuffer(_ label: String, _ length: Int) throws -> MTLBuffer {
            guard let b = device.makeBuffer(length: length, options: .storageModeShared) else {
                throw GRError("failed to allocate \(length) bytes for \(label)")
            }
            b.label = label
            return b
        }

        func descriptor(_ format: MTLPixelFormat) -> MTLTextureDescriptor {
            let d = MTLTextureDescriptor()
            d.textureType = .type2D
            d.pixelFormat = format
            d.width = w
            d.height = h
            d.storageMode = .shared
            d.usage = [.shaderRead, .shaderWrite]
            return d
        }

        func view(_ buf: MTLBuffer, _ label: String,
                  _ format: MTLPixelFormat, _ bytesPerRow: Int) throws -> MTLTexture {
            guard let t = buf.makeTexture(descriptor: descriptor(format), offset: 0,
                                          bytesPerRow: bytesPerRow) else {
                throw GRError("failed to create the \(format) linear texture view for \(label) "
                            + "(bytesPerRow \(bytesPerRow), r8 alignment \(alignR8), "
                            + "rgba8 alignment \(alignRGBA))")
            }
            t.label = label
            return t
        }

        let a = try makeBuffer("grid.A", gridByteCount)
        let b = try makeBuffer("grid.B", gridByteCount)
        let intentBuf = try makeBuffer("intent", intentByteCount)

        guard let dbg = device.makeBuffer(length: MemoryLayout<UInt32>.stride * 16,
                                          options: .storageModeShared) else {
            throw GRError("failed to allocate the debug counter buffer")
        }
        dbg.label = "debug"

        self.grids = [a, b]
        self.intent = intentBuf
        self.debug = dbg
        self.gridTextures = [
            try view(a, "grid.A.tex", .rgba8Uint, rowStride * Grid.cellBytes),
            try view(b, "grid.B.tex", .rgba8Uint, rowStride * Grid.cellBytes),
        ]
        self.intentTexture = try view(intentBuf, "intent.tex", .r8Uint, rowStride)
    }

    func swap() { current ^= 1 }

    func zeroDebugCounters() {
        memset(debug.contents(), 0, MemoryLayout<UInt32>.stride * 16)
    }

    func debugCounters() -> [UInt32] {
        let p = debug.contents().bindMemory(to: UInt32.self, capacity: 16)
        return (0..<16).map { p[$0] }
    }

    /// Zero-copy CPU view of the live grid, as 32-bit cells. Unified memory:
    /// this is the same physical page the GPU just wrote.
    func liveCells() -> UnsafePointer<UInt32> {
        UnsafePointer(grids[current].contents().bindMemory(to: UInt32.self, capacity: cells))
    }

    /// Mutable 32-bit view of grid buffer `i`. Used only by the scene builder.
    func cellPointer(_ i: Int) -> UnsafeMutablePointer<UInt32> {
        grids[i].contents().bindMemory(to: UInt32.self, capacity: cells)
    }

    func uniforms(step: UInt64, pass: Int, seed: UInt32, chainDepth: Int,
                  dispReach: Int, doubleBuffer: Bool) -> GRUniforms {
        GRUniforms(
            width:      UInt32(width),
            height:     UInt32(height),
            stride:     UInt32(stride),
            halo:       UInt32(halo),
            size:       UInt32(size),
            stepLo:     UInt32(truncatingIfNeeded: step),
            stepHi:     UInt32(truncatingIfNeeded: step >> 32),
            phase:      UInt32(truncatingIfNeeded: step & 3),
            pass:       UInt32(pass),
            seed:       seed,
            chainDepth: UInt32(chainDepth),
            // THE DISPERSION REACH IS THE WORLD'S WIDTH, and that is the whole
            // reason it is a uniform rather than the compile-time 256 it used to
            // be. A liquid surface only flattens as far as it can see, so a
            // basin wider than the reach settles into a ramp of one cell per
            // `reach` columns rather than levelling -- which at the shipped 2048
            // default meant every large body of water in the product ramped.
            // `size` is the widest run any row can possibly have, so it is the
            // smallest value that can never be the binding constraint.
            //
            // The kernel clamps the scan to the interior on both sides anyway,
            // so this can exceed neither the world nor the halo, and --halo
            // invariance is unaffected (the clamp is against `size`, not against
            // the padded edge).
            dispReach:  UInt32(dispReach),
            flags:      doubleBuffer ? UInt32(GR_FLAG_DOUBLE_BUFFER) : 0
        )
    }
}

// ---------------------------------------------------------------------------
//  Cell packing, CPU side. Mirror of the accessors in GranularCommon.h.
// ---------------------------------------------------------------------------

enum Cell {
    @inline(__always)
    static func pack(material: Int32, regA: UInt8 = 0, regB: UInt8 = 0, flags: UInt8 = 0) -> UInt32 {
        UInt32(UInt8(truncatingIfNeeded: material))
            | (UInt32(regA)  << 8)
            | (UInt32(regB)  << 16)
            | (UInt32(flags) << 24)
    }

    @inline(__always)
    static func material(_ c: UInt32) -> Int { Int(c & UInt32(GR_MAT_MAX - 1)) }

    /// Names in material-id order. Used by --verify's per-material counts.
    static let names: [String] = [
        "empty", "stone", "sand", "water", "oil",
        "lava", "fire", "smoke", "steam", "plant",
        "ash",
    ]

    static func name(_ id: Int) -> String {
        id < names.count ? names[id] : "unused\(id)"
    }
}
