import AppKit
import MetalKit

// ===========================================================================
//  Controls -- everything the human is currently doing.
// ===========================================================================
//
//  NO APPKIT EVENT HANDLER EVER TOUCHES THE GRID. Events only mutate this
//  object; `WindowMode.draw` reads it and applies it at the one point in the
//  frame where the GPU is known to be idle on the grid. That is the entire
//  synchronisation story for painting into unified memory, and keeping it to
//  one sentence is why input is a state bag rather than a pile of callbacks.
//
final class Controls {

    var camera: Camera
    var brush: Brush

    /// Simulation gating. Pause and single-step exist so a human can stop the
    /// world and look at it (PRD "feel and scale"); they are the only two
    /// controls in the build that are not paint, pick, or camera.
    var paused = false
    var singleStepPending = false

    /// Last mouse position, in DRAWABLE PIXELS (see Camera). Kept in pixel
    /// space, not cell space, because the camera moves under a stationary
    /// cursor during a zoom -- the cell has to be re-derived every frame.
    var mousePixel: (x: Double, y: Double)? = nil
    var mouseInside = false

    /// nil = not painting. false = paint the selected material, true = erase.
    var strokeErasing: Bool? = nil
    /// Where the current stroke last stamped, in interior cell coordinates.
    var strokeLastCell: (x: Double, y: Double)? = nil

    /// Set when a stroke begins; the first stamp that lands takes the undo
    /// snapshot and clears it.
    var strokeNeedsSnapshot = false

    /// Whole-world edits asked for by the menu, applied by the next frame.
    enum WorldAction { case load(SceneKind), restart, undo, redo }
    var worldActions: [WorldAction] = []
    /// Mirrors of the renderer's history, for menu validation.
    var canUndo = false
    var canRedo = false

    var panning = false

    /// Accumulator so a trackpad's fractional scroll deltas still produce
    /// whole-step brush-radius changes.
    var radiusScrollAccum: Double = 0

    /// WHICH VIEW MODE THE WINDOW DRAWS. 0 = material, 1 = the medium's
    /// PRESSURE, 2 = the medium's VELOCITY (`v` cycles). Mirrors GR_VIEW_* in
    /// Kernels/Render.metal and `ViewMode` in Measure.swift -- one number,
    /// three renderers, because GR_PNG= is the documented pre-flight check on
    /// the window's render path and a mode that only one of them has makes
    /// that check a lie.
    var viewMode: Int = 0
    static let viewModeCount = 4
    static let viewModeNames = ["material", "pressure", "velocity", "heat"]

    /// Whether the settings panel (dev stats + controls reference) is open.
    /// The main screen carries only the material list and world state; the
    /// numbers and the key map live behind `,`.
    var settingsOpen = false

    /// Set whenever something the HUD displays changed.
    var hudDirty = true

    /// Number of selectable materials (GR_MAT_COUNT), set by WindowMode.
    let materialCount: Int

    init(camera: Camera, brush: Brush, materialCount: Int) {
        self.camera = camera
        self.brush = brush
        self.materialCount = materialCount
    }

    /// The interior cell under the cursor right now, or nil if the pointer is
    /// not over the view.
    func cursorCell() -> (x: Double, y: Double)? {
        guard mouseInside, let p = mousePixel else { return nil }
        return camera.cell(atPixelX: p.x, y: p.y)
    }

    func selectMaterial(_ id: Int) {
        guard id >= 0, id < materialCount, id != brush.material else { return }
        brush.material = id
        hudDirty = true
    }

    func adjustRadius(_ delta: Int) {
        let before = brush.radius
        brush.adjustRadius(by: delta)
        if brush.radius != before { hudDirty = true }
    }
}

// ===========================================================================
//  GranularMTKView -- the MTKView subclass that owns every event.
// ===========================================================================
//
//  MOUSE MATH, THE PART THAT MUST BE EXACT.
//
//  AppKit hands us a location in WINDOW coordinates, in POINTS, with the origin
//  at the BOTTOM-left. The shader works in DRAWABLE PIXELS with the origin at
//  the TOP-left. `pixel(of:)` below is the only place that conversion happens:
//
//      p    = convert(locationInWindow, from: nil)      // view points, y up
//      yTop = bounds.height - p.y                       // view points, y down
//      px   = yTop * (drawableSize / bounds.size)       // drawable pixels
//
//  The scale factor is taken from drawableSize/bounds rather than assumed to be
//  backingScaleFactor, so this stays correct if anything ever sets a fixed
//  drawable size or the window is dragged between displays of different scale.
//
//  Why this is worth spelling out: the fragment shader derives its cell from
//  [[position]].xy, which at pixel (i,j) is (i+0.5, j+0.5) -- the pixel CENTRE.
//  A click at the centre of pixel (i,j) produces exactly (i+0.5, j+0.5) here
//  too, so the cell the user sees under the crosshair is the cell that gets
//  painted, at every zoom, with no half-cell fudge anywhere.
//
final class GranularMTKView: MTKView {

