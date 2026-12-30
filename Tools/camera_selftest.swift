import Foundation

// Standalone harness for Camera.swift + Brush.swift. Compiled with swiftc
// against those two files only -- they import Foundation and nothing else
// precisely so this is possible. This is the substitute for "test it by eye",
// which is forbidden.

var failures = 0
var checks = 0

func check(_ ok: Bool, _ what: String, _ detail: @autoclosure () -> String = "") {
    checks += 1
    if !ok {
        failures += 1
        print("FAIL  \(what)  \(detail())")
    }
}
func near(_ a: Double, _ b: Double, _ eps: Double = 1e-9) -> Bool { abs(a - b) <= eps }

// =========================================================================
// 1. THE SHADER AGREES WITH THE MOUSE.
//    Render.metal computes: base = origin + [[position]].xy * cellsPerPixel,
//    where [[position]].xy at pixel (i,j) is (i+0.5, j+0.5).
//    Camera.cell(atPixelX:y:) must produce the identical value for the mouse.
// =========================================================================
do {
    var cam = Camera(size: 2048, viewW: 1400, viewH: 1400)
    for zoomTarget in [cam.fitZoom, 1.0, 3.7, 40.0] {
        cam.zoomBy(zoomTarget / cam.zoom, aroundPixelX: 700, y: 700)
        for _ in 0..<400 { cam.advance(dt: 1.0 / 60.0) }
        for (i, j) in [(0, 0), (1, 1), (699, 350), (1399, 1399), (12, 987)] {
            let shaderBase = (x: cam.originX + (Double(i) + 0.5) * cam.cellsPerPixel,
                              y: cam.originY + (Double(j) + 0.5) * cam.cellsPerPixel)
            let mouse = cam.cell(atPixelX: Double(i) + 0.5, y: Double(j) + 0.5)
            check(near(shaderBase.x, mouse.x) && near(shaderBase.y, mouse.y),
                  "shader/mouse agree at zoom \(cam.zoom) pixel (\(i),\(j))",
                  "\(shaderBase) vs \(mouse)")
        }
    }
}

// =========================================================================
// 2. pixel() is the exact inverse of cell().
// =========================================================================
do {
    var cam = Camera(size: 4096, viewW: 1280, viewH: 800)
    cam.zoomBy(8.0, aroundPixelX: 640, y: 400)
    for _ in 0..<400 { cam.advance(dt: 1.0 / 60.0) }
    var maxErr = 0.0
    for k in 0..<200 {
        let px = Double(k) * 6.3, py = Double(k) * 3.9
        let c = cam.cell(atPixelX: px, y: py)
        let back = cam.pixel(atCellX: c.x, y: c.y)
        maxErr = max(maxErr, max(abs(back.x - px), abs(back.y - py)))
    }
    check(maxErr < 1e-9, "cell/pixel round trip", "max err \(maxErr)")
}

// =========================================================================
// 3. AT FIT ZOOM THE WHOLE WORLD IS ON SCREEN AND NOTHING MORE.
//    Square window: pixel 0 maps to cell 0.0, the last pixel edge to size.
// =========================================================================
do {
    let cam = Camera(size: 2048, viewW: 1400, viewH: 1400)
    let tl = cam.cell(atPixelX: 0, y: 0)
    let br = cam.cell(atPixelX: 1400, y: 1400)
    check(near(tl.x, 0) && near(tl.y, 0), "fit zoom top-left is cell (0,0)", "\(tl)")
    check(near(br.x, 2048) && near(br.y, 2048), "fit zoom bottom-right is cell (size,size)", "\(br)")
    check(near(cam.zoom, 1400.0 / 2048.0), "fit zoom value", "\(cam.zoom)")
}

