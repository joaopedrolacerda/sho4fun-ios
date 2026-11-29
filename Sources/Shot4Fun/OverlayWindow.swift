import AppKit
import CoreGraphics

enum OverlayResult {
    case cancelled
    case copied(width: Int, height: Int)
    case saved(url: URL, width: Int, height: Int)
    case error(String)
}

@MainActor
final class OverlayWindowController {
    private let window: OverlayWindow
    private let overlayView: OverlayView
    private let onComplete: (OverlayResult) -> Void
    private var completed = false

    init(captured: CapturedScreen, onComplete: @escaping (OverlayResult) -> Void) {
        self.onComplete = onComplete

        let screen = captured.screen
        let win = OverlayWindow(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.setFrame(screen.frame, display: false)
        win.level = .screenSaver
        win.isOpaque = true
        win.backgroundColor = .black
        win.hasShadow = false
        win.ignoresMouseEvents = false
        win.acceptsMouseMovedEvents = true
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        self.window = win
        self.overlayView = OverlayView(frame: CGRect(origin: .zero, size: screen.frame.size), captured: captured)
        win.contentView = overlayView

        overlayView.onFinish = { [weak self] result in
            self?.finish(result)
        }
        overlayView.onHideForSaveDialog = { [weak self] hide in
            guard let self else { return }
            if hide {
                self.window.orderOut(nil)
            } else {
                self.window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(overlayView)
    }

    private func finish(_ result: OverlayResult) {
        guard !completed else { return }
        completed = true
        window.orderOut(nil)
        onComplete(result)
    }
}

private final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private enum ResizeHandle: CaseIterable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
}

private enum DragMode {
    case none
    case selecting(anchor: CGPoint)
    case movingSelection(start: CGPoint, orig: CGRect)
    case resizing(handle: ResizeHandle, start: CGPoint, orig: CGRect)
    case drawing
}

private enum UIAction: Equatable {
    case tool(Tool)
    case color(Int)
    case stroke(Int)
    case undo
    case redo
    case copy
    case save
    case close
}

private struct UIButtonItem {
    let rect: CGRect
    let action: UIAction
    let tooltip: String
}

private struct ToolbarLayout {
    let bar1Rect: CGRect
    let bar2Rect: CGRect
    let buttons: [UIButtonItem]
    let dividersBar1: [CGFloat]
    let dividerBar2: CGFloat
}

@MainActor
private final class OverlayView: NSView {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    let captured: CapturedScreen
    private let bgImage: NSImage

    var onFinish: ((OverlayResult) -> Void)?
    var onHideForSaveDialog: ((Bool) -> Void)?

    private var selection: CGRect?
    private var drag: DragMode = .none
    private var activeTool: Tool = .arrow
    private var colorIdx: Int = 0
    private var strokeWidth: CGFloat = ShotPalette.strokePresets[1]

    private var annotations: [Annotation] = []
    private var redoStack: [Annotation] = []
    private var currentAnnotation: Annotation?

    private var hoverPoint: CGPoint = CGPoint(x: -1, y: -1)
    private var hoverAction: UIAction?
    private var toolbar: ToolbarLayout?
    private var trackingAreaRef: NSTrackingArea?

    init(frame: CGRect, captured: CapturedScreen) {
        self.captured = captured
        self.bgImage = NSImage(cgImage: captured.cgImage, size: frame.size)
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    private var currentColor: PaletteColor {
        ShotPalette.colors[colorIdx]
    }

    // MARK: - Toolbar layout

    private func rebuildToolbar() {
        guard let sel = selection, sel.width >= 4, sel.height >= 4 else {
            toolbar = nil
            return
        }
        if case .selecting = drag {
            toolbar = nil
            return
        }

        let btnSize: CGFloat = 32
        let gap: CGFloat = 4
        let padX: CGFloat = 8
        let bar1H: CGFloat = 42
        let bar2H: CGFloat = 34
        let barGap: CGFloat = 6
        let divSpace: CGFloat = 12

        let bar1W = padX * 2 + 11 * btnSize + 10 * gap + 2 * divSpace
        let colorCell: CGFloat = 24
        let strokeCell: CGFloat = 26
        let bar2W = padX * 2
            + CGFloat(ShotPalette.colors.count) * colorCell
            + divSpace
            + CGFloat(ShotPalette.strokePresets.count) * strokeCell

        let totalW = max(bar1W, bar2W)
        let totalH = bar1H + barGap + bar2H
        let margin: CGFloat = 10

        var baseX = sel.maxX - totalW
        baseX = min(max(baseX, margin), max(margin, bounds.width - totalW - margin))

        let baseY: CGFloat
        if sel.maxY + 10 + totalH <= bounds.height - margin {
            baseY = sel.maxY + 10
        } else if sel.minY - 10 - totalH >= margin {
            baseY = sel.minY - 10 - totalH
        } else {
            baseY = min(max(sel.maxY - totalH - 12, margin), max(margin, bounds.height - totalH - margin))
        }

        let bar1X = baseX + (totalW - bar1W)
        let bar1Y = baseY
        let bar2X = baseX + (totalW - bar2W)
        let bar2Y = bar1Y + bar1H + barGap

        var buttons: [UIButtonItem] = []
        var dividers1: [CGFloat] = []

        var cx = bar1X + padX
        let cy1 = bar1Y + (bar1H - btnSize) * 0.5

        let tools: [(Tool, String)] = [
            (.move, "Mover seleção (V)"),
            (.freehand, "Desenho livre (1)"),
            (.arrow, "Seta (2)"),
            (.line, "Linha reta (3)"),
            (.rect, "Retângulo (4)"),
            (.highlighter, "Marca-texto (5)"),
        ]
        for (tool, tip) in tools {
            buttons.append(UIButtonItem(
                rect: CGRect(x: cx, y: cy1, width: btnSize, height: btnSize),
                action: .tool(tool),
                tooltip: tip
            ))
            cx += btnSize + gap
        }

        dividers1.append(cx + divSpace * 0.5 - gap * 0.5)
        cx += divSpace

        buttons.append(UIButtonItem(
            rect: CGRect(x: cx, y: cy1, width: btnSize, height: btnSize),
            action: .undo,
            tooltip: "Desfazer (⌘Z)"
        ))
        cx += btnSize + gap
        buttons.append(UIButtonItem(
            rect: CGRect(x: cx, y: cy1, width: btnSize, height: btnSize),
            action: .redo,
            tooltip: "Refazer (⌘⇧Z)"
        ))
        cx += btnSize + gap

        dividers1.append(cx + divSpace * 0.5 - gap * 0.5)
        cx += divSpace

        buttons.append(UIButtonItem(
            rect: CGRect(x: cx, y: cy1, width: btnSize, height: btnSize),
            action: .copy,
            tooltip: "Copiar imagem (⌘C)"
        ))
        cx += btnSize + gap
        buttons.append(UIButtonItem(
            rect: CGRect(x: cx, y: cy1, width: btnSize, height: btnSize),
            action: .save,
            tooltip: "Salvar PNG (⌘S)"
        ))
        cx += btnSize + gap
        buttons.append(UIButtonItem(
            rect: CGRect(x: cx, y: cy1, width: btnSize, height: btnSize),
            action: .close,
            tooltip: "Fechar (Esc)"
        ))

        var cx2 = bar2X + padX
        let cy2 = bar2Y + (bar2H - colorCell) * 0.5
        for (i, col) in ShotPalette.colors.enumerated() {
            buttons.append(UIButtonItem(
                rect: CGRect(x: cx2, y: cy2, width: colorCell, height: colorCell),
                action: .color(i),
                tooltip: col.name
            ))
            cx2 += colorCell
        }

        let divider2 = cx2 + divSpace * 0.5
        cx2 += divSpace

        let strokeTips = [
            "Traço fino (Scroll)",
            "Traço médio (Scroll)",
            "Traço grosso (Scroll)",
            "Traço extra grosso (Scroll)",
        ]
        let cy2s = bar2Y + (bar2H - strokeCell) * 0.5
        for (i, tip) in strokeTips.enumerated() {
            buttons.append(UIButtonItem(
                rect: CGRect(x: cx2, y: cy2s, width: strokeCell, height: strokeCell),
                action: .stroke(i),
                tooltip: tip
            ))
            cx2 += strokeCell
        }

        toolbar = ToolbarLayout(
            bar1Rect: CGRect(x: bar1X, y: bar1Y, width: bar1W, height: bar1H),
            bar2Rect: CGRect(x: bar2X, y: bar2Y, width: bar2W, height: bar2H),
            buttons: buttons,
            dividersBar1: dividers1,
            dividerBar2: divider2
        )
    }

    private func hitToolbarButton(_ pt: CGPoint) -> UIAction? {
        guard let tb = toolbar else { return nil }
        return tb.buttons.first(where: { $0.rect.contains(pt) })?.action
    }

    private func pointOnToolbar(_ pt: CGPoint) -> Bool {
        guard let tb = toolbar else { return false }
        return tb.bar1Rect.contains(pt) || tb.bar2Rect.contains(pt)
    }

    private func hitResizeHandle(_ pt: CGPoint) -> ResizeHandle? {
        guard let sel = selection, sel.width >= 4, sel.height >= 4 else { return nil }
        let r: CGFloat = 7
        let handlePoints: [(ResizeHandle, CGPoint)] = [
            (.topLeft, CGPoint(x: sel.minX, y: sel.minY)),
            (.topRight, CGPoint(x: sel.maxX, y: sel.minY)),
            (.bottomLeft, CGPoint(x: sel.minX, y: sel.maxY)),
            (.bottomRight, CGPoint(x: sel.maxX, y: sel.maxY)),
            (.top, CGPoint(x: sel.midX, y: sel.minY)),
            (.bottom, CGPoint(x: sel.midX, y: sel.maxY)),
            (.left, CGPoint(x: sel.minX, y: sel.midY)),
            (.right, CGPoint(x: sel.maxX, y: sel.midY)),
        ]
        for (h, hp) in handlePoints {
            if abs(pt.x - hp.x) <= r && abs(pt.y - hp.y) <= r {
                return h
            }
        }
        let nearL = abs(pt.x - sel.minX) <= 4 && pt.y >= sel.minY && pt.y <= sel.maxY
        let nearR = abs(pt.x - sel.maxX) <= 4 && pt.y >= sel.minY && pt.y <= sel.maxY
        let nearT = abs(pt.y - sel.minY) <= 4 && pt.x >= sel.minX && pt.x <= sel.maxX
        let nearB = abs(pt.y - sel.maxY) <= 4 && pt.x >= sel.minX && pt.x <= sel.maxX
        switch (nearL, nearR, nearT, nearB) {
        case (true, _, true, _): return .topLeft
        case (_, true, true, _): return .topRight
        case (true, _, _, true): return .bottomLeft
        case (_, true, _, true): return .bottomRight
        case (true, _, _, _): return .left
        case (_, true, _, _): return .right
        case (_, _, true, _): return .top
        case (_, _, _, true): return .bottom
        default: return nil
        }
    }

    // MARK: - Actions

    private func triggerAction(_ action: UIAction) {
        switch action {
        case .tool(let t):
            activeTool = t
            needsDisplay = true
        case .color(let idx):
            guard idx >= 0 && idx < ShotPalette.colors.count else { return }
            colorIdx = idx
            if activeTool == .move {
                activeTool = .arrow
            }
            needsDisplay = true
        case .stroke(let idx):
            guard idx >= 0 && idx < ShotPalette.strokePresets.count else { return }
            strokeWidth = ShotPalette.strokePresets[idx]
            needsDisplay = true
        case .undo:
            if let last = annotations.popLast() {
                redoStack.append(last)
                needsDisplay = true
            }
        case .redo:
            if let next = redoStack.popLast() {
                annotations.append(next)
                needsDisplay = true
            }
        case .copy:
            performCopy()
        case .save:
            performSave()
        case .close:
            onFinish?(.cancelled)
        }
    }

    private func performCopy() {
        guard let sel = selection, sel.width >= 2, sel.height >= 2 else { return }
        do {
            let rendered = try ScreenshotExporter.renderCroppedImage(
                captured: captured,
                selection: sel,
                annotations: annotations
            )
            try ScreenshotExporter.copyToClipboard(
                cgImage: rendered.cgImage,
                pointSize: sel.size
            )
            onFinish?(.copied(width: rendered.pixelWidth, height: rendered.pixelHeight))
        } catch {
            onFinish?(.error(error.localizedDescription))
        }
    }

    private func performSave() {
        guard let sel = selection, sel.width >= 2, sel.height >= 2 else { return }
        do {
            let rendered = try ScreenshotExporter.renderCroppedImage(
                captured: captured,
                selection: sel,
                annotations: annotations
            )
            onHideForSaveDialog?(true)
            if let url = try ScreenshotExporter.saveWithPanel(cgImage: rendered.cgImage) {
                onFinish?(.saved(url: url, width: rendered.pixelWidth, height: rendered.pixelHeight))
            } else {
                onHideForSaveDialog?(false)
                needsDisplay = true
            }
        } catch {
            onHideForSaveDialog?(false)
            onFinish?(.error(error.localizedDescription))
        }
    }

    // MARK: - Mouse & Keyboard Events

    private func updateCursor(at pt: CGPoint) {
        if hitToolbarButton(pt) != nil {
            NSCursor.pointingHand.set()
            return
        }
        if pointOnToolbar(pt) {
            NSCursor.arrow.set()
            return
        }
        if let h = hitResizeHandle(pt) {
            switch h {
            case .left, .right:
                NSCursor.resizeLeftRight.set()
            case .top, .bottom:
                NSCursor.resizeUpDown.set()
            case .topLeft, .bottomRight, .topRight, .bottomLeft:
                NSCursor.crosshair.set()
            }
            return
        }
        if let sel = selection, sel.contains(pt), activeTool == .move {
            NSCursor.openHand.set()
            return
        }
        NSCursor.crosshair.set()
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        hoverPoint = pt
        let newHover = hitToolbarButton(pt)
        if newHover != hoverAction {
            hoverAction = newHover
            needsDisplay = true
        }
        updateCursor(at: pt)
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        hoverPoint = pt

        if event.clickCount == 2, selection == nil, !pointOnToolbar(pt) {
            selection = bounds
            rebuildToolbar()
            needsDisplay = true
            return
        }

        if let action = hitToolbarButton(pt) {
            triggerAction(action)
            return
        }
        if pointOnToolbar(pt) {
            return
        }

        if let handle = hitResizeHandle(pt), let orig = selection {
            drag = .resizing(handle: handle, start: pt, orig: orig)
            return
        }

        if let sel = selection, sel.contains(pt) {
            switch activeTool {
            case .move:
                drag = .movingSelection(start: pt, orig: sel)
                NSCursor.closedHand.set()
            case .freehand:
                currentAnnotation = .freehand(points: [pt], color: currentColor, width: strokeWidth)
                drag = .drawing
                needsDisplay = true
            case .highlighter:
                currentAnnotation = .highlighter(points: [pt], color: currentColor, width: strokeWidth)
                drag = .drawing
                needsDisplay = true
            case .arrow:
                currentAnnotation = .arrow(start: pt, end: pt, color: currentColor, width: strokeWidth)
                drag = .drawing
                needsDisplay = true
            case .line:
                currentAnnotation = .line(start: pt, end: pt, color: currentColor, width: strokeWidth)
                drag = .drawing
                needsDisplay = true
            case .rect:
                currentAnnotation = .rect(start: pt, end: pt, color: currentColor, width: strokeWidth)
                drag = .drawing
                needsDisplay = true
            }
            return
        }

        // Start fresh selection
        annotations.removeAll()
        redoStack.removeAll()
        currentAnnotation = nil
        selection = CGRect(origin: pt, size: .zero)
        drag = .selecting(anchor: pt)
        toolbar = nil
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        hoverPoint = pt
        let shiftDown = event.modifierFlags.contains(.shift)

        switch drag {
        case .none:
            break
        case .selecting(let anchor):
            selection = normalizedRect(from: anchor, to: pt)
            needsDisplay = true
        case .movingSelection(let start, let orig):
            let dx = pt.x - start.x
            let dy = pt.y - start.y
            let nx = min(max(orig.origin.x + dx, 0), max(0, bounds.width - orig.width))
            let ny = min(max(orig.origin.y + dy, 0), max(0, bounds.height - orig.height))
            selection = CGRect(x: nx, y: ny, width: orig.width, height: orig.height)
            rebuildToolbar()
            needsDisplay = true
        case .resizing(let handle, let start, let orig):
            let dx = pt.x - start.x
            let dy = pt.y - start.y
            var l = orig.minX
            var t = orig.minY
            var r = orig.maxX
            var b = orig.maxY
            switch handle {
            case .topLeft: l += dx; t += dy
            case .top: t += dy
            case .topRight: r += dx; t += dy
            case .right: r += dx
            case .bottomRight: r += dx; b += dy
            case .bottom: b += dy
            case .bottomLeft: l += dx; b += dy
            case .left: l += dx
            }
            selection = normalizedRect(from: CGPoint(x: l, y: t), to: CGPoint(x: r, y: b))
            rebuildToolbar()
            needsDisplay = true
        case .drawing:
            guard let cur = currentAnnotation else { return }
            switch cur {
            case .freehand(var pts, let col, let w):
                if let last = pts.last, hypot(pt.x - last.x, pt.y - last.y) >= 2.0 {
                    pts.append(pt)
                    currentAnnotation = .freehand(points: pts, color: col, width: w)
                    needsDisplay = true
                }
            case .highlighter(var pts, let col, let w):
                if let last = pts.last, hypot(pt.x - last.x, pt.y - last.y) >= 2.0 {
                    pts.append(pt)
                    currentAnnotation = .highlighter(points: pts, color: col, width: w)
                    needsDisplay = true
                }
            case .arrow(let s, _, let col, let w):
                let e = shiftDown ? snapAngle(from: s, to: pt) : pt
                currentAnnotation = .arrow(start: s, end: e, color: col, width: w)
                needsDisplay = true
            case .line(let s, _, let col, let w):
                let e = shiftDown ? snapAngle(from: s, to: pt) : pt
                currentAnnotation = .line(start: s, end: e, color: col, width: w)
                needsDisplay = true
            case .rect(let s, _, let col, let w):
                let e = shiftDown ? snapSquare(from: s, to: pt) : pt
                currentAnnotation = .rect(start: s, end: e, color: col, width: w)
                needsDisplay = true
            }
        }
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        switch drag {
        case .selecting:
            drag = .none
            if let sel = selection, sel.width < 6 || sel.height < 6 {
                selection = nil
            }
            rebuildToolbar()
            needsDisplay = true
        case .movingSelection, .resizing:
            drag = .none
            rebuildToolbar()
            needsDisplay = true
        case .drawing:
            drag = .none
            if let ann = currentAnnotation {
                currentAnnotation = nil
                let keep: Bool
                switch ann {
                case .freehand(let pts, _, _), .highlighter(let pts, _, _):
                    keep = !pts.isEmpty
                case .arrow(let s, let e, _, _), .line(let s, let e, _, _), .rect(let s, let e, _, _):
                    keep = hypot(e.x - s.x, e.y - s.y) >= 3.0
                }
                if keep {
                    annotations.append(ann)
                    redoStack.removeAll()
                }
            }
            needsDisplay = true
        case .none:
            break
        }
        updateCursor(at: pt)
    }

    override func rightMouseDown(with event: NSEvent) {
        if selection != nil {
            selection = nil
            annotations.removeAll()
            redoStack.removeAll()
            currentAnnotation = nil
            toolbar = nil
            drag = .none
            needsDisplay = true
        } else {
            onFinish?(.cancelled)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if event.scrollingDeltaY > 0.5 {
            strokeWidth = min(strokeWidth + 1.5, 24.0)
            needsDisplay = true
        } else if event.scrollingDeltaY < -0.5 {
            strokeWidth = max(strokeWidth - 1.5, 1.5)
            needsDisplay = true
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .shift])
        guard mods.contains(.command) || mods.contains(.control) else {
            return super.performKeyEquivalent(with: event)
        }
        let chars = (event.charactersIgnoringModifiers ?? "").lowercased()
        switch chars {
        case "c":
            performCopy()
            return true
        case "s":
            performSave()
            return true
        case "z":
            triggerAction(mods.contains(.shift) ? .redo : .undo)
            return true
        case "y":
            triggerAction(.redo)
            return true
        case "a":
            selection = bounds
            rebuildToolbar()
            needsDisplay = true
            return true
        default:
            return super.performKeyEquivalent(with: event)
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            onFinish?(.cancelled)
            return
        }
        if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter
            if selection != nil {
                performCopy()
            }
            return
        }

        let mods = event.modifierFlags.intersection([.command, .control, .shift])
        let chars = (event.charactersIgnoringModifiers ?? "").lowercased()

        if mods.contains(.command) || mods.contains(.control) {
            switch chars {
            case "c":
                performCopy()
            case "s":
                performSave()
            case "z":
                if mods.contains(.shift) {
                    triggerAction(.redo)
                } else {
                    triggerAction(.undo)
                }
            case "y":
                triggerAction(.redo)
            case "a":
                selection = bounds
                rebuildToolbar()
                needsDisplay = true
            default:
                break
            }
            return
        }

        switch chars {
        case "v": triggerAction(.tool(.move))
        case "1", "p": triggerAction(.tool(.freehand))
        case "2", "a": triggerAction(.tool(.arrow))
        case "3", "l": triggerAction(.tool(.line))
        case "4", "r": triggerAction(.tool(.rect))
        case "5", "h": triggerAction(.tool(.highlighter))
        default: break
        }
    }

    private func normalizedRect(from a: CGPoint, to b: CGPoint) -> CGRect {
        let minX = max(0, min(a.x, b.x))
        let minY = max(0, min(a.y, b.y))
        let maxX = min(bounds.width, max(a.x, b.x))
        let maxY = min(bounds.height, max(a.y, b.y))
        return CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
    }

    private func snapAngle(from s: CGPoint, to e: CGPoint) -> CGPoint {
        let dx = e.x - s.x
        let dy = e.y - s.y
        let len = hypot(dx, dy)
        guard len >= 1 else { return e }
        let step = CGFloat.pi / 4.0
        let snapped = (atan2(dy, dx) / step).rounded() * step
        return CGPoint(x: s.x + len * cos(snapped), y: s.y + len * sin(snapped))
    }

    private func snapSquare(from s: CGPoint, to e: CGPoint) -> CGPoint {
        let dx = e.x - s.x
        let dy = e.y - s.y
        let side = max(abs(dx), abs(dy))
        return CGPoint(
            x: s.x + side * (dx >= 0 ? 1 : -1),
            y: s.y + side * (dy >= 0 ? 1 : -1)
        )
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // 1. Full desktop screenshot
        bgImage.draw(in: bounds)

        // 2. Dim unselected region using even-odd clip cutout
        ctx.saveGState()
        let dimPath = CGMutablePath()
        dimPath.addRect(bounds)
        if let sel = selection, sel.width > 0, sel.height > 0 {
            dimPath.addRect(sel)
        }
        ctx.addPath(dimPath)
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.54))
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()

        // 3. Draw annotations strictly clipped inside selection
        if let sel = selection, sel.width > 0, sel.height > 0 {
            ctx.saveGState()
            ctx.clip(to: sel)
            for ann in annotations {
                AnnotationRenderer.draw(ann, in: ctx)
            }
            if let cur = currentAnnotation {
                AnnotationRenderer.draw(cur, in: ctx)
            }
            ctx.restoreGState()

            // Selection border + handles
            let showHandles: Bool
            if case .selecting = drag { showHandles = false } else { showHandles = true }
            drawSelectionChrome(sel: sel, showHandles: showHandles, in: ctx)

            // Live pixel dimension badge
            let pxW = Int((sel.width * captured.scale).rounded())
            let pxH = Int((sel.height * captured.scale).rounded())
            drawBadge(text: "\(pxW) × \(pxH)", anchoredTo: sel, in: ctx)
        } else {
            drawCenteredHint(
                "Arraste para selecionar uma área  •  ⌘A tela toda  •  Esc cancelar",
                in: ctx
            )
        }

        // 4. Floating toolbar & color bar
        if let tb = toolbar {
            drawToolbar(tb, in: ctx)

            if let hovered = hoverAction,
               let btn = tb.buttons.first(where: { $0.action == hovered })
            {
                drawTooltip(btn.tooltip, buttonRect: btn.rect, bar2Rect: tb.bar2Rect, in: ctx)
            }
        }
    }