    var controls: Controls!
    private var tracking: NSTrackingArea?

    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
        window?.makeFirstResponder(self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero,
                               options: [.mouseEnteredAndExited, .mouseMoved,
                                         .activeInKeyWindow, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    // --- coordinate conversion -------------------------------------------

    private func pixel(of event: NSEvent) -> (x: Double, y: Double) {
        let p = convert(event.locationInWindow, from: nil)   // view points, y up
        let b = bounds
        let d = drawableSize
        let sx = b.width  > 0 ? d.width  / b.width  : 1
        let sy = b.height > 0 ? d.height / b.height : 1
        return (Double(p.x * sx), Double((b.height - p.y) * sy))
    }

    private func note(_ event: NSEvent) {
        let px = pixel(of: event)
        controls.mousePixel = px
        let p = convert(event.locationInWindow, from: nil)
        controls.mouseInside = bounds.contains(p)
    }

    // --- pointer ----------------------------------------------------------

    override func mouseEntered(with event: NSEvent) { controls.mouseInside = true; note(event) }
    override func mouseExited(with event: NSEvent)  { note(event); controls.mouseInside = false }
    override func mouseMoved(with event: NSEvent)   { note(event) }

    /// Left button. Option (or the middle button) turns it into a pan, which is
    /// the only way "drag to pan" and "drag to paint" can share one button.
    override func mouseDown(with event: NSEvent) {
        note(event)
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods.contains(.option) || mods.contains(.command) {
            controls.panning = true
        } else if mods.contains(.control) {
            // macOS convention: ctrl-click is a right click.
            beginStroke(erasing: true)
        } else {
            beginStroke(erasing: false)
        }
    }

    override func mouseDragged(with event: NSEvent) { drag(event) }
    override func mouseUp(with event: NSEvent)      { note(event); endStroke() }

    override func rightMouseDown(with event: NSEvent) { note(event); beginStroke(erasing: true) }
    override func rightMouseDragged(with event: NSEvent) { drag(event) }
    override func rightMouseUp(with event: NSEvent) { note(event); endStroke() }

    override func otherMouseDown(with event: NSEvent) { note(event); controls.panning = true }
    override func otherMouseDragged(with event: NSEvent) { drag(event) }
    override func otherMouseUp(with event: NSEvent) { note(event); controls.panning = false }

    private func beginStroke(erasing: Bool) {
        controls.panning = false
        controls.strokeErasing = erasing
        controls.strokeLastCell = nil        // first stamp is a point, not a segment
        controls.strokeNeedsSnapshot = true
    }

    private func endStroke() {
        controls.strokeErasing = nil
        controls.strokeLastCell = nil
        controls.panning = false
    }

    /// Pan deltas are computed from consecutive positions we converted
    /// ourselves, never from NSEvent.deltaX/deltaY: those are in points, in the
    /// device's own sign convention, and are not the same space as the camera.
    private func drag(_ event: NSEvent) {
        let before = controls.mousePixel
        note(event)
        guard controls.panning, let a = before, let b = controls.mousePixel else { return }
        controls.camera.pan(byPixelsX: b.x - a.x, y: b.y - a.y)
    }

    // --- wheel / pinch ----------------------------------------------------

    override func scrollWheel(with event: NSEvent) {
        note(event)
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // Trackpads deliver many small precise deltas; wheels deliver few large
        // line-based ones. Scaling them differently is what stops a wheel click
        // from being a hair's movement and a trackpad flick from teleporting.
        let raw = Double(event.scrollingDeltaY)
        let d = event.hasPreciseScrollingDeltas ? raw * 0.010 : raw * 0.090

        if mods.contains(.shift) {
            // Scroll+modifier resizes the brush -- the second half of PRD's
            // "adjustable brush radius ([ / ] or scroll)".
            controls.radiusScrollAccum += raw * (event.hasPreciseScrollingDeltas ? 0.12 : 1.0)
            let whole = Int(controls.radiusScrollAccum.rounded(.towardZero))
            if whole != 0 {
                controls.radiusScrollAccum -= Double(whole)
                controls.adjustRadius(whole)
            }
            return
        }

        guard d != 0, let p = controls.mousePixel else { return }
        controls.camera.zoomBy(exp(d), aroundPixelX: p.x, y: p.y)
        controls.hudDirty = true
    }

    override func magnify(with event: NSEvent) {
        note(event)
        guard let p = controls.mousePixel else { return }
        controls.camera.zoomBy(1.0 + Double(event.magnification),
                               aroundPixelX: p.x, y: p.y)
        controls.hudDirty = true
    }

    // --- menu commands ----------------------------------------------------
    //
    //  Nil-targeted menu items reach here through the responder chain. They only
    //  queue; the frame applies them, like every other input.

    @objc func undoWorld(_ sender: Any?)    { controls.worldActions.append(.undo) }
    @objc func redoWorld(_ sender: Any?)    { controls.worldActions.append(.redo) }
    @objc func restartWorld(_ sender: Any?) { controls.worldActions.append(.restart) }
    @objc func newWorld(_ sender: NSMenuItem) {
        controls.worldActions.append(.load(sender.representedObject as! SceneKind))
    }

    // --- keyboard ---------------------------------------------------------
    //
    //  Deliberately NOT calling super on a handled key: NSResponder's default
    //  keyDown beeps. Silence is the correct response to a key we own.

    override func keyDown(with event: NSEvent) {
        guard let chars = event.charactersIgnoringModifiers, let ch = chars.first else { return }
        switch ch {
        case "0"..."9":
            controls.selectMaterial(Int(String(ch)) ?? 0)
        // The digits only reach ids 0..9, and the table is no longer ten rows
        // long (ASH is id 10, added with PRD_PARITY item 3). Cycling is the
        // GENERIC answer -- it stays correct for the twelfth material as well,
        // and it keeps the host free of any statement about which ids exist.
        case "-":
            controls.selectMaterial((controls.brush.material - 1 + controls.materialCount)
                                    % controls.materialCount)
        case "=":
            controls.selectMaterial((controls.brush.material + 1) % controls.materialCount)
        case "[":
            controls.adjustRadius(-max(1, controls.brush.radius / 8))
        case "]":
            controls.adjustRadius(+max(1, controls.brush.radius / 8))
        case "v":
            controls.viewMode = (controls.viewMode + 1) % Controls.viewModeCount
            controls.hudDirty = true
        case " ":
            controls.paused.toggle()
            controls.hudDirty = true
        case ",":
            controls.settingsOpen.toggle()
            controls.hudDirty = true
        case "\u{1b}":
            if controls.settingsOpen { controls.settingsOpen = false; controls.hudDirty = true }
        case ".":
            controls.singleStepPending = true
            if !controls.paused { controls.paused = true; controls.hudDirty = true }
        default:
            break
        }
    }
}

extension GranularMTKView: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undoWorld(_:)): return controls.canUndo
        case #selector(redoWorld(_:)): return controls.canRedo
        default: return true
        }
    }
}