// Non-square window: the world is centred on the letterboxed axis and fully
// visible on both.
do {
    let cam = Camera(size: 1000, viewW: 1600, viewH: 800)
    check(near(cam.zoom, 0.8), "fit zoom is the MIN of the two axes", "\(cam.zoom)")
    let tl = cam.cell(atPixelX: 0, y: 0)
    let br = cam.cell(atPixelX: 1600, y: 800)
    check(tl.x < 0 && tl.y >= -1e-9, "wide window letterboxes on x only", "\(tl)")
    check(br.x > 1000 && near(br.y, 1000), "wide window shows all of y", "\(br)")
    check(near((tl.x + br.x) / 2, 500), "world centred on the letterboxed axis", "\(tl.x) \(br.x)")
}

// =========================================================================
// 4. ZOOM TO CURSOR: the cell under the pointer stays under the pointer,
//    through the whole easing, not just at the end.
// =========================================================================
do {
    var cam = Camera(size: 2048, viewW: 1400, viewH: 1400)
    // Move somewhere interior first so clamping is not what holds the anchor.
    cam.zoomBy(6.0, aroundPixelX: 700, y: 700)
    for _ in 0..<400 { cam.advance(dt: 1.0 / 60.0) }

    let px = 900.0, py = 300.0
    let before = cam.cell(atPixelX: px, y: py)
    cam.zoomBy(2.0, aroundPixelX: px, y: py)
    var worst = 0.0
    for _ in 0..<400 {
        cam.advance(dt: 1.0 / 60.0)
        let c = cam.cell(atPixelX: px, y: py)
        worst = max(worst, max(abs(c.x - before.x), abs(c.y - before.y)))
    }
    check(worst < 1e-9, "zoom keeps the anchor cell under the cursor", "worst drift \(worst) cells")
    check(near(cam.zoom, cam.zoomTarget, 1e-6), "zoom converges to its target",
          "\(cam.zoom) vs \(cam.zoomTarget)")
}

// =========================================================================
// 5. PAN: one pixel of mouse travel moves the world exactly one pixel,
//    at any zoom, and the sign is "the world follows the pointer".
// =========================================================================
do {
    var cam = Camera(size: 4096, viewW: 1000, viewH: 1000)
    cam.zoomBy(10.0, aroundPixelX: 500, y: 500)
    for _ in 0..<400 { cam.advance(dt: 1.0 / 60.0) }
    let probe = 500.0
    let before = cam.cell(atPixelX: probe, y: probe)
    cam.pan(byPixelsX: 25, y: -13)
    let after = cam.cell(atPixelX: probe, y: probe)
    check(near(after.x - before.x, -25 * cam.cellsPerPixel, 1e-9),
          "pan dx moves the world with the pointer", "\(after.x - before.x)")
    check(near(after.y - before.y, 13 * cam.cellsPerPixel, 1e-9),
          "pan dy moves the world with the pointer", "\(after.y - before.y)")
}

// =========================================================================
// 6. YOU CANNOT GET LOST. No pan or zoom-out ever shows outside the world
//    when the world is bigger than the viewport, and zoom never goes below fit.
// =========================================================================
do {
    var cam = Camera(size: 512, viewW: 900, viewH: 700)
    var rng = SystemRandomNumberGenerator()
    var everOutside = false
    var everBelowFit = false
    for step in 0..<4000 {
        switch step % 3 {
        case 0:
            cam.pan(byPixelsX: Double.random(in: -900...900, using: &rng),
                    y: Double.random(in: -900...900, using: &rng))
        case 1:
            cam.zoomBy(Double.random(in: 0.2...5.0, using: &rng),
                       aroundPixelX: Double.random(in: 0...900, using: &rng),
                       y: Double.random(in: 0...700, using: &rng))
        default:
            cam.advance(dt: 1.0 / 60.0)
        }
        if cam.zoom < cam.fitZoom - 1e-12 { everBelowFit = true }
        let tl = cam.cell(atPixelX: 0, y: 0)
        let br = cam.cell(atPixelX: cam.viewW, y: cam.viewH)
        // Only axes where the world is larger than the viewport must be covered.
        if br.x - tl.x <= 512 && (tl.x < -1e-9 || br.x > 512 + 1e-9) { everOutside = true }
        if br.y - tl.y <= 512 && (tl.y < -1e-9 || br.y > 512 + 1e-9) { everOutside = true }
        check(cam.zoom.isFinite && cam.centreX.isFinite && cam.centreY.isFinite,
              "camera stays finite at step \(step)")
        if failures > 0 { break }
    }
    check(!everOutside, "clamping never lets the viewport leave the world")
    check(!everBelowFit, "zoom never goes below fit")
}

