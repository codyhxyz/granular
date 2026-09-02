import Foundation
import Metal
import GranularShaderTypes

/// Double-buffered grid storage plus the intent scratch buffer.
///
/// UNIFIED MEMORY IS THE WHOLE POINT HERE. Every allocation is
/// `.storageModeShared`, so:
///   * the CPU scene generator writes the initial state straight into the
///     buffer the GPU will read -- no staging buffer, no blit, no upload;
///   * `--verify` counts materials by walking `buffer.contents()` directly
///     after `waitUntilCompleted` -- no readback, no synchronize, no copy;
///   * the renderer reads the same physical pages the compute kernel wrote.
///
/// Each buffer additionally carries an `r8Uint` LINEAR TEXTURE VIEW over the
/// identical bytes (`makeTexture(descriptor:offset:bytesPerRow:)`). Buffers and
/// textures are therefore two views of one allocation, which is what lets the
/// buffer-oriented Margolus scheme and the texture-oriented propose/commit
/// scheme share one scaffold with no copies between them.
final class Grid {
    /// Interior edge length -- the number the bench reports.
    let size: Int
    /// WALL ring thickness on every side.
    let halo: Int
    /// Padded dimensions actually allocated.
    let width: Int
    let height: Int
    /// Bytes per row. >= width, rounded up to satisfy linear-texture alignment.
    /// Kernels index with y*stride + x.
    let stride: Int

    let bytes: Int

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

        // Linear textures need their bytesPerRow aligned. Round the row stride
        // up rather than constraining --size, because the padded width
        // (size + 2*halo) is generally not a nice multiple of anything.
        let align = max(1, device.minimumLinearTextureAlignment(for: .r8Uint))
        let rowStride = ((w + align - 1) / align) * align
        let byteCount = rowStride * h

        self.size = size
        self.halo = halo
        self.width = w
        self.height = h
        self.stride = rowStride
        self.bytes = byteCount

        // Locals only in these helpers -- nothing on `self` is readable until
        // every stored property is initialised.
        func makeBuffer(_ label: String) throws -> MTLBuffer {
            guard let b = device.makeBuffer(length: byteCount, options: .storageModeShared) else {
                throw GRError("failed to allocate \(byteCount) bytes for \(label)")
            }
            b.label = label
            return b
        }

        let desc = MTLTextureDescriptor()
        desc.textureType = .type2D
        desc.pixelFormat = .r8Uint
        desc.width = w
        desc.height = h
        desc.storageMode = .shared
        desc.usage = [.shaderRead, .shaderWrite]

        func view(_ buf: MTLBuffer, _ label: String) throws -> MTLTexture {
            guard let t = buf.makeTexture(descriptor: desc, offset: 0,
                                          bytesPerRow: rowStride) else {
                throw GRError("failed to create the r8Uint linear texture view for \(label) "
                            + "(stride \(rowStride), alignment \(align))")
            }
            t.label = label
            return t
        }

        let a = try makeBuffer("grid.A")
        let b = try makeBuffer("grid.B")
        let intentBuf = try makeBuffer("intent")

        guard let dbg = device.makeBuffer(length: MemoryLayout<UInt32>.stride * 16,
                                          options: .storageModeShared) else {
            throw GRError("failed to allocate the debug counter buffer")
        }
        dbg.label = "debug"

        self.grids = [a, b]
        self.intent = intentBuf
        self.debug = dbg
        self.gridTextures = [try view(a, "grid.A.tex"), try view(b, "grid.B.tex")]
        self.intentTexture = try view(intentBuf, "intent.tex")
    }

    func swap() { current ^= 1 }

    func zeroDebugCounters() {
        memset(debug.contents(), 0, MemoryLayout<UInt32>.stride * 16)
    }

    func debugCounters() -> [UInt32] {
        let p = debug.contents().bindMemory(to: UInt32.self, capacity: 16)
        return (0..<16).map { p[$0] }
    }

    /// Zero-copy CPU view of the live grid. Unified memory: this is the same
    /// physical page the GPU just wrote.
    func liveBytes() -> UnsafePointer<UInt8> {
        UnsafePointer(grids[current].contents().bindMemory(to: UInt8.self, capacity: bytes))
    }

    func uniforms(step: UInt64, pass: Int, seed: UInt32, chainDepth: Int, doubleBuffer: Bool) -> GRUniforms {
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
            flags:      doubleBuffer ? UInt32(GR_FLAG_DOUBLE_BUFFER) : 0
        )
    }
}