// ===========================================================================
//  HUDView -- the whole UI. Material list, a status pill, a settings panel.
// ===========================================================================
//
//  The main screen shows only what the person playing needs: which material is
//  in hand, and world state they caused (paused, a non-default view mode).
//  Dev numbers (resolution, live count, timings, zoom, brush radius) and the
//  key map live in the SETTINGS panel, toggled with `,` (or ⌘,), closed with
//  Esc. A faint "`,` settings" tag is the one breadcrumb to it -- CRITERION 12
//  (usable with no documentation) still holds, one keystroke deep.
//
//  Text is AppKit labels layered over the Metal view, not a glyph atlas in the
//  shader. That is the smaller and more honest implementation: it is a dozen
//  static labels whose strings change four times a second, it costs nothing,
//  and it means Render.metal stays about the world instead of about fonts.
//
//  SWATCH COLOURS COME FROM THE PROPERTY TABLE, via the palette_dump kernel --
//  never from a list retyped here. A second palette would drift the first time
//  the data owner retunes a colour, and the drift would be invisible.
//  NAMES come from `Cell.names`, the project's single name list (Grid.swift),
//  for the same reason.
//
final class HUDView: NSView {

    private let panel = NSView()
    private let statusPill = NSView()
    private let settings = NSView()
    private var rowViews: [NSView] = []
    private var rowLabels: [NSTextField] = []
    private var rowSwatches: [NSView] = []
    private let status = HUDView.label(size: 11, weight: .semibold)
    private let settingsTag = HUDView.label(size: 10, weight: .regular)
    private let settingsTitle = HUDView.label(size: 13, weight: .bold)
    private let statsHeader = HUDView.label(size: 10, weight: .semibold)
    private let stats = HUDView.label(size: 11, weight: .regular)
    private let controlsHeader = HUDView.label(size: 10, weight: .semibold)
    private let controlsText = HUDView.label(size: 11, weight: .regular)