    private func drawSelectionChrome(sel: CGRect, showHandles: Bool, in ctx: CGContext) {
        let strokeRect = sel.insetBy(dx: 0.5, dy: 0.5)

        ctx.saveGState()
        ctx.setStrokeColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.7))
        ctx.setLineWidth(1.5)
        ctx.stroke(strokeRect)

        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.96))
        ctx.setLineWidth(1.5)
        ctx.setLineDash(phase: 0, lengths: [6, 4])
        ctx.stroke(strokeRect)
        ctx.restoreGState()

        guard showHandles else { return }
        let pts = [
            CGPoint(x: sel.minX, y: sel.minY),
            CGPoint(x: sel.midX, y: sel.minY),
            CGPoint(x: sel.maxX, y: sel.minY),
            CGPoint(x: sel.maxX, y: sel.midY),
            CGPoint(x: sel.maxX, y: sel.maxY),
            CGPoint(x: sel.midX, y: sel.maxY),
            CGPoint(x: sel.minX, y: sel.maxY),
            CGPoint(x: sel.minX, y: sel.midY),
        ]
        for pt in pts {
            let hr = CGRect(x: pt.x - 4, y: pt.y - 4, width: 8, height: 8)
            let p = CGPath(roundedRect: hr, cornerWidth: 2, cornerHeight: 2, transform: nil)
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.addPath(p)
            ctx.fillPath()
            ctx.setStrokeColor(CGColor(srgbRed: 0.42, green: 0.36, blue: 0.91, alpha: 1))
            ctx.setLineWidth(1.5)
            ctx.addPath(p)
            ctx.strokePath()
        }
    }

    private func drawPill(_ rect: CGRect, radius: CGFloat, in ctx: CGContext) {
        let shadowRect = rect.offsetBy(dx: 0, dy: 2)
        let shadowPath = CGPath(roundedRect: shadowRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.36))
        ctx.addPath(shadowPath)
        ctx.fillPath()

        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.setFillColor(CGColor(srgbRed: 0.095, green: 0.095, blue: 0.12, alpha: 0.93))
        ctx.addPath(path)
        ctx.fillPath()

        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.15))
        ctx.setLineWidth(1.0)
        ctx.addPath(path)
        ctx.strokePath()
    }

    private func drawCenteredHint(_ text: String, in ctx: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.95),
        ]
        let sz = (text as NSString).size(withAttributes: attrs)
        let pillW = sz.width + 28
        let pillH = sz.height + 14
        let rect = CGRect(
            x: (bounds.width - pillW) * 0.5,
            y: 36,
            width: pillW,
            height: pillH
        )
        drawPill(rect, radius: 10, in: ctx)
        (text as NSString).draw(at: CGPoint(x: rect.minX + 14, y: rect.minY + 7), withAttributes: attrs)
    }

    private func drawBadge(text: String, anchoredTo sel: CGRect, in ctx: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let sz = (text as NSString).size(withAttributes: attrs)
        let bw = sz.width + 16
        let bh = sz.height + 8
        let bx = min(max(sel.minX, 8), max(8, bounds.width - bw - 8))
        let by = (sel.minY - bh - 6 >= 6) ? (sel.minY - bh - 6) : (sel.minY + 8)
        let rect = CGRect(x: bx, y: by, width: bw, height: bh)
        drawPill(rect, radius: 6, in: ctx)
        (text as NSString).draw(at: CGPoint(x: bx + 8, y: by + 4), withAttributes: attrs)
    }

    private func drawTooltip(_ text: String, buttonRect: CGRect, bar2Rect: CGRect, in ctx: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .regular),
            .foregroundColor: NSColor.white.withAlphaComponent(0.94),
        ]
        let sz = (text as NSString).size(withAttributes: attrs)
        let tw = sz.width + 16
        let th = sz.height + 8
        let tx = min(max(buttonRect.midX - tw * 0.5, 8), max(8, bounds.width - tw - 8))
        let ty = (bar2Rect.maxY + 6 + th <= bounds.height - 6)
            ? (bar2Rect.maxY + 6)
            : (buttonRect.minY - th - 8)
        let rect = CGRect(x: tx, y: ty, width: tw, height: th)
        drawPill(rect, radius: 6, in: ctx)
        (text as NSString).draw(at: CGPoint(x: tx + 8, y: ty + 4), withAttributes: attrs)
    }

    private func drawToolbar(_ tb: ToolbarLayout, in ctx: CGContext) {
        drawPill(tb.bar1Rect, radius: 10, in: ctx)
        drawPill(tb.bar2Rect, radius: 9, in: ctx)

        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14))
        ctx.setLineWidth(1.0)
        for dx in tb.dividersBar1 {
            ctx.move(to: CGPoint(x: dx + 0.5, y: tb.bar1Rect.minY + 9))
            ctx.addLine(to: CGPoint(x: dx + 0.5, y: tb.bar1Rect.maxY - 9))
            ctx.strokePath()
        }
        ctx.move(to: CGPoint(x: tb.dividerBar2 + 0.5, y: tb.bar2Rect.minY + 7))
        ctx.addLine(to: CGPoint(x: tb.dividerBar2 + 0.5, y: tb.bar2Rect.maxY - 7))
        ctx.strokePath()

        let closestStroke = ShotPalette.strokePresets.enumerated().min {
            abs($0.element - strokeWidth) < abs($1.element - strokeWidth)
        }?.offset ?? 1

        let canUndo = !annotations.isEmpty
        let canRedo = !redoStack.isEmpty

        for btn in tb.buttons {
            let isHover = hoverAction == btn.action
            let r = btn.rect
            let center = CGPoint(x: r.midX, y: r.midY)

            switch btn.action {
            case .tool(let tool):
                let selected = tool == activeTool
                if selected || isHover {
                    let bg = selected
                        ? CGColor(srgbRed: 0.42, green: 0.36, blue: 0.91, alpha: 0.96)
                        : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.11)
                    fillRounded(r, radius: 7, color: bg, in: ctx)
                }
                let col = selected
                    ? CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
                    : CGColor(srgbRed: 0.91, green: 0.92, blue: 0.95, alpha: 1)
                drawToolIcon(tool, at: center, color: col, in: ctx)

            case .undo:
                if isHover && canUndo {
                    fillRounded(r, radius: 7, color: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.11), in: ctx)
                }
                let col = canUndo
                    ? CGColor(srgbRed: 0.91, green: 0.92, blue: 0.95, alpha: 1)
                    : CGColor(srgbRed: 0.47, green: 0.48, blue: 0.53, alpha: 0.6)
                drawUndoIcon(at: center, color: col, mirror: false, in: ctx)

            case .redo:
                if isHover && canRedo {
                    fillRounded(r, radius: 7, color: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.11), in: ctx)
                }
                let col = canRedo
                    ? CGColor(srgbRed: 0.91, green: 0.92, blue: 0.95, alpha: 1)
                    : CGColor(srgbRed: 0.47, green: 0.48, blue: 0.53, alpha: 0.6)
                drawUndoIcon(at: center, color: col, mirror: true, in: ctx)

            case .copy:
                let bg = isHover
                    ? CGColor(srgbRed: 0.19, green: 0.82, blue: 0.35, alpha: 0.92)
                    : CGColor(srgbRed: 0.19, green: 0.82, blue: 0.35, alpha: 0.17)
                fillRounded(r, radius: 7, color: bg, in: ctx)
                let col = isHover
                    ? CGColor(srgbRed: 0.07, green: 0.09, blue: 0.08, alpha: 1)
                    : CGColor(srgbRed: 0.43, green: 0.94, blue: 0.57, alpha: 1)
                drawCopyIcon(at: center, color: col, in: ctx)

            case .save:
                let bg = isHover
                    ? CGColor(srgbRed: 0.04, green: 0.52, blue: 1.0, alpha: 0.92)
                    : CGColor(srgbRed: 0.04, green: 0.52, blue: 1.0, alpha: 0.17)
                fillRounded(r, radius: 7, color: bg, in: ctx)
                let col = isHover
                    ? CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
                    : CGColor(srgbRed: 0.45, green: 0.73, blue: 1.0, alpha: 1)
                drawSaveIcon(at: center, color: col, in: ctx)

            case .close:
                if isHover {
                    fillRounded(r, radius: 7, color: CGColor(srgbRed: 1.0, green: 0.27, blue: 0.23, alpha: 0.9), in: ctx)
                }
                let col = isHover
                    ? CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
                    : CGColor(srgbRed: 1.0, green: 0.45, blue: 0.43, alpha: 1)
                drawCloseIcon(at: center, color: col, in: ctx)

            case .color(let idx):
                let swatch = ShotPalette.colors[idx]
                let selected = idx == colorIdx
                if selected || isHover {
                    let ringR: CGFloat = selected ? 9.5 : 9.0
                    let ringRect = CGRect(x: center.x - ringR, y: center.y - ringR, width: ringR * 2, height: ringR * 2)
                    ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: selected ? 1.0 : 0.6))
                    ctx.setLineWidth(selected ? 2.0 : 1.3)
                    ctx.strokeEllipse(in: ringRect)
                }
                let dotR: CGFloat = 6.8
                let dotRect = CGRect(x: center.x - dotR, y: center.y - dotR, width: dotR * 2, height: dotR * 2)
                ctx.setFillColor(swatch.cgColor())
                ctx.fillEllipse(in: dotRect)
                if swatch.isVeryDark {
                    ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.38))
                    ctx.setLineWidth(1.0)
                    ctx.strokeEllipse(in: dotRect)
                }

            case .stroke(let idx):
                let selected = idx == closestStroke
                if selected || isHover {
                    let bg = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: selected ? 0.17 : 0.09)
                    fillRounded(r.insetBy(dx: 1, dy: 1), radius: 6, color: bg, in: ctx)
                }
                let dotR: CGFloat = [2.3, 3.7, 5.3, 7.0][idx]
                let dotRect = CGRect(x: center.x - dotR, y: center.y - dotR, width: dotR * 2, height: dotR * 2)
                let dotColor = currentColor.isVeryDark
                    ? CGColor(srgbRed: 0.85, green: 0.86, blue: 0.90, alpha: 1)
                    : currentColor.cgColor()
                ctx.setFillColor(dotColor)
                ctx.fillEllipse(in: dotRect)
            }
        }
    }

    private func fillRounded(_ rect: CGRect, radius: CGFloat, color: CGColor, in ctx: CGContext) {
        let p = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.setFillColor(color)
        ctx.addPath(p)
        ctx.fillPath()
    }

    private func drawToolIcon(_ tool: Tool, at c: CGPoint, color: CGColor, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        switch tool {
        case .move:
            ctx.setLineWidth(1.6)
            ctx.move(to: CGPoint(x: c.x - 7, y: c.y))
            ctx.addLine(to: CGPoint(x: c.x + 7, y: c.y))
            ctx.move(to: CGPoint(x: c.x, y: c.y - 7))
            ctx.addLine(to: CGPoint(x: c.x, y: c.y + 7))
            ctx.move(to: CGPoint(x: c.x - 4.5, y: c.y - 2.5))
            ctx.addLine(to: CGPoint(x: c.x - 7, y: c.y))
            ctx.addLine(to: CGPoint(x: c.x - 4.5, y: c.y + 2.5))
            ctx.move(to: CGPoint(x: c.x + 4.5, y: c.y - 2.5))
            ctx.addLine(to: CGPoint(x: c.x + 7, y: c.y))
            ctx.addLine(to: CGPoint(x: c.x + 4.5, y: c.y + 2.5))
            ctx.move(to: CGPoint(x: c.x - 2.5, y: c.y - 4.5))
            ctx.addLine(to: CGPoint(x: c.x, y: c.y - 7))
            ctx.addLine(to: CGPoint(x: c.x + 2.5, y: c.y - 4.5))
            ctx.move(to: CGPoint(x: c.x - 2.5, y: c.y + 4.5))
            ctx.addLine(to: CGPoint(x: c.x, y: c.y + 7))
            ctx.addLine(to: CGPoint(x: c.x + 2.5, y: c.y + 4.5))
            ctx.strokePath()

        case .freehand:
            ctx.setLineWidth(1.7)
            ctx.move(to: CGPoint(x: c.x - 6.5, y: c.y + 6.5))
            ctx.addLine(to: CGPoint(x: c.x - 5.0, y: c.y + 1.5))
            ctx.addLine(to: CGPoint(x: c.x + 3.5, y: c.y - 7.0))
            ctx.addLine(to: CGPoint(x: c.x + 7.0, y: c.y - 3.5))
            ctx.addLine(to: CGPoint(x: c.x - 1.5, y: c.y + 5.0))
            ctx.closePath()
            ctx.strokePath()

        case .arrow:
            ctx.setLineWidth(2.1)
            ctx.move(to: CGPoint(x: c.x - 6.5, y: c.y + 6.5))
            ctx.addLine(to: CGPoint(x: c.x + 5.5, y: c.y - 5.5))
            ctx.strokePath()
            ctx.move(to: CGPoint(x: c.x + 7.0, y: c.y - 7.0))
            ctx.addLine(to: CGPoint(x: c.x - 0.5, y: c.y - 6.0))
            ctx.addLine(to: CGPoint(x: c.x + 6.0, y: c.y + 0.5))
            ctx.closePath()
            ctx.fillPath()

        case .line:
            ctx.setLineWidth(2.2)
            ctx.move(to: CGPoint(x: c.x - 6.5, y: c.y + 6.5))
            ctx.addLine(to: CGPoint(x: c.x + 6.5, y: c.y - 6.5))
            ctx.strokePath()

        case .rect:
            ctx.setLineWidth(1.9)
            let p = CGPath(roundedRect: CGRect(x: c.x - 7, y: c.y - 5.5, width: 14, height: 11), cornerWidth: 2, cornerHeight: 2, transform: nil)
            ctx.addPath(p)
            ctx.strokePath()

        case .highlighter:
            ctx.move(to: CGPoint(x: c.x - 4.0, y: c.y + 3.5))
            ctx.addLine(to: CGPoint(x: c.x + 3.5, y: c.y - 6.5))
            ctx.addLine(to: CGPoint(x: c.x + 7.0, y: c.y - 3.0))
            ctx.addLine(to: CGPoint(x: c.x - 0.5, y: c.y + 5.5))
            ctx.closePath()
            ctx.fillPath()
            ctx.setLineWidth(2.4)
            ctx.move(to: CGPoint(x: c.x - 7.0, y: c.y + 7.0))
            ctx.addLine(to: CGPoint(x: c.x + 6.5, y: c.y + 7.0))
            ctx.strokePath()
        }
    }

    private func drawUndoIcon(at c: CGPoint, color: CGColor, mirror: Bool, in ctx: CGContext) {
        let s: CGFloat = mirror ? -1.0 : 1.0
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setStrokeColor(color)
        ctx.setLineWidth(1.8)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        ctx.move(to: CGPoint(x: c.x - 2.5 * s, y: c.y - 5.5))
        ctx.addLine(to: CGPoint(x: c.x - 6.5 * s, y: c.y - 2.0))
        ctx.addLine(to: CGPoint(x: c.x - 2.5 * s, y: c.y + 1.5))

        ctx.move(to: CGPoint(x: c.x - 6.0 * s, y: c.y - 2.0))
        ctx.addLine(to: CGPoint(x: c.x + 2.0 * s, y: c.y - 2.0))
        ctx.addQuadCurve(to: CGPoint(x: c.x + 6.5 * s, y: c.y + 2.0), control: CGPoint(x: c.x + 6.5 * s, y: c.y - 2.0))
        ctx.addQuadCurve(to: CGPoint(x: c.x + 2.0 * s, y: c.y + 5.5), control: CGPoint(x: c.x + 6.5 * s, y: c.y + 5.5))
        ctx.addLine(to: CGPoint(x: c.x - 1.0 * s, y: c.y + 5.5))
        ctx.strokePath()
    }

    private func drawCopyIcon(at c: CGPoint, color: CGColor, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setStrokeColor(color)
        ctx.setLineWidth(1.7)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        let front = CGPath(roundedRect: CGRect(x: c.x - 2.5, y: c.y - 2.5, width: 9, height: 9.5), cornerWidth: 1.8, cornerHeight: 1.8, transform: nil)
        ctx.addPath(front)
        ctx.strokePath()

        ctx.move(to: CGPoint(x: c.x - 4.5, y: c.y + 2.5))
        ctx.addLine(to: CGPoint(x: c.x - 6.5, y: c.y + 2.5))
        ctx.addLine(to: CGPoint(x: c.x - 6.5, y: c.y - 6.5))
        ctx.addLine(to: CGPoint(x: c.x + 2.5, y: c.y - 6.5))
        ctx.addLine(to: CGPoint(x: c.x + 2.5, y: c.y - 4.5))
        ctx.strokePath()
    }

    private func drawSaveIcon(at c: CGPoint, color: CGColor, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setStrokeColor(color)
        ctx.setLineWidth(1.9)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        ctx.move(to: CGPoint(x: c.x, y: c.y - 6.5))
        ctx.addLine(to: CGPoint(x: c.x, y: c.y + 2.5))
        ctx.move(to: CGPoint(x: c.x - 3.8, y: c.y - 1.0))
        ctx.addLine(to: CGPoint(x: c.x, y: c.y + 2.8))
        ctx.addLine(to: CGPoint(x: c.x + 3.8, y: c.y - 1.0))

        ctx.move(to: CGPoint(x: c.x - 6.5, y: c.y + 3.0))
        ctx.addLine(to: CGPoint(x: c.x - 6.5, y: c.y + 6.5))
        ctx.addLine(to: CGPoint(x: c.x + 6.5, y: c.y + 6.5))
        ctx.addLine(to: CGPoint(x: c.x + 6.5, y: c.y + 3.0))
        ctx.strokePath()
    }

    private func drawCloseIcon(at c: CGPoint, color: CGColor, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setStrokeColor(color)
        ctx.setLineWidth(2.0)
        ctx.setLineCap(.round)

        ctx.move(to: CGPoint(x: c.x - 5.5, y: c.y - 5.5))
        ctx.addLine(to: CGPoint(x: c.x + 5.5, y: c.y + 5.5))
        ctx.move(to: CGPoint(x: c.x + 5.5, y: c.y - 5.5))
        ctx.addLine(to: CGPoint(x: c.x - 5.5, y: c.y + 5.5))
        ctx.strokePath()
    }
}
