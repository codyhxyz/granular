import Foundation

/// The screen <-> world transform for window mode. Pure arithmetic: no AppKit,
/// no Metal, no globals. That is deliberate -- it is the one piece of the
/// interface whose correctness cannot be checked by looking at the window, so
/// it has to be checkable by running it. See `Tools/camera_selftest.swift`.
///
/// ==========================================================================
/// CONVENTIONS, STATED ONCE
/// ==========================================================================
///  * A CELL coordinate is INTERIOR: x,y in [0, size). The halo is not
///    addressable through the camera at all; `Brush` and the fragment shader
///    add it at the point of access. Halo thickness is an implementation
///    detail with no physical meaning (GranularCommon.h) and the camera must
///    not acquire an opinion about it.
///  * y grows DOWNWARD, matching the grid: row 0 is the top of the world.
///  * A PIXEL coordinate is a DRAWABLE pixel (backing store), never a point.
///    Origin is the top-left of the drawable, y down. This is exactly the space
///    Metal's [[position]].xy lives in, so the shader and the mouse agree by
///    construction rather than by luck.
///  * `zoom` is drawable pixels per cell.
///
/// EVERYTHING derives from one equation, the same one Render.metal uses:
///
///     cellF = origin + pixel * cellsPerPixel
///     origin = centre - 0.5 * viewport * cellsPerPixel
///
/// The inverse, used to place the HUD-free brush ring and nothing else, is
///     pixel = (cellF - origin) * zoom
struct Camera {

    /// Interior edge length of the world, in cells.
    private(set) var size: Double
    /// Drawable size, in pixels.
    private(set) var viewW: Double
    private(set) var viewH: Double

    /// Pixels per cell, as currently displayed. Smoothed toward `zoomTarget`.
    private(set) var zoom: Double
    /// Where `zoom` is heading. Set by scroll/pinch; `advance` chases it.
    private(set) var zoomTarget: Double

    /// Interior cell coordinate displayed at the centre of the viewport.
    private(set) var centreX: Double
    private(set) var centreY: Double

    // Zoom-to-cursor. While a zoom is in flight we hold the cell that was under
    // the cursor when it started and re-solve the centre every frame so that
    // cell stays put. Without this the world slides out from under the pointer
    // during the smoothing and the zoom feels like it is fighting you.
    private var anchorPixelX: Double = 0
    private var anchorPixelY: Double = 0
    private var anchorCellX: Double = 0
    private var anchorCellY: Double = 0
    private var hasAnchor: Bool = false

    /// Hard ceiling on magnification. 40 px/cell is a grain filling a fat
    /// thumbnail -- past that there is nothing further to see.
    static let maxZoom: Double = 40.0
    /// Time constant of the zoom easing, seconds. ~70 ms reads as immediate but
    /// still carries the eye through the scale change, which is the point:
    /// PRD criterion 13 is that the transition MAKES THE SCALE LEGIBLE, and an
    /// instant jump does not.
    static let zoomTau: Double = 0.07

    init(size: Int, viewW: Double, viewH: Double) {
        self.size = Double(max(1, size))
        self.viewW = max(1, viewW)
        self.viewH = max(1, viewH)
        // Open on the WHOLE WORLD. The value proposition is a world tens of
        // times larger than the screen; the first frame should say so.
        let fit = min(self.viewW / self.size, self.viewH / self.size)
        self.zoom = fit
        self.zoomTarget = fit
        self.centreX = self.size * 0.5
        self.centreY = self.size * 0.5
    }

    // --- derived ----------------------------------------------------------

    /// Zoom at which the entire world is visible. Also the minimum: you cannot
    /// zoom out past the world, so you can never get lost in empty space.
    var fitZoom: Double { min(viewW / size, viewH / size) }
    var minZoom: Double { fitZoom }
    var maxZoomClamped: Double { max(fitZoom, Camera.maxZoom) }

    var cellsPerPixel: Double { 1.0 / zoom }
    var originX: Double { centreX - 0.5 * viewW / zoom }
    var originY: Double { centreY - 0.5 * viewH / zoom }

    /// Drawable pixel -> interior cell coordinate (fractional, unclamped).
    /// The integer cell a pixel shows is `floor` of this.
    func cell(atPixelX px: Double, y py: Double) -> (x: Double, y: Double) {
        (originX + px * cellsPerPixel, originY + py * cellsPerPixel)
    }