    private let names: [String]
    private var active: Int = -1

    /// Called with a material id when its row is clicked.
    var onPick: ((Int) -> Void)?

    /// The material list is the one thing here to click. Everywhere else, mouse
    /// events belong to the Metal view underneath.
    override func hitTest(_ point: NSPoint) -> NSView? {
        panel.frame.contains(convert(point, from: superview)) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        if let id = material(at: convert(event.locationInWindow, from: nil)) { onPick?(id) }
    }

    /// The material whose row is at `point` (this view's coordinates), if any.
    func material(at point: NSPoint) -> Int? {
        let p = panel.convert(point, from: self)
        return rowViews.firstIndex { $0.frame.contains(p) }
    }

    /// NSView forwards unhandled clicks to its superview, which would erase the
    /// world hidden behind the list.
    override func rightMouseDown(with event: NSEvent) {}

    override func resetCursorRects() { addCursorRect(panel.frame, cursor: .pointingHand) }

    private static func label(size: CGFloat, weight: NSFont.Weight) -> NSTextField {
        let t = NSTextField(labelWithString: "")
        t.font = NSFont.monospacedSystemFont(ofSize: size, weight: weight)
        t.textColor = NSColor(white: 0.92, alpha: 1.0)
        t.backgroundColor = .clear
        t.isBordered = false
        t.drawsBackground = false
        return t
    }

    private static let controlLines: [(String, String)] = [
        ("drag",                "paint"),
        ("right-drag / ⌃drag",  "erase"),
        ("⌥drag / middle-drag", "pan"),
        ("scroll / pinch",      "zoom"),
        ("⇧scroll or [ ]",      "brush size"),
        ("click, 0-9 or - =",   "material"),
        ("v",                   "view mode"),
        ("space",               "pause"),
        (".",                   "single step"),
        (", / esc",             "settings"),
        ("⌘Z / ⇧⌘Z",            "undo / redo"),
        ("⌘N / ⌘R",             "empty world / restart"),
    ]

