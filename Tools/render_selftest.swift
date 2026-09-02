import Foundation
import Metal

// Headless GPU check. NO WINDOW IS OPENED. Renders the world through the real
// render pipeline into an offscreen texture and asks: does the fragment shader
// put the cell where Camera.swift says it is?
//
// This is the off-by-one that "you cannot test by eye" -- so it is tested by
// pixels instead.

var failures = 0, checks = 0
func check(_ ok: Bool, _ what: String, _ d: @autoclosure () -> String = "") {
    checks += 1
    if !ok { failures += 1; print("FAIL  \(what)  \(d())") }
}

struct GRUniformsMirror {
    var width: UInt32 = 0, height: UInt32 = 0, stride: UInt32 = 0
    var halo: UInt32 = 0, size: UInt32 = 0
    var stepLo: UInt32 = 0, stepHi: UInt32 = 0, phase: UInt32 = 0, pass: UInt32 = 0
    var seed: UInt32 = 0, chainDepth: UInt32 = 0, flags: UInt32 = 0
}

let libPath = CommandLine.arguments[1]
let dev = MTLCreateSystemDefaultDevice()!
let queue = dev.makeCommandQueue()!
let lib = try dev.makeLibrary(URL: URL(fileURLWithPath: libPath))

// --- palette, straight out of gMaterials ---------------------------------
let MAT_MAX = 16
let palBuf = dev.makeBuffer(length: MAT_MAX * 4, options: .storageModeShared)!
do {
    let pso = try dev.makeComputePipelineState(function: lib.makeFunction(name: "palette_dump")!)
    let cb = queue.makeCommandBuffer()!
    let e = cb.makeComputeCommandEncoder()!
    e.setComputePipelineState(pso)
    e.setBuffer(palBuf, offset: 0, index: 0)
    e.dispatchThreads(MTLSize(width: MAT_MAX, height: 1, depth: 1),
                      threadsPerThreadgroup: MTLSize(width: MAT_MAX, height: 1, depth: 1))
    e.endEncoding(); cb.commit(); cb.waitUntilCompleted()
}
let pal = palBuf.contents().bindMemory(to: UInt8.self, capacity: MAT_MAX * 4)
let stone = (r: pal[1 * 4], g: pal[1 * 4 + 1], b: pal[1 * 4 + 2])
let empty = (r: pal[0 * 4], g: pal[0 * 4 + 1], b: pal[0 * 4 + 2])
print("palette: EMPTY=\(empty) STONE=\(stone) SAND=(\(pal[8]),\(pal[9]),\(pal[10]))")
check(stone != empty, "palette_dump returns distinct rows")
check(pal[15 * 4] == 255 && pal[15 * 4 + 1] == 0 && pal[15 * 4 + 2] == 255,
      "unused rows are the magenta tell", "\(pal[60]),\(pal[61]),\(pal[62])")

// --- a world -------------------------------------------------------------
let SIZE = 64, HALO = 16
let W = SIZE + 2 * HALO
let STRIDE = 128
let cellCount = STRIDE * W
let gridBuf = dev.makeBuffer(length: cellCount * 4, options: .storageModeShared)!
let cells = gridBuf.contents().bindMemory(to: UInt32.self, capacity: cellCount)

func packed(_ m: UInt32, regA: UInt32 = 128) -> UInt32 { m | (regA << 8) }
func put(_ x: Int, _ y: Int, _ m: UInt32) { cells[(y + HALO) * STRIDE + (x + HALO)] = packed(m) }
func clearWorld() {
    for i in 0..<cellCount { cells[i] = packed(1) }        // halo is STONE
    for y in 0..<SIZE { for x in 0..<SIZE { put(x, y, 0) } }
}
clearWorld()

let td = MTLTextureDescriptor()
td.textureType = .type2D
td.pixelFormat = .rgba8Uint
td.width = W; td.height = W
td.storageMode = .shared
td.usage = [.shaderRead, .shaderWrite]
let gridTex = gridBuf.makeTexture(descriptor: td, offset: 0, bytesPerRow: STRIDE * 4)!

var u = GRUniformsMirror()
u.width = UInt32(W); u.height = UInt32(W); u.stride = UInt32(STRIDE)
u.halo = UInt32(HALO); u.size = UInt32(SIZE); u.chainDepth = 16

// --- render pipeline -----------------------------------------------------
let rd = MTLRenderPipelineDescriptor()
rd.vertexFunction = lib.makeFunction(name: "render_vertex")
rd.fragmentFunction = lib.makeFunction(name: "render_fragment")
rd.colorAttachments[0].pixelFormat = .bgra8Unorm
let rps = try dev.makeRenderPipelineState(descriptor: rd)