// =========================================================================
// 7. BRUSH: never writes the halo, writes a disc, erases to the void cell,
//    and gives every painted cell its own regA.
// =========================================================================
func makeWorld(size: Int, halo: Int) -> (World, UnsafeMutablePointer<UInt32>, Int) {
    let stride = size + 2 * halo + 7          // deliberately > width, as Grid does
    let count = stride * (size + 2 * halo)
    let p = UnsafeMutablePointer<UInt32>.allocate(capacity: count)
    p.initialize(repeating: 0xDEADBEEF, count: count)
    let t = UnsafeMutablePointer<UInt16>.allocate(capacity: count)
    t.initialize(repeating: 0, count: count)
    return (World(cells: p, stride: stride, halo: halo, size: size,
                  temps: t, authorTemp: { _ in 1 }), p, count)
}

do {
    let size = 64, halo = 16
    let (w, p, count) = makeWorld(size: size, halo: halo)
    var b = Brush(seed: 7)
    b.material = 2
    b.radius = 8
    // Stamp hard into the top-left corner: most of the disc is off-world.
    b.stamp(into: w, cellX: 0.5, cellY: 0.5, erase: false)

    var wroteHalo = false
    var interiorPainted = 0
    for y in 0..<(size + 2 * halo) {
        for x in 0..<(size + 2 * halo) {
            let v = p[y * w.stride + x]
            let interior = x >= halo && x < halo + size && y >= halo && y < halo + size
            if !interior && v != 0xDEADBEEF { wroteHalo = true }
            if interior && v != 0xDEADBEEF { interiorPainted += 1 }
        }
    }
    check(!wroteHalo, "brush never writes outside the interior")
    // Quarter disc of radius 8.5 centred on cell (0,0): count it directly.
    var expect = 0
    for y in 0...8 { for x in 0...8 {
        if Double(x * x + y * y) <= 8.5 * 8.5 { expect += 1 }
    } }
    check(interiorPainted == expect, "corner stamp paints exactly the in-world part of the disc",
          "\(interiorPainted) vs \(expect)")
    p.deallocate()
    _ = count
}

do {
    let size = 128, halo = 16
    let (w, p, _) = makeWorld(size: size, halo: halo)
    var b = Brush(seed: 3)
    b.material = 3
    b.radius = 5
    b.stamp(into: w, cellX: 64.2, cellY: 64.9, erase: false)

    var mats = Set<UInt32>()
    var regAs = Set<UInt32>()
    var painted = 0
    for y in 0..<size { for x in 0..<size {
        let v = p[(y + halo) * w.stride + (x + halo)]
        if v == 0xDEADBEEF { continue }
        painted += 1
        mats.insert(v & 0xFF)
        regAs.insert((v >> 8) & 0xFF)
        // The disc is centred on the FLOOR of the fractional cell.
        let dx = Double(x - 64), dy = Double(y - 64)
        check(dx * dx + dy * dy <= 5.5 * 5.5, "painted cell inside the disc", "(\(x),\(y))")
    } }
    check(mats == [3], "every painted cell holds the selected material", "\(mats)")
    check(regAs.count > 20, "regA is randomised per cell -- not flat plastic",
          "\(regAs.count) distinct values over \(painted) cells")
    check((0..<UInt32(0xFF)).contains(where: { _ in true }), "sanity")

    // Erase writes the exact all-zero void cell (gr_void_cell()).
    b.stamp(into: w, cellX: 64.2, cellY: 64.9, erase: true)
    var allZero = true
    for y in 0..<size { for x in 0..<size {
        let v = p[(y + halo) * w.stride + (x + halo)]
        if v != 0xDEADBEEF && v != 0 { allZero = false }
    } }
    check(allZero, "erase writes the all-zero void cell")
    p.deallocate()
}