    init(frame: NSRect, palette: [(r: UInt8, g: UInt8, b: UInt8)], names: [String]) {
        self.names = names
        super.init(frame: frame)
        wantsLayer = true
        autoresizingMask = [.width, .height]

        func panelStyle(_ v: NSView, alpha: CGFloat = 0.55, radius: CGFloat = 6) {
            v.wantsLayer = true
            v.layer?.backgroundColor = NSColor(white: 0.0, alpha: alpha).cgColor
            v.layer?.cornerRadius = radius
        }
        panelStyle(panel)
        panelStyle(statusPill)
        panelStyle(settings, alpha: 0.82, radius: 10)
        addSubview(panel)
        addSubview(statusPill)
        addSubview(settingsTag)
        addSubview(settings)

        for i in 0..<names.count {
            let row = NSView()
            row.wantsLayer = true
            row.layer?.cornerRadius = 3

            let sw = NSView()
            sw.wantsLayer = true
            sw.layer?.cornerRadius = 2
            let c = i < palette.count ? palette[i] : (r: 255, g: 0, b: 255)
            sw.layer?.backgroundColor = NSColor(srgbRed: CGFloat(c.r) / 255.0,
                                                green: CGFloat(c.g) / 255.0,
                                                blue: CGFloat(c.b) / 255.0,
                                                alpha: 1.0).cgColor
            sw.layer?.borderWidth = 1
            sw.layer?.borderColor = NSColor(white: 1.0, alpha: 0.18).cgColor

            let lab = HUDView.label(size: 11, weight: .medium)
            // The gap is where the swatch sits. One monospaced label with a
            // hole in it beats two labels that have to be kept aligned.
            // Only ids 0-9 have a key, so only they show one.
            lab.stringValue = "\(i < 10 ? String(i) : " ")      \(names[i])"

            row.addSubview(sw)
            row.addSubview(lab)
            panel.addSubview(row)
            rowViews.append(row)
            rowSwatches.append(sw)
            rowLabels.append(lab)
        }

        statusPill.addSubview(status)
        statusPill.isHidden = true

        settingsTag.textColor = NSColor(white: 0.85, alpha: 0.45)
        settingsTag.stringValue = ", settings"
        settingsTag.alignment = .right

        let dim = NSColor(white: 0.60, alpha: 1.0)
        settingsTitle.stringValue = "Settings"
        statsHeader.stringValue = "STATS"
        statsHeader.textColor = dim
        controlsHeader.stringValue = "CONTROLS"
        controlsHeader.textColor = dim
        stats.maximumNumberOfLines = 0
        controlsText.maximumNumberOfLines = 0
        let keyW = HUDView.controlLines.map { $0.0.count }.max() ?? 0
        controlsText.stringValue = HUDView.controlLines.map {
            $0.0.padding(toLength: keyW + 3, withPad: " ", startingAt: 0) + $0.1
        }.joined(separator: "\n")
        for v in [settingsTitle, statsHeader, stats, controlsHeader, controlsText] {
            settings.addSubview(v)
        }
        settings.isHidden = true

        setActive(2)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func setActive(_ id: Int) {
        guard id != active else { return }
        active = id
        for (i, row) in rowViews.enumerated() {
            let on = (i == id)
            row.layer?.backgroundColor = on ? NSColor(white: 1.0, alpha: 0.20).cgColor
                                            : NSColor.clear.cgColor
            rowLabels[i].textColor = on ? NSColor(white: 1.0, alpha: 1.0)
                                        : NSColor(white: 0.72, alpha: 1.0)
        }
    }

    /// World state the player caused (paused, view mode). Empty hides the pill.
    func setStatus(_ s: String) {
        guard status.stringValue != s else { return }
        status.stringValue = s
        statusPill.isHidden = s.isEmpty
        needsLayout = true
    }

    /// Dev numbers, one "key  value" pair per line, shown only in settings.
    func setStats(_ lines: [(String, String)]) {
        let keyW = lines.map { $0.0.count }.max() ?? 0
        let s = lines.map {
            $0.0.padding(toLength: keyW + 3, withPad: " ", startingAt: 0) + $0.1
        }.joined(separator: "\n")
        if stats.stringValue != s { stats.stringValue = s; needsLayout = true }
    }

    func setSettingsVisible(_ on: Bool) {
        guard settings.isHidden == on else { return }
        settings.isHidden = !on
        settingsTag.isHidden = on
        needsLayout = true
    }

    private let rowH: CGFloat = 17
    private let pad: CGFloat = 8

    override func layout() {
        super.layout()
        let panelW: CGFloat = 148
        let panelH = CGFloat(rowViews.count) * rowH + pad * 2
        panel.frame = NSRect(x: 14, y: bounds.height - 14 - panelH,
                             width: panelW, height: panelH)
        window?.invalidateCursorRects(for: self)

        // Rows run top-down inside a bottom-up coordinate system.
        for (i, row) in rowViews.enumerated() {
            let y = panelH - pad - CGFloat(i + 1) * rowH
            row.frame = NSRect(x: 4, y: y, width: panelW - 8, height: rowH)
            rowSwatches[i].frame = NSRect(x: 22, y: (rowH - 11) / 2, width: 14, height: 11)
            rowLabels[i].frame = NSRect(x: 6, y: 0, width: panelW - 14, height: rowH)
        }

        let sw = ceil(status.intrinsicContentSize.width)
        statusPill.frame = NSRect(x: 14, y: 14, width: sw + 20, height: 26)
        status.frame = NSRect(x: 10, y: 5, width: sw, height: 16)

        settingsTag.frame = NSRect(x: bounds.width - 14 - 120, y: 12, width: 120, height: 14)

        // Settings: centred card, stats above controls, sized to content.
        let inset: CGFloat = 18, gap: CGFloat = 14, hdrH: CGFloat = 14
        let titleH: CGFloat = 18
        let statsSize = stats.intrinsicContentSize
        let ctrlSize = controlsText.intrinsicContentSize
        let contentW = max(240, ceil(max(statsSize.width, ctrlSize.width)))
        let w = contentW + inset * 2
        let h = inset + titleH + gap + hdrH + 4 + ceil(statsSize.height) + gap
              + hdrH + 4 + ceil(ctrlSize.height) + inset
        settings.frame = NSRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2,
                                width: w, height: h)
        var y = h - inset - titleH
        settingsTitle.frame = NSRect(x: inset, y: y, width: contentW, height: titleH)
        y -= gap + hdrH
        statsHeader.frame = NSRect(x: inset, y: y, width: contentW, height: hdrH)
        y -= 4 + ceil(statsSize.height)
        stats.frame = NSRect(x: inset, y: y, width: contentW, height: ceil(statsSize.height))
        y -= gap + hdrH
        controlsHeader.frame = NSRect(x: inset, y: y, width: contentW, height: hdrH)
        y -= 4 + ceil(ctrlSize.height)
        controlsText.frame = NSRect(x: inset, y: y, width: contentW, height: ceil(ctrlSize.height))
    }
}