func render(width: Int, height: Int, cam: Camera,
            cursor: (x: Double, y: Double)?, radius: Double) -> [UInt8] {
    let od = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                                                      width: width, height: height,
                                                      mipmapped: false)
    od.usage = [.renderTarget, .shaderRead]
    od.storageMode = .shared
    let out = dev.makeTexture(descriptor: od)!

    let rpd = MTLRenderPassDescriptor()
    rpd.colorAttachments[0].texture = out
    rpd.colorAttachments[0].loadAction = .clear
    rpd.colorAttachments[0].storeAction = .store
    rpd.colorAttachments[0].clearColor = MTLClearColor(red: 1, green: 0, blue: 0, alpha: 1)

    let cb = queue.makeCommandBuffer()!
    let e = cb.makeRenderCommandEncoder(descriptor: rpd)!
    e.setRenderPipelineState(rps)
    e.setFragmentTexture(gridTex, index: 0)
    var uu = u
    e.setFragmentBytes(&uu, length: MemoryLayout<GRUniformsMirror>.stride, index: 3)
    let block = cam.gpuBlock(cursorCellX: cursor?.x ?? 0, cursorCellY: cursor?.y ?? 0,
                             brushRadius: radius, cursorValid: cursor != nil)
    block.withUnsafeBytes { raw in
        e.setFragmentBytes(raw.baseAddress!, length: raw.count, index: 4)
    }
    e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    e.endEncoding(); cb.commit(); cb.waitUntilCompleted()

    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    bytes.withUnsafeMutableBytes { p in
        out.getBytes(p.baseAddress!, bytesPerRow: width * 4,
                     from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
    }
    return bytes            // BGRA
}

/// Classify a rendered pixel: 2 = stone, 1 = empty (in-world void), 0 = outside.
func classify(_ px: [UInt8], _ w: Int, _ x: Int, _ y: Int) -> Int {
    let i = (y * w + x) * 4
    let b = Double(px[i]) / 255, g = Double(px[i + 1]) / 255, r = Double(px[i + 2]) / 255
    let luma = 0.3 * r + 0.6 * g + 0.1 * b
    if luma > 0.20 { return 2 }
    if luma > 0.035 { return 1 }
    return 0
}

// =========================================================================
// A. ONE STONE CELL LANDS ON EXACTLY THE PIXELS Camera SAYS IT SHOULD.
// =========================================================================
for (target, pan) in [(4.0, 0.0), (4.0, 1.0), (8.0, 0.0), (1.0, 0.0), (13.0, 3.0)] {
    clearWorld()
    let cellX = 7, cellY = 13
    put(cellX, cellY, 1)

    let VW = 256.0, VH = 256.0
    var cam = Camera(size: SIZE, viewW: VW, viewH: VH)
    cam.zoomBy(target / cam.zoom, aroundPixelX: VW / 2, y: VH / 2)
    for _ in 0..<600 { cam.advance(dt: 1.0 / 60.0) }
    // Centre the camera on the target cell so it is on screen at every zoom.
    let cp = cam.pixel(atCellX: Double(cellX) + 0.5, y: Double(cellY) + 0.5)
    cam.pan(byPixelsX: VW / 2 - cp.x, y: VH / 2 - cp.y)
    if pan != 0 { cam.pan(byPixelsX: pan, y: pan) }
    cam.advance(dt: 1.0 / 60.0)

    let px = render(width: Int(VW), height: Int(VH), cam: cam, cursor: nil, radius: 0)

    var mismatched = 0, stonePixels = 0
    for j in 0..<Int(VH) {
        for i in 0..<Int(VW) {
            // What Camera says this pixel shows.
            let c = cam.cell(atPixelX: Double(i) + 0.5, y: Double(j) + 0.5)
            let expect: Int
            if c.x < 0 || c.y < 0 || c.x >= Double(SIZE) || c.y >= Double(SIZE) {
                expect = 0
            } else if Int(c.x.rounded(.down)) == cellX && Int(c.y.rounded(.down)) == cellY {
                expect = 2
            } else {
                expect = 1
            }
            let got = classify(px, Int(VW), i, j)
            if expect == 2 { stonePixels += 1 }
            if got != expect { mismatched += 1 }
        }
    }
    check(mismatched == 0,
          "zoom \(target) pan \(pan): every pixel shows the cell Camera says",
          "\(mismatched) mismatched of \(Int(VW * VH))")
    check(stonePixels > 0, "zoom \(target): the stone cell is on screen", "\(stonePixels)px")
}