// Stroke continuity: a fast drag must leave no BREAK even with a 1-cell brush.
//
// The property tested is the one that matters and the one Brush.stroke
// guarantees: the painted set is a SINGLE 8-CONNECTED COMPONENT containing both
// endpoints, and contains no cell far from the segment. (The stricter
// "supercover" property -- every cell the ideal line clips, however briefly --
// is deliberately NOT met: no fixed stamp spacing can meet it, since a line can
// occupy a corner cell for an arbitrarily short interval, and painting it would
// draw a line fatter than the one the user drew.)
func strokeCheck(radius: Int, from a: (x: Double, y: Double), to b2: (x: Double, y: Double)) {
    let size = 220, halo = 16
    let (w, p, _) = makeWorld(size: size, halo: halo)
    var b = Brush(seed: 11)
    b.material = 1
    b.radius = radius
    b.stroke(into: w, from: a, to: b2, erase: false)

    func painted(_ x: Int, _ y: Int) -> Bool {
        guard x >= 0, x < size, y >= 0, y < size else { return false }
        return p[(y + halo) * w.stride + (x + halo)] != 0xDEADBEEF
    }
    let start = (Int(a.x), Int(a.y)), end = (Int(b2.x), Int(b2.y))
    check(painted(start.0, start.1), "r\(radius) stroke paints its start cell")
    check(painted(end.0, end.1), "r\(radius) stroke paints its end cell")

    var total = 0
    for y in 0..<size { for x in 0..<size where painted(x, y) { total += 1 } }

    var seen = Set<Int>()
    var stack = [start.1 * size + start.0]
    seen.insert(stack[0])
    while let k = stack.popLast() {
        let cx = k % size, cy = k / size
        for dy in -1...1 { for dx in -1...1 {
            let nx = cx + dx, ny = cy + dy
            guard painted(nx, ny) else { continue }
            let nk = ny * size + nx
            if seen.insert(nk).inserted { stack.append(nk) }
        } }
    }
    check(seen.count == total,
          "r\(radius) stroke is one 8-connected component",
          "\(seen.count) reachable of \(total) painted")
    check(seen.contains(end.1 * size + end.0),
          "r\(radius) stroke connects start to end")

    // No stray cell further from the segment than the brush can reach.
    let vx = b2.x - a.x, vy = b2.y - a.y
    let vv = vx * vx + vy * vy
    var worst = 0.0
    for y in 0..<size { for x in 0..<size where painted(x, y) {
        let px = Double(x) - a.x, py = Double(y) - a.y
        let t = min(max((px * vx + py * vy) / vv, 0), 1)
        let dx = px - vx * t, dy = py - vy * t
        worst = max(worst, (dx * dx + dy * dy).squareRoot())
    } }
    check(worst <= Double(radius) + 1.5, "r\(radius) stroke paints nothing far from the segment",
          "worst \(worst)")
    p.deallocate()
}

strokeCheck(radius: 0, from: (x: 10.5, y: 10.5), to: (x: 180.5, y: 120.5))
strokeCheck(radius: 0, from: (x: 200.4, y: 12.1), to: (x: 11.7, y: 199.3))
strokeCheck(radius: 6, from: (x: 20.0, y: 20.0), to: (x: 190.0, y: 60.0))
strokeCheck(radius: 1, from: (x: 30.0, y: 200.0), to: (x: 200.0, y: 30.0))

print(failures == 0
      ? "PASS  \(checks) checks, 0 failures"
      : "FAILED  \(failures) of \(checks) checks")
exit(failures == 0 ? 0 : 1)