    /// Interior cell coordinate -> drawable pixel. Exact inverse of `cell`.
    func pixel(atCellX cx: Double, y cy: Double) -> (x: Double, y: Double) {
        ((cx - originX) * zoom, (cy - originY) * zoom)
    }

    // --- mutation ---------------------------------------------------------

    mutating func setViewport(w: Double, h: Double) {
        guard w > 0, h > 0 else { return }
        viewW = w
        viewH = h
        zoomTarget = min(max(zoomTarget, minZoom), maxZoomClamped)
        zoom = min(max(zoom, minZoom), maxZoomClamped)
        hasAnchor = false
        clampCentre()
    }

    /// Multiply the zoom TARGET, keeping the cell currently under
    /// (pixelX, pixelY) under that same pixel as the easing plays out.
    mutating func zoomBy(_ factor: Double, aroundPixelX px: Double, y py: Double) {
        guard factor.isFinite, factor > 0 else { return }
        let anchor = cell(atPixelX: px, y: py)
        anchorPixelX = px
        anchorPixelY = py
        anchorCellX = anchor.x
        anchorCellY = anchor.y
        hasAnchor = true
        zoomTarget = min(max(zoomTarget * factor, minZoom), maxZoomClamped)
    }

    /// Drag the world with the pointer: a pixel of mouse travel moves the world
    /// exactly one pixel, at any zoom.
    mutating func pan(byPixelsX dx: Double, y dy: Double) {
        hasAnchor = false
        centreX -= dx * cellsPerPixel
        centreY -= dy * cellsPerPixel
        clampCentre()
    }

    /// Advance the zoom easing by `dt` seconds. Interpolation is in LOG space,
    /// so a 2x zoom takes the same time whether you are at 0.5 px/cell or 20 --
    /// which is what makes the whole-world-to-single-grain sweep feel uniform
    /// rather than crawling at one end and snapping at the other.
    mutating func advance(dt: Double) {
        let d = max(0.0, min(dt.isFinite ? dt : 0.0, 0.1))
        let target = min(max(zoomTarget, minZoom), maxZoomClamped)
        let lz = log(zoom)
        let lt = log(target)

        // ORDER MATTERS. The final snap is still a change of zoom, so the
        // anchor has to be re-solved for it BEFORE the anchor is dropped --
        // otherwise the last 0.01% of the easing moves the world under a
        // stationary cursor. Measured as ~0.004 cells of drift per zoom
        // gesture before this was reordered; small, but it accumulates over a
        // session and it is exactly the kind of thing that makes a brush feel
        // untrustworthy without ever looking wrong.
        var settled = false
        if abs(lt - lz) < 1e-4 {
            zoom = target
            settled = true
        } else {
            let k = 1.0 - exp(-d / Camera.zoomTau)
            zoom = exp(lz + (lt - lz) * k)
        }

        if hasAnchor {
            // Solve centre so that anchorCell lands on anchorPixel:
            //     anchorCell = origin + anchorPixel * cpp
            //     origin     = centre - 0.5 * viewport * cpp
            let cpp = cellsPerPixel
            centreX = anchorCellX - anchorPixelX * cpp + 0.5 * viewW * cpp
            centreY = anchorCellY - anchorPixelY * cpp + 0.5 * viewH * cpp
            if settled { hasAnchor = false }
        }
        clampCentre()
    }

    /// Keep the viewport over the world. Along an axis where the world is
    /// bigger than the viewport, the visible rect stays inside [0, size]; along
    /// an axis where it is smaller (letterboxing at fit zoom in a non-square
    /// window) the world is centred. You cannot pan into the void.
    mutating func clampCentre() {
        let visW = viewW * cellsPerPixel
        let visH = viewH * cellsPerPixel
        if visW >= size {
            centreX = size * 0.5
        } else {
            centreX = min(max(centreX, visW * 0.5), size - visW * 0.5)
        }
        if visH >= size {
            centreY = size * 0.5
        } else {
            centreY = min(max(centreY, visH * 0.5), size - visH * 0.5)
        }
    }

    /// The eight floats `GRCameraBlock` in Render.metal expects, in order.
    /// All scalars on purpose: no vector alignment rule for the two sides to
    /// disagree about.
    func gpuBlock(cursorCellX: Double, cursorCellY: Double,
                  brushRadius: Double, cursorValid: Bool,
                  view: Int = 0) -> [Float] {
        [Float(originX), Float(originY), Float(cellsPerPixel),
         Float(cursorCellX), Float(cursorCellY), Float(brushRadius),
         cursorValid ? 1.0 : 0.0, Float(view)]
    }
}