// =========================================================================
// B. THE BOX FILTER ONLY ENGAGES WHEN A PIXEL COVERS >1 CELL, and a
//    zoomed-out view of a full world is not black.
// =========================================================================
do {
    clearWorld()
    for y in 0..<SIZE { for x in 0..<SIZE where (x ^ y) & 1 == 0 { put(x, y, 1) } }
    let cam = Camera(size: SIZE, viewW: 64, viewH: 64)      // 1 px = 1 cell
    let px = render(width: 64, height: 64, cam: cam, cursor: nil, radius: 0)
    var stones = 0, empties = 0
    for j in 0..<64 { for i in 0..<64 {
        switch classify(px, 64, i, j) { case 2: stones += 1; case 1: empties += 1; default: break }
    } }
    check(stones == 2048 && empties == 2048,
          "at 1 px/cell the checkerboard is exact, no filtering", "\(stones)/\(empties)")

    // Half scale: every pixel covers 2x2 cells = exactly 2 stone + 2 empty, so
    // the box filter must produce a UNIFORM mid grey everywhere.
    let cam2 = Camera(size: SIZE, viewW: 32, viewH: 32)
    let px2 = render(width: 32, height: 32, cam: cam2, cursor: nil, radius: 0)
    var vals = Set<UInt8>()
    for j in 0..<32 { for i in 0..<32 { vals.insert(px2[(j * 32 + i) * 4 + 1]) } }
    check(vals.count == 1, "box filter averages a 2x2 footprint uniformly", "\(vals.sorted())")
    let g = Double(vals.first!) / 255.0
    check(g > Double(empty.g) / 255.0 && g < Double(stone.g) / 255.0,
          "the average lies between the two materials", "\(g)")
}

// =========================================================================
// C. THE BRUSH RING IS DRAWN WHERE THE BRUSH WILL PAINT.
// =========================================================================
do {
    clearWorld()
    let VW = 256.0
    var cam = Camera(size: SIZE, viewW: VW, viewH: VW)
    cam.zoomBy(4.0 / cam.zoom, aroundPixelX: VW / 2, y: VW / 2)
    for _ in 0..<600 { cam.advance(dt: 1.0 / 60.0) }
    let cursor = (x: 32.0, y: 32.0)
    let px = render(width: Int(VW), height: Int(VW), cam: cam, cursor: cursor, radius: 6)

    // The ring must be centred on the cursor cell and have radius ~6.5 cells.
    var minR = Double.infinity, maxR = 0.0, ringPixels = 0
    for j in 0..<Int(VW) { for i in 0..<Int(VW) {
        let k = (j * Int(VW) + i) * 4
        // ring is 55% white over near-black empty -> clearly the brightest thing
        if Double(px[k + 1]) / 255.0 > 0.5 {
            ringPixels += 1
            let c = cam.cell(atPixelX: Double(i) + 0.5, y: Double(j) + 0.5)
            let d = ((c.x - cursor.x) * (c.x - cursor.x) + (c.y - cursor.y) * (c.y - cursor.y)).squareRoot()
            minR = min(minR, d); maxR = max(maxR, d)
        }
    } }
    check(ringPixels > 100, "the brush ring is drawn", "\(ringPixels) px")
    check(abs(minR - 6.5) < 0.6 && abs(maxR - 6.5) < 0.6,
          "the ring sits at radius+0.5 cells, matching what Brush.stamp fills",
          "min \(minR) max \(maxR)")

    // And it disappears when the pointer leaves the view.
    let px2 = render(width: Int(VW), height: Int(VW), cam: cam, cursor: nil, radius: 6)
    var bright = 0
    for j in 0..<Int(VW) { for i in 0..<Int(VW)
        where Double(px2[(j * Int(VW) + i) * 4 + 1]) / 255.0 > 0.5 { bright += 1 } }
    check(bright == 0, "no ring when the cursor is outside the view", "\(bright) px")
}

// =========================================================================
// D. count_live counts exactly the non-void INTERIOR cells (never the halo).
// =========================================================================
do {
    let pso = try dev.makeComputePipelineState(function: lib.makeFunction(name: "count_live")!)
    let counter = dev.makeBuffer(length: 4, options: .storageModeShared)!

    func liveCount() -> UInt32 {
        memset(counter.contents(), 0, 4)
        let cb = queue.makeCommandBuffer()!
        let e = cb.makeComputeCommandEncoder()!
        e.setComputePipelineState(pso)
        e.setTexture(gridTex, index: 0)
        e.setBuffer(counter, offset: 0, index: 1)
        var uu = u
        e.setBytes(&uu, length: MemoryLayout<GRUniformsMirror>.stride, index: 3)
        e.dispatchThreads(MTLSize(width: SIZE, height: SIZE, depth: 1),
                          threadsPerThreadgroup: MTLSize(width: 32, height: 8, depth: 1))
        e.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        return counter.contents().bindMemory(to: UInt32.self, capacity: 1).pointee
    }

    clearWorld()
    check(liveCount() == 0, "empty world counts 0 despite a solid STONE halo", "\(liveCount())")

    var expect = 0
    for y in 0..<SIZE { for x in 0..<SIZE where (x * 7 + y * 3) % 5 == 0 {
        put(x, y, UInt32(1 + (x + y) % 9)); expect += 1
    } }
    let got = liveCount()
    check(Int(got) == expect, "live count matches the cells written", "\(got) vs \(expect)")

    for y in 0..<SIZE { for x in 0..<SIZE { put(x, y, 2) } }
    check(liveCount() == UInt32(SIZE * SIZE), "a full world counts size^2", "\(liveCount())")
}

print(failures == 0 ? "PASS  \(checks) checks, 0 failures"
                    : "FAILED  \(failures) of \(checks) checks")
exit(failures == 0 ? 0 : 1)
