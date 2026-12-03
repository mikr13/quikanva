import AppKit
import UniformTypeIdentifiers

enum AlignmentGuideAxis: Equatable {
    case horizontal, vertical
}

struct AlignmentGuide: Equatable {
    let axis: AlignmentGuideAxis
    let position: CGFloat
    let start: CGFloat
    let end: CGFloat
}

struct AlignmentSnapResult: Equatable {
    let translation: CGPoint
    let guides: [AlignmentGuide]
}

enum AlignmentSnapper {
    private struct Candidate {
        let delta: CGFloat
        let position: CGFloat
        let start: CGFloat
        let end: CGFloat
    }

    static func snap(bounds: CGRect,
                     translation: CGPoint,
                     targets: [CGRect],
                     viewport: CGRect,
                     gridSpacing: CGFloat = 20,
                     threshold: CGFloat = 6) -> AlignmentSnapResult {
        let proposed = bounds.offsetBy(dx: translation.x, dy: translation.y)
        let references = targets + [viewport]
        let vertical = candidate(movingAnchors: [proposed.minX, proposed.midX, proposed.maxX],
                                 references: references,
                                 referenceAnchors: { [$0.minX, $0.midX, $0.maxX] },
                                 referenceRange: { ($0.minY, $0.maxY) },
                                 movingRange: (proposed.minY, proposed.maxY),
                                 gridSpacing: gridSpacing,
                                 gridRange: (viewport.minY, viewport.maxY),
                                 threshold: threshold)
        let horizontal = candidate(movingAnchors: [proposed.minY, proposed.midY, proposed.maxY],
                                   references: references,
                                   referenceAnchors: { [$0.minY, $0.midY, $0.maxY] },
                                   referenceRange: { ($0.minX, $0.maxX) },
                                   movingRange: (proposed.minX, proposed.maxX),
                                   gridSpacing: gridSpacing,
                                   gridRange: (viewport.minX, viewport.maxX),
                                   threshold: threshold)

        var guides = [AlignmentGuide]()
        if let vertical {
            guides.append(AlignmentGuide(axis: .vertical,
                                         position: vertical.position,
                                         start: vertical.start,
                                         end: vertical.end))
        }
        if let horizontal {
            guides.append(AlignmentGuide(axis: .horizontal,
                                         position: horizontal.position,
                                         start: horizontal.start,
                                         end: horizontal.end))
        }
        return AlignmentSnapResult(
            translation: CGPoint(x: translation.x + (vertical?.delta ?? 0),
                                 y: translation.y + (horizontal?.delta ?? 0)),
            guides: guides
        )
    }

    private static func candidate(movingAnchors: [CGFloat],
                                  references: [CGRect],
                                  referenceAnchors: (CGRect) -> [CGFloat],
                                  referenceRange: (CGRect) -> (CGFloat, CGFloat),
                                  movingRange: (CGFloat, CGFloat),
                                  gridSpacing: CGFloat,
                                  gridRange: (CGFloat, CGFloat),
                                  threshold: CGFloat) -> Candidate? {
        var best: Candidate?
        for reference in references {
            let range = referenceRange(reference)
            for movingAnchor in movingAnchors {
                for referenceAnchor in referenceAnchors(reference) {
                    let delta = referenceAnchor - movingAnchor
                    guard abs(delta) <= threshold else { continue }
                    let candidate = Candidate(delta: delta,
                                              position: referenceAnchor,
                                              start: min(movingRange.0, range.0),
                                              end: max(movingRange.1, range.1))
                    if best.map({ abs(delta) < abs($0.delta) }) ?? true {
                        best = candidate
                    }
                }
            }
        }
        if let best { return best }
        guard gridSpacing > 0 else { return nil }
        for movingAnchor in movingAnchors {
            let gridAnchor = (movingAnchor / gridSpacing).rounded() * gridSpacing
            let delta = gridAnchor - movingAnchor
            guard abs(delta) <= threshold else { continue }
            let candidate = Candidate(delta: delta,
                                      position: gridAnchor,
                                      start: gridRange.0,
                                      end: gridRange.1)
            if best.map({ abs(delta) < abs($0.delta) }) ?? true {
                best = candidate
            }
        }
        return best
    }
}

final class CanvasNSView: NSView {
    var scene = CanvasScene() { didSet { redraw() } }
    var tool: ToolKind = .freedraw {
        didSet {
            guard tool != oldValue else { return }
            endTextEditing()
            isEditingPoints = false
            if tool != .select, !selectedIDs.isEmpty {
                selectedIDs.removeAll()
                notifySelectionChange()
            }
            window?.invalidateCursorRects(for: self)
            redraw()
            onToolChange?(tool)
        }
    }
    var style = ElementStyle() {
        didSet {
            guard style != oldValue, let session = textSession, session.elementID == nil else { return }
            textSession?.style = style
            applyTextEditorStyle()
        }
    }
    var toolShortcuts = ToolShortcutConfiguration.defaultValue
    var onCommit: ((CanvasScene) -> Void)?
    var onToolChange: ((ToolKind) -> Void)?
    var onSelectionChange: ((ElementStyle?, Bool) -> Void)?
    var onImageShadowChange: ((Bool?) -> Void)?
    var onCurveChange: ((Double?) -> Void)?
    var onCommandHandled: (() -> Void)?
    var onCopyImage: (() -> Void)?
    var onExportPNG: (() -> Void)?
    var command: CanvasCommand? {
        didSet {
            guard let command, command != oldValue else { return }
            apply(command)
        }
    }

    private var live: Element?
    private var selectedIDs = Set<UUID>()
    private var pasteCount = 0
    private var pasteChangeCount = -1
    private var textEditor: CanvasTextView?
    private var textSession: TextSession?
    private let textLayer = CanvasTextLayer()
    private let canvasUndoManager = UndoManager()
    private var cameraTimer: Timer?
    private var cameraAnimation: CameraAnimation?
    private let committedSceneView = CanvasCommittedSceneView()
    private let liveOverlayView = CanvasLiveOverlayView()
    private(set) var alignmentGuides = [AlignmentGuide]()

    private struct TextSession {
        var elementID: UUID?
        var anchor: CGPoint
        var box: TextBox
        var style: ElementStyle
    }

    private struct CameraAnimation {
        let from: Camera
        let to: Camera
        let start: TimeInterval
        let duration: TimeInterval
    }

    private enum SelectionHandle {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left, rotate
    }

    private enum PointHandle {
        case start, control, end
    }

    private enum Drag {
        case none
        case drawing
        case erasing(original: CanvasScene)
        case moving(original: CanvasScene, origin: CGPoint, starts: [UUID: [Point]])
        case resizing(original: CanvasScene, handle: SelectionHandle, bounds: CGRect, points: [Point], grab: CGPoint)
        case rotating(original: CanvasScene, center: CGPoint, startAngle: CGFloat, points: [Point])
        case editingPoint(original: CanvasScene, elementID: UUID, handle: PointHandle)
        case selecting(start: CGPoint, current: CGPoint, additive: Bool, initial: Set<UUID>)
        case panning(original: CanvasScene, startPan: CGPoint, startMouse: CGPoint)
        case placingText(start: CGPoint, current: CGPoint)
    }
    private var drag: Drag = .none
    private var isEditingPoints = false

    private static let pasteboardType = NSPasteboard.PasteboardType("com.mihirpandey.quikanva.elements")

    var pointEditingEnabled: Bool { isEditingPoints }

    var textEditorView: NSTextView? { textEditor }

    /// Remote replacements start a new undo history and never interrupt an active edit.
    func reloadScene(_ updated: CanvasScene) -> Bool {
        guard case .none = drag, textSession == nil, cameraAnimation == nil else { return false }
        scene = updated
        selectedIDs.removeAll()
        isEditingPoints = false
        canvasUndoManager.removeAllActions()
        notifySelectionChange()
        return true
    }

    private func redraw() {
        needsDisplay = true
        committedSceneView.needsDisplay = true
        liveOverlayView.needsDisplay = true
        if textEditor != nil { layoutTextEditor() }
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var undoManager: UndoManager? { canvasUndoManager }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        registerForDraggedTypes([.fileURL, .png, .tiff])
        committedSceneView.owner = self
        liveOverlayView.owner = self
        for subview in [committedSceneView, liveOverlayView] {
            subview.wantsLayer = true
            subview.translatesAutoresizingMaskIntoConstraints = false
            addSubview(subview)
            NSLayoutConstraint.activate([
                subview.leadingAnchor.constraint(equalTo: leadingAnchor),
                subview.trailingAnchor.constraint(equalTo: trailingAnchor),
                subview.topAnchor.constraint(equalTo: topAnchor),
                subview.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
        addSubview(textLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        layoutTextEditor()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { stopCameraAnimation(committingProgress: true) }
        super.viewWillMove(toWindow: newWindow)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(scene.background?.cgColor ?? RGBAColor.beige.cgColor)
        ctx.fill(bounds)
    }

    fileprivate func drawCommittedScene(in ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: CGFloat(scene.camera.panX), y: CGFloat(scene.camera.panY))
        ctx.scaleBy(x: CGFloat(scene.camera.zoom), y: CGFloat(scene.camera.zoom))
        if let editingID = textSession?.elementID {
            var visible = scene
            visible.elements.removeAll { $0.id == editingID }
            Renderer.draw(visible, in: ctx)
        } else {
            Renderer.draw(scene, in: ctx)
        }
        ctx.restoreGState()
    }

    fileprivate func drawLiveOverlay(in ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: CGFloat(scene.camera.panX), y: CGFloat(scene.camera.panY))
        ctx.scaleBy(x: CGFloat(scene.camera.zoom), y: CGFloat(scene.camera.zoom))
        if let live {
            Renderer.draw(CanvasScene(elements: [live], camera: scene.camera, background: nil), in: ctx)
        }
        drawAlignmentGuides(in: ctx)
        drawSelection(in: ctx)
        drawTextEditingBox(in: ctx)
        if case .selecting(let start, let current, _, _) = drag {
            let box = CGRect(corner: start, current)
            ctx.setFillColor(NSColor.controlAccentColor.withAlphaComponent(0.1).cgColor)
            ctx.fill(box)
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(1 / CGFloat(scene.camera.zoom))
            ctx.setLineDash(phase: 0, lengths: [5 / CGFloat(scene.camera.zoom), 4 / CGFloat(scene.camera.zoom)])
            ctx.stroke(box)
        }
        ctx.restoreGState()
    }

    private func drawAlignmentGuides(in ctx: CGContext) {
        guard !alignmentGuides.isEmpty else { return }
        let zoom = CGFloat(scene.camera.zoom)
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.systemPink.withAlphaComponent(0.9).cgColor)
        ctx.setLineWidth(1 / zoom)
        ctx.setLineDash(phase: 0, lengths: [4 / zoom, 3 / zoom])
        for guide in alignmentGuides {
            switch guide.axis {
            case .horizontal:
                ctx.move(to: CGPoint(x: guide.start, y: guide.position))
                ctx.addLine(to: CGPoint(x: guide.end, y: guide.position))
            case .vertical:
                ctx.move(to: CGPoint(x: guide.position, y: guide.start))
                ctx.addLine(to: CGPoint(x: guide.position, y: guide.end))
            }
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    private func drawTextEditingBox(in ctx: CGContext) {
        let box: CGRect
        if let editor = textEditor {
            box = editor.frame
        } else if case .placingText(let start, let current) = drag {
            let lineHeight = TextLayout.lineHeight(for: style)
            box = CGRect(corner: start, CGPoint(x: current.x, y: max(current.y, start.y + lineHeight)))
        } else {
            return
        }
        let zoom = CGFloat(scene.camera.zoom)
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.controlAccentColor.withAlphaComponent(0.6).cgColor)
        ctx.setLineWidth(1 / zoom)
        ctx.setLineDash(phase: 0, lengths: [4 / zoom, 3 / zoom])
        ctx.stroke(box.insetBy(dx: -4 / zoom, dy: -3 / zoom))
        ctx.restoreGState()
    }

    private func drawSelection(in ctx: CGContext) {
        guard tool == .select, textSession == nil, let frame = selectionFrame else { return }
        let box = frame.box
        let zoom = CGFloat(scene.camera.zoom)
        ctx.saveGState()
        if showsSelectionBox {
            ctx.saveGState()
            if frame.rotation != 0 {
                ctx.translateBy(x: box.midX, y: box.midY)
                ctx.rotate(by: frame.rotation)
                ctx.translateBy(x: -box.midX, y: -box.midY)
            }
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(1.5 / zoom)
            ctx.setLineDash(phase: 0, lengths: [5 / zoom, 4 / zoom])
            ctx.stroke(box)
            ctx.setLineDash(phase: 0, lengths: [])
            for handle in selectionHandles where handle != .rotate {
                let point = handlePoint(handle, in: box)
                let size = 8 / zoom
                let rect = CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size)
                ctx.setFillColor(NSColor.windowBackgroundColor.cgColor)
                ctx.fillEllipse(in: rect)
                ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
                ctx.strokeEllipse(in: rect)
            }
            if selectionHandles.contains(.rotate) {
                let rotatePoint = handlePoint(.rotate, in: box)
                ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
                ctx.setLineWidth(1 / zoom)
                ctx.move(to: CGPoint(x: box.midX, y: box.minY))
                ctx.addLine(to: rotatePoint)
                ctx.strokePath()
                ctx.setFillColor(NSColor.windowBackgroundColor.cgColor)
                ctx.fillEllipse(in: CGRect(x: rotatePoint.x - 4 / zoom,
                                           y: rotatePoint.y - 4 / zoom,
                                           width: 8 / zoom,
                                           height: 8 / zoom))
                ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
                ctx.strokeEllipse(in: CGRect(x: rotatePoint.x - 4 / zoom,
                                             y: rotatePoint.y - 4 / zoom,
                                             width: 8 / zoom,
                                             height: 8 / zoom))
            }
            ctx.restoreGState()
        }
        if isEditingPoints, let element = editableElement {
            drawPointEditingHandles(for: element, in: ctx, zoom: zoom)
        }
        ctx.restoreGState()
    }

    private func drawPointEditingHandles(for element: Element, in ctx: CGContext, zoom: CGFloat) {
        let start = element.points[0].cg
        let end = element.points.last?.cg ?? start
        let control = controlPoint(for: element)

        drawPointHandle(at: start, in: ctx, zoom: zoom, filled: false)
        drawPointHandle(at: control, in: ctx, zoom: zoom, filled: true)
        drawPointHandle(at: end, in: ctx, zoom: zoom, filled: false)
    }

    private func drawPointHandle(at point: CGPoint, in ctx: CGContext, zoom: CGFloat, filled: Bool) {
        let size = 10 / zoom
        let rect = CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size)
        ctx.setFillColor(filled ? NSColor.controlAccentColor.cgColor : NSColor.windowBackgroundColor.cgColor)
        ctx.fillEllipse(in: rect)
        ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
        ctx.setLineWidth(1.5 / zoom)
        ctx.strokeEllipse(in: rect)
    }

    private var selectionBounds: CGRect? {
        scene.elements.lazy
            .filter { self.selectedIDs.contains($0.id) }
            .compactMap(Self.bounds(of:))
            .reduce(into: nil) { result, box in
                result = result?.union(box) ?? box
            }?.insetBy(dx: -6, dy: -6)
    }

    private var selectedStyle: ElementStyle? {
        let selected = scene.elements.filter { selectedIDs.contains($0.id) }
        guard let first = selected.first?.style,
              selected.dropFirst().allSatisfy({ $0.style == first }) else { return nil }
        return first
    }

    private var selectedImageShadow: Bool? {
        guard selectedIDs.count == 1,
              let selected = scene.elements.first(where: { selectedIDs.contains($0.id) }),
              selected.kind == .image else { return nil }
        return selected.imageShadow ?? true
    }

    private var selectedCurve: Double? {
        guard selectedIDs.count == 1,
              let selected = scene.elements.first(where: { selectedIDs.contains($0.id) }),
              selected.kind == .line || selected.kind == .arrow else { return nil }
        return Self.curveValue(for: selected)
    }

    private var selectedTextElement: Element? {
        guard selectedIDs.count == 1,
              let element = scene.elements.first(where: { selectedIDs.contains($0.id) }),
              element.kind == .text else { return nil }
        return element
    }

    private var selectionHandles: [SelectionHandle] {
        guard selectedIDs.count == 1 else { return [] }
        guard selectedTextElement == nil else {
            return [.topLeft, .topRight, .right, .bottomRight, .bottomLeft, .left]
        }
        return [.rotate, .topLeft, .top, .topRight, .right, .bottomRight, .bottom, .bottomLeft, .left]
    }

    private var showsSelectionBox: Bool {
        guard isEditingPoints, let element = editableElement else { return true }
        return element.points.count >= 3
    }

    private var selectionFrame: (box: CGRect, rotation: CGFloat)? {
        guard selectedIDs.count == 1,
              let element = scene.elements.first(where: { selectedIDs.contains($0.id) }),
              let box = Self.localBounds(of: element) else {
            return selectionBounds.map { ($0, 0) }
        }
        return (box.insetBy(dx: -6, dy: -6), Self.rotation(of: element))
    }

    private var visibleSceneRect: CGRect {
        CGRect(corner: scenePoint(bounds.origin), scenePoint(CGPoint(x: bounds.maxX, y: bounds.maxY)))
    }

    private var editableElement: Element? {
        guard selectedIDs.count == 1,
              let element = scene.elements.first(where: { selectedIDs.contains($0.id) }),
              (element.kind == .line || element.kind == .arrow),
              element.points.count >= 2 else { return nil }
        return element
    }

    func notifySelectionChange() {
        if editableElement == nil { isEditingPoints = false }
        onSelectionChange?(selectedStyle, !selectedIDs.isEmpty)
        onImageShadowChange?(selectedImageShadow)
        onCurveChange?(selectedCurve)
    }

    private func handlePoint(_ handle: SelectionHandle, in box: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: CGPoint(x: box.minX, y: box.minY)
        case .top: CGPoint(x: box.midX, y: box.minY)
        case .topRight: CGPoint(x: box.maxX, y: box.minY)
        case .right: CGPoint(x: box.maxX, y: box.midY)
        case .bottomRight: CGPoint(x: box.maxX, y: box.maxY)
        case .bottom: CGPoint(x: box.midX, y: box.maxY)
        case .bottomLeft: CGPoint(x: box.minX, y: box.maxY)
        case .left: CGPoint(x: box.minX, y: box.midY)
        case .rotate: CGPoint(x: box.midX, y: box.minY - 30 / CGFloat(scene.camera.zoom))
        }
    }

    private func scenePoint(_ event: NSEvent) -> CGPoint {
        let local = convert(event.locationInWindow, from: nil)
        return scenePoint(local)
    }

    private func scenePoint(_ local: CGPoint) -> CGPoint {
        return CGPoint(x: (local.x - CGFloat(scene.camera.panX)) / CGFloat(scene.camera.zoom),
                       y: (local.y - CGFloat(scene.camera.panY)) / CGFloat(scene.camera.zoom))
    }

    private func viewPoint(_ scenePoint: CGPoint) -> CGPoint {
        CGPoint(x: scenePoint.x * CGFloat(scene.camera.zoom) + CGFloat(scene.camera.panX),
                y: scenePoint.y * CGFloat(scene.camera.zoom) + CGFloat(scene.camera.panY))
    }

    override func mouseDown(with event: NSEvent) {
        alignmentGuides.removeAll()
        let wasTextEditing = textEditor != nil
        endTextEditing()
        if wasTextEditing { tool = .select }
        stopCameraAnimation(committingProgress: true)
        window?.makeFirstResponder(self)
        let p = scenePoint(event)
        switch tool {
        case .hand:
            NSCursor.closedHand.set()
            drag = .panning(original: scene,
                            startPan: CGPoint(x: scene.camera.panX, y: scene.camera.panY),
                            startMouse: convert(event.locationInWindow, from: nil))
        case .select:
            if event.modifierFlags.contains(.command), event.clickCount >= 2,
               let hit = pickElement(p), hit.kind == .line || hit.kind == .arrow {
                selectedIDs = [hit.id]
                notifySelectionChange()
                isEditingPoints = true
                redraw()
                return
            }
            if isEditingPoints, let handle = pointHandle(at: p), let element = editableElement {
                drag = .editingPoint(original: scene, elementID: element.id, handle: handle)
                redraw()
                return
            }
            if event.clickCount >= 2, !event.modifierFlags.contains(.command) {
                let hit = pickElement(p)
                if let hit, hit.kind == .text {
                    beginEditing(hit, caretAt: p)
                    return
                }
                if hit == nil {
                    beginNewText(at: p)
                    return
                }
            }
            beginSelection(at: p, event: event)
        case .eraser:
            drag = .erasing(original: scene)
            eraseAt(p)
        case .text:
            if let hit = pickElement(p), hit.kind == .text {
                beginEditing(hit, caretAt: p)
                return
            }
            drag = .placingText(start: p, current: p)
        case .freedraw:
            live = Element(kind: .freedraw, points: [Point(p)], style: style)
            drag = .drawing
        case .rectangle, .ellipse, .diamond, .line, .arrow:
            if let kind = tool.elementKind {
                live = Element(kind: kind, points: [Point(p), Point(p)], style: style)
                drag = .drawing
            }
        }
        redraw()
    }

    private func beginSelection(at p: CGPoint, event: NSEvent) {
        let shift = event.modifierFlags.contains(.shift)
        if let handle = selectionHandle(at: p), selectedIDs.count == 1 {
            guard let id = selectedIDs.first,
                  let element = scene.elements.first(where: { $0.id == id }),
                  let box = Self.localBounds(of: element) else { return }
            if handle == .rotate {
                let center = CGPoint(x: box.midX, y: box.midY)
                drag = .rotating(original: scene,
                                 center: center,
                                 startAngle: atan2(p.y - center.y, p.x - center.x),
                                 points: element.points)
            } else {
                let local = Self.localPoint(p, in: element)
                let grabbed = handlePoint(handle, in: box)
                drag = .resizing(original: scene,
                                 handle: handle,
                                 bounds: box,
                                 points: element.points,
                                 grab: CGPoint(x: local.x - grabbed.x, y: local.y - grabbed.y))
            }
            return
        }

        if let hit = pickElement(p) {
            if shift {
                if selectedIDs.contains(hit.id) {
                    selectedIDs.remove(hit.id)
                } else {
                    selectedIDs.insert(hit.id)
                }
                notifySelectionChange()
                return
            }
            if !selectedIDs.contains(hit.id) { selectedIDs = [hit.id] }
            notifySelectionChange()
            let starts = Dictionary(uniqueKeysWithValues: selectedIDs.compactMap { id in
                scene.elements.first(where: { $0.id == id }).map { (id, $0.points) }
            })
            drag = .moving(original: scene, origin: p, starts: starts)
            return
        }

        if !shift { selectedIDs.removeAll() }
        notifySelectionChange()
        drag = .selecting(start: p, current: p, additive: shift, initial: selectedIDs)
    }

    override func mouseDragged(with event: NSEvent) {
        let p = scenePoint(event)
        switch drag {
        case .drawing:
            guard var element = live else { return }
            if element.kind == .freedraw {
                element.points.append(Point(p))
            } else if element.points.count >= 2 {
                element.points[1] = Point(p)
            }
            live = element
            liveOverlayView.needsDisplay = true
            return
        case .erasing:
            eraseAt(p)
        case .moving(let original, let origin, let starts):
            let translation = CGPoint(x: p.x - origin.x, y: p.y - origin.y)
            let selectedBounds = original.elements.lazy
                .filter { self.selectedIDs.contains($0.id) }
                .compactMap(Self.bounds(of:))
                .reduce(into: nil) { result, box in
                    result = result?.union(box) ?? box
                }
            let targetBounds = original.elements.compactMap { element in
                selectedIDs.contains(element.id) ? nil : Self.bounds(of: element)
            }
            let viewport = visibleSceneRect
            let snapped: AlignmentSnapResult
            if event.modifierFlags.contains(.option) {
                snapped = AlignmentSnapResult(translation: translation, guides: [])
            } else if let selectedBounds {
                snapped = AlignmentSnapper.snap(bounds: selectedBounds,
                                                translation: translation,
                                                targets: targetBounds,
                                                viewport: viewport,
                                                threshold: 6 / CGFloat(scene.camera.zoom))
            } else {
                snapped = AlignmentSnapResult(translation: translation, guides: [])
            }
            alignmentGuides = snapped.guides
            for (id, points) in starts {
                guard let index = scene.elements.firstIndex(where: { $0.id == id }) else { continue }
                scene.elements[index].points = points.map {
                    Point(x: $0.x + snapped.translation.x, y: $0.y + snapped.translation.y)
                }
            }
        case .resizing(let original, let handle, let originalBounds, let points, let grab):
            guard let id = selectedIDs.first,
                  let index = scene.elements.firstIndex(where: { $0.id == id }),
                  let source = original.elements.first(where: { $0.id == id }) else { return }
            let local = Self.localPoint(p, in: source)
            let pointer = CGPoint(x: local.x - grab.x, y: local.y - grab.y)
            if source.kind == .text {
                scene.elements[index] = resizedText(source, handle: handle, from: originalBounds, pointer: pointer)
                break
            }
            let resized = resizedPoints(points,
                                        from: originalBounds,
                                        handle: handle,
                                        pointer: pointer,
                                        preserveAspect: event.modifierFlags.contains(.shift))
            scene.elements[index].points = recentered(resized,
                                                      rotatedBy: Self.rotation(of: source),
                                                      around: CGPoint(x: originalBounds.midX, y: originalBounds.midY))
        case .rotating(let original, let center, let startAngle, let points):
            guard let id = selectedIDs.first,
                  let index = scene.elements.firstIndex(where: { $0.id == id }),
                  let source = original.elements.first(where: { $0.id == id }) else { return }
            let angle = atan2(p.y - center.y, p.x - center.x) - startAngle
            if source.kind.isBoxShape {
                scene.elements[index].rotation = (source.rotation + Double(angle)).remainder(dividingBy: 2 * .pi)
            } else {
                scene.elements[index].points = points.map { Point(Self.rotated($0.cg, around: center, by: angle)) }
            }
        case .editingPoint(_, let elementID, let handle):
            guard let index = scene.elements.firstIndex(where: { $0.id == elementID }) else { return }
            var points = scene.elements[index].points
            let start = points[0]
            let end = points.last ?? start
            switch handle {
            case .start:
                points[0] = Point(p)
            case .control:
                if points.count < 3 {
                    points = [start, Point(p), end]
                } else {
                    points[1] = Point(p)
                }
            case .end:
                points[points.count - 1] = Point(p)
            }
            scene.elements[index].points = points
        case .selecting(let start, _, let additive, let initial):
            drag = .selecting(start: start, current: p, additive: additive, initial: initial)
            liveOverlayView.needsDisplay = true
            return
        case .placingText(let start, _):
            drag = .placingText(start: start, current: p)
            liveOverlayView.needsDisplay = true
            return
        case .panning(let original, let startPan, let startMouse):
            let now = convert(event.locationInWindow, from: nil)
            scene.camera.panX = Double(startPan.x + now.x - startMouse.x)
            scene.camera.panY = Double(startPan.y + now.y - startMouse.y)
            if original.camera != scene.camera { redraw() }
        case .none:
            break
        }
        redraw()
    }

    override func mouseUp(with event: NSEvent) {
        switch drag {
        case .drawing:
            commitLive()
        case .erasing(let original), .moving(let original, _, _), .resizing(let original, _, _, _, _), .rotating(let original, _, _, _):
            finishMutation(from: original)
        case .editingPoint(let original, _, _):
            finishMutation(from: original)
        case .selecting(let start, let current, let additive, let initial):
            let box = CGRect(corner: start, current)
            let isClick = max(box.width, box.height) * CGFloat(scene.camera.zoom) < 3
            let matches = isClick ? [] : scene.elements.filter { Self.intersects($0, box) }.map(\.id)
            selectedIDs = additive ? initial.union(matches) : Set(matches)
            notifySelectionChange()
        case .panning(let original, _, _):
            if tool == .hand { NSCursor.openHand.set() }
            if original.camera != scene.camera { onCommit?(scene) }
        case .placingText(let start, let current):
            drag = .none
            let width = abs(current.x - start.x)
            if width * CGFloat(scene.camera.zoom) < 8 {
                beginNewText(at: start)
            } else {
                beginNewText(at: CGPoint(x: min(start.x, current.x), y: min(start.y, current.y)),
                             box: TextBox(sizing: .fixed, width: Double(max(TextLayout.minimumWidth, width))))
            }
        case .none:
            break
        }
        drag = .none
        alignmentGuides.removeAll()
        redraw()
    }

    private func commitLive() {
        defer { live = nil }
        guard var element = live else { return }
        if element.kind == .freedraw {
            element.points = element.points.count == 1 ? [element.points[0], element.points[0]] : smoothed(element.points)
        } else if element.points.count >= 2 {
            let d = hypot(element.points[0].x - element.points[1].x, element.points[0].y - element.points[1].y)
            if d < 3 { return }
        }
        var updated = scene
        element.zIndex = (updated.elements.map(\.zIndex).max() ?? 0) + 1
        updated.elements.append(element)
        let entersPointEditing = element.kind == .line || element.kind == .arrow
        if entersPointEditing { tool = .select }
        commit(updated)
        if entersPointEditing {
            selectedIDs = [element.id]
            isEditingPoints = true
            notifySelectionChange()
        }
    }

    private func smoothed(_ points: [Point]) -> [Point] {
        guard points.count > 2 else { return points }
        var result = [points[0]]
        for index in 1 ..< points.count - 1 {
            let previous = points[index - 1]
            let current = points[index]
            let next = points[index + 1]
            result.append(Point(x: previous.x * 0.2 + current.x * 0.6 + next.x * 0.2,
                                y: previous.y * 0.2 + current.y * 0.6 + next.y * 0.2))
        }
        result.append(points[points.count - 1])
        return result
    }

    private func eraseAt(_ p: CGPoint) {
        guard let hit = pickElement(p) else { return }
        scene.elements.removeAll { $0.id == hit.id }
        selectedIDs.remove(hit.id)
        redraw()
    }

    private func commit(_ updated: CanvasScene) {
        guard updated != scene else { return }
        registerUndo(for: scene)
        scene = updated
        onCommit?(updated)
    }

    private func finishMutation(from original: CanvasScene) {
        guard original.elements != scene.elements || original.background != scene.background else { return }
        registerUndo(for: original)
        onCommit?(scene)
        notifySelectionChange()
    }

    private func registerUndo(for previous: CanvasScene) {
        canvasUndoManager.registerUndo(withTarget: self) { view in
            view.restore(previous)
        }
        canvasUndoManager.setActionName("Edit Canvas")
    }

    private func restore(_ restored: CanvasScene) {
        let current = scene
        canvasUndoManager.registerUndo(withTarget: self) { view in
            view.restore(current)
        }
        var next = restored
        next.camera = scene.camera
        scene = next
        selectedIDs = selectedIDs.intersection(restored.elements.map(\.id))
        notifySelectionChange()
        onCommit?(scene)
        redraw()
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags
        let command = flags.contains(.command)
        let shift = flags.contains(.shift)
        if command {
            if event.keyCode == 36 {
                togglePointEditing()
                return
            }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "z": shift ? redo() : undo()
            case "y": redo()
            case "d": duplicateSelection()
            case "c" where shift: super.keyDown(with: event)
            case "c": copySelection()
            case "v": pasteSelection()
            case "]": changeZOrder(forward: true)
            case "[": changeZOrder(forward: false)
            case "=", "+": apply(.zoomIn)
            case "-": apply(.zoomOut)
            case "1": apply(.zoomToFit)
            case "2": apply(.zoomToSelection)
            case "0": apply(.resetZoom)
            default: super.keyDown(with: event)
            }
            return
        }

        if event.keyCode == 36 || event.keyCode == 76, let element = selectedTextElement {
            beginEditing(element, caretAt: nil)
            return
        }
        if event.keyCode == 51 || event.keyCode == 117 {
            deleteSelection()
            return
        }
        if selectedIDs.isEmpty == false, let key = movementKey(for: event) {
            moveSelection(for: key, distance: shift ? 10 : 1)
            return
        }
        guard flags.intersection([.shift, .option, .control]).isEmpty,
              let key = event.charactersIgnoringModifiers?.lowercased() else {
            super.keyDown(with: event)
            return
        }
        if let nextTool = toolShortcuts.tool(for: key) {
            tool = nextTool
        } else {
            super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags
        guard flags.contains(.command), flags.intersection([.option, .control]).isEmpty else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "e" where !flags.contains(.shift):
            guard let onExportPNG else { break }
            endTextEditing()
            onExportPNG()
            return true
        case "c" where flags.contains(.shift):
            guard let onCopyImage else { break }
            endTextEditing()
            onCopyImage()
            return true
        case "v" where textEditor == nil && !flags.contains(.shift):
            pasteSelection()
            return true
        default:
            break
        }
        return super.performKeyEquivalent(with: event)
    }

    private func movementKey(for event: NSEvent) -> String? {
        switch event.keyCode {
        case 123: return "left"
        case 124: return "right"
        case 125: return "down"
        case 126: return "up"
        default: return nil
        }
    }

    private func deleteSelection() {
        guard !selectedIDs.isEmpty else { return }
        var updated = scene
        updated.elements.removeAll { selectedIDs.contains($0.id) }
        selectedIDs.removeAll()
        notifySelectionChange()
        commit(updated)
    }

    private func moveSelection(for key: String, distance: Double) {
        var updated = scene
        for index in updated.elements.indices where selectedIDs.contains(updated.elements[index].id) {
            for pointIndex in updated.elements[index].points.indices {
                switch key {
                case "left": updated.elements[index].points[pointIndex].x -= distance
                case "right": updated.elements[index].points[pointIndex].x += distance
                case "up": updated.elements[index].points[pointIndex].y -= distance
                case "down": updated.elements[index].points[pointIndex].y += distance
                default: break
                }
            }
        }
        commit(updated)
    }

    private func duplicateSelection() {
        let selected = scene.elements.filter { selectedIDs.contains($0.id) }
        guard !selected.isEmpty else { return }
        var updated = scene
        let nextZ = (updated.elements.map(\.zIndex).max() ?? 0) + 1
        var duplicatedIDs = Set<UUID>()
        for (offset, original) in selected.enumerated() {
            var copy = original
            copy.id = UUID()
            copy.points = original.points.map { Point(x: $0.x + 16, y: $0.y + 16) }
            copy.seed = UInt64.random(in: 1 ... .max)
            copy.zIndex = nextZ + offset
            updated.elements.append(copy)
            duplicatedIDs.insert(copy.id)
        }
        selectedIDs = duplicatedIDs
        notifySelectionChange()
        commit(updated)
    }

    private func copySelection() {
        let selected = scene.elements.filter { selectedIDs.contains($0.id) }
        guard !selected.isEmpty, let data = try? JSONEncoder().encode(selected) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(data, forType: Self.pasteboardType)
        let texts = selected
            .filter { $0.kind == .text }
            .sorted { ($0.points.first?.y ?? 0, $0.points.first?.x ?? 0) < ($1.points.first?.y ?? 0, $1.points.first?.x ?? 0) }
            .map(\.text)
        if !texts.isEmpty {
            NSPasteboard.general.setString(texts.joined(separator: "\n\n"), forType: .string)
        }
    }

    private func pasteSelection() {
        guard let data = NSPasteboard.general.data(forType: Self.pasteboardType),
              var elements = try? JSONDecoder().decode([Element].self, from: data),
              !elements.isEmpty else {
            let center = scenePoint(CGPoint(x: bounds.midX, y: bounds.midY))
            if let data = Self.imageData(from: NSPasteboard.general) {
                insertImage(data, at: center)
            } else if let text = NSPasteboard.general.string(forType: .string) {
                insertText(text, centeredAt: center)
            }
            return
        }
        var updated = scene
        let nextZ = (updated.elements.map(\.zIndex).max() ?? 0) + 1
        let translation = pasteTranslation(for: elements)
        var pastedIDs = Set<UUID>()
        for index in elements.indices {
            elements[index].id = UUID()
            elements[index].points = elements[index].points.map {
                Point(x: $0.x + translation.x, y: $0.y + translation.y)
            }
            elements[index].zIndex = nextZ + index
            updated.elements.append(elements[index])
            pastedIDs.insert(elements[index].id)
        }
        selectedIDs = pastedIDs
        notifySelectionChange()
        commit(updated)
    }

    private func pasteTranslation(for elements: [Element]) -> CGPoint {
        let changeCount = NSPasteboard.general.changeCount
        pasteCount = changeCount == pasteChangeCount ? pasteCount + 1 : 1
        pasteChangeCount = changeCount
        let cascade = CGFloat(16 * pasteCount)
        let viewport = visibleSceneRect
        guard let box = elements.compactMap(Self.bounds(of:)).reduce(into: CGRect?.none, { result, box in
            result = result?.union(box) ?? box
        }), !viewport.intersects(box.offsetBy(dx: cascade, dy: cascade)) else {
            return CGPoint(x: cascade, y: cascade)
        }
        return CGPoint(x: viewport.midX - box.midX + cascade - 16, y: viewport.midY - box.midY + cascade - 16)
    }

    private func insertImage(_ data: Data, at center: CGPoint) {
        guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else { return }
        let maxDimension: CGFloat = 520
        let scale = min(1, maxDimension / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let origin = CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2)
        var element = Element(kind: .image,
                               points: [Point(origin), Point(x: origin.x + size.width, y: origin.y + size.height)],
                               style: style)
        element.imageData = data
        element.zIndex = (scene.elements.map(\.zIndex).max() ?? 0) + 1
        var updated = scene
        updated.elements.append(element)
        selectedIDs = [element.id]
        notifySelectionChange()
        commit(updated)
    }

    private func insertText(_ text: String, centeredAt center: CGPoint) {
        let value = Self.trimmingTrailingWhitespace(text)
        guard !value.isEmpty else { return }
        let zoom = CGFloat(scene.camera.zoom)
        let width = max(160, min(560, bounds.width / zoom - 96 / zoom))
        var element = Element(kind: .text, points: [Point(center)], style: style, text: value)
        element.textBox = TextBox(sizing: .auto, width: Double(width))
        let frame = TextLayout.frame(for: element)
        element.points = [Point(x: center.x - frame.width / 2, y: center.y - frame.height / 2)]
        element.zIndex = (scene.elements.map(\.zIndex).max() ?? 0) + 1
        var updated = scene
        updated.elements.append(element)
        selectedIDs = [element.id]
        notifySelectionChange()
        commit(updated)
    }

    private static func imageData(from pasteboard: NSPasteboard) -> Data? {
        for type in [NSPasteboard.PasteboardType.png, .tiff] {
            if let data = pasteboard.data(forType: type), let normalized = normalizedImageData(data) {
                return normalized
            }
        }

        if let images = pasteboard.readObjects(forClasses: [NSImage.self], options: nil),
           let image = images.first as? NSImage,
           let data = normalizedImageData(image) {
            return data
        }

        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [NSURL] {
            for url in urls where url.isFileURL {
                guard let data = try? Data(contentsOf: url as URL),
                      let normalized = normalizedImageData(data) else { continue }
                return normalized
            }
        }
        return nil
    }

    private static func normalizedImageData(_ data: Data) -> Data? {
        guard let image = NSImage(data: data) else { return nil }
        return normalizedImageData(image)
    }

    private static func normalizedImageData(_ image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation,
              let representation = NSBitmapImageRep(data: tiff) else { return nil }
        return representation.representation(using: .png, properties: [:])
    }

    private static func containsImage(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.canReadItem(withDataConformingToTypes: [UTType.image.identifier]) ||
            pasteboard.canReadObject(forClasses: [NSURL.self],
                                     options: [.urlReadingFileURLsOnly: true,
                                               .urlReadingContentsConformToTypes: [UTType.image.identifier]])
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.containsImage(sender.draggingPasteboard) ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingEntered(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let data = Self.imageData(from: sender.draggingPasteboard) else { return false }
        let local = convert(sender.draggingLocation, from: nil)
        insertImage(data, at: scenePoint(local))
        return true
    }

    private func changeZOrder(forward: Bool) {
        guard !selectedIDs.isEmpty else { return }
        var updated = scene
        let maximum = updated.elements.map(\.zIndex).max() ?? 0
        let minimum = updated.elements.map(\.zIndex).min() ?? 0
        for index in updated.elements.indices where selectedIDs.contains(updated.elements[index].id) {
            updated.elements[index].zIndex = forward ? maximum + index + 1 : minimum - index - 1
        }
        commit(updated)
    }

    private func reorderSelection(toFront: Bool) {
        guard !selectedIDs.isEmpty else { return }
        var updated = scene
        let ordered = updated.elements.sorted { $0.zIndex < $1.zIndex }
        let selected = ordered.filter { selectedIDs.contains($0.id) }
        let remaining = ordered.filter { !selectedIDs.contains($0.id) }
        let reordered = toFront ? remaining + selected : selected + remaining
        for (zIndex, element) in reordered.enumerated() {
            guard let index = updated.elements.firstIndex(where: { $0.id == element.id }) else { continue }
            updated.elements[index].zIndex = zIndex
        }
        commit(updated)
    }

    private func undo() {
        guard canvasUndoManager.canUndo else { return }
        canvasUndoManager.undo()
    }

    private func redo() {
        guard canvasUndoManager.canRedo else { return }
        canvasUndoManager.redo()
    }

    override func scrollWheel(with event: NSEvent) {
        stopCameraAnimation()
        scene.camera.panX += Double(event.scrollingDeltaX)
        scene.camera.panY += Double(event.scrollingDeltaY)
        redraw()
        onCommit?(scene)
    }

    override func magnify(with event: NSEvent) {
        stopCameraAnimation()
        let anchor = convert(event.locationInWindow, from: nil)
        let sceneAnchor = scenePoint(event)
        let zoom = max(0.2, min(6, scene.camera.zoom * (1 + Double(event.magnification))))
        scene.camera.zoom = zoom
        let adjustedAnchor = viewPoint(sceneAnchor)
        scene.camera.panX += Double(anchor.x - adjustedAnchor.x)
        scene.camera.panY += Double(anchor.y - adjustedAnchor.y)
        redraw()
        onCommit?(scene)
    }

    private func apply(_ command: CanvasCommand) {
        switch command {
        case .zoomIn: zoom(by: 1.2)
        case .zoomOut: zoom(by: 1 / 1.2)
        case .resetZoom: animateCamera(to: Camera())
        case .zoomToFit: zoomToFit(selectionBounds ?? contentBounds)
        case .zoomToSelection: zoomToFit(selectionBounds)
        case .updateSelectionStyle(let edit):
            guard !selectedIDs.isEmpty else { break }
            var updated = scene
            for index in updated.elements.indices where selectedIDs.contains(updated.elements[index].id) {
                updated.elements[index].style.apply(edit)
            }
            commit(updated)
            if let editingID = textSession?.elementID,
               let element = scene.elements.first(where: { $0.id == editingID }) {
                textSession?.style = element.style
                applyTextEditorStyle()
            }
            notifySelectionChange()
        case .setBackground(let color):
            var updated = scene
            updated.background = color
            commit(updated)
        case .updateSelectedImageShadow(let shadow):
            guard !selectedIDs.isEmpty else { break }
            var updated = scene
            for index in updated.elements.indices where selectedIDs.contains(updated.elements[index].id) {
                guard updated.elements[index].kind == .image else { continue }
                updated.elements[index].imageShadow = shadow
            }
            commit(updated)
            notifySelectionChange()
        case .updateSelectedCurve(let curve):
            guard !selectedIDs.isEmpty else { break }
            var updated = scene
            for index in updated.elements.indices where selectedIDs.contains(updated.elements[index].id) {
                guard updated.elements[index].kind == .line || updated.elements[index].kind == .arrow,
                      updated.elements[index].points.count >= 2 else { continue }
                let start = updated.elements[index].points[0].cg
                let end = updated.elements[index].points.last?.cg ?? start
                let clamped = max(-1, min(1, curve))
                if abs(clamped) < 0.001 {
                    updated.elements[index].points = [updated.elements[index].points[0],
                                                       updated.elements[index].points.last ?? updated.elements[index].points[0]]
                } else {
                    let dx = end.x - start.x
                    let dy = end.y - start.y
                    let length = max(1, hypot(dx, dy))
                    let midpoint = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
                    let offset = clamped * length * 0.5
                    let control = CGPoint(x: midpoint.x - dy / length * offset,
                                          y: midpoint.y + dx / length * offset)
                    updated.elements[index].points = [updated.elements[index].points[0],
                                                       Point(control),
                                                       updated.elements[index].points.last ?? updated.elements[index].points[0]]
                }
            }
            commit(updated)
            notifySelectionChange()
        case .togglePointEditing:
            togglePointEditing()
        case .bringSelectionToFront:
            reorderSelection(toFront: true)
        case .sendSelectionToBack:
            reorderSelection(toFront: false)
        }
        onCommandHandled?()
    }

    private var contentBounds: CGRect? {
        scene.elements.compactMap(Self.bounds(of:)).reduce(into: nil) { result, box in
            result = result?.union(box) ?? box
        }?.insetBy(dx: -6, dy: -6)
    }

    private func zoom(by factor: CGFloat) {
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let base = cameraAnimation?.to ?? scene.camera
        let before = CGPoint(x: (center.x - CGFloat(base.panX)) / CGFloat(base.zoom),
                             y: (center.y - CGFloat(base.panY)) / CGFloat(base.zoom))
        var target = base
        target.zoom = max(0.2, min(6, target.zoom * Double(factor)))
        let after = CGPoint(x: before.x * CGFloat(target.zoom) + CGFloat(target.panX),
                            y: before.y * CGFloat(target.zoom) + CGFloat(target.panY))
        target.panX += Double(center.x - after.x)
        target.panY += Double(center.y - after.y)
        animateCamera(to: target)
    }

    private func zoomToFit(_ box: CGRect?) {
        guard let box, box.width > 0, box.height > 0 else { return }
        let padding: CGFloat = 80
        let scale = min((bounds.width - padding * 2) / box.width,
                        (bounds.height - padding * 2) / box.height)
        let zoom = max(0.2, min(6, Double(scale)))
        animateCamera(to: Camera(panX: Double(bounds.midX - box.midX * CGFloat(zoom)),
                                 panY: Double(bounds.midY - box.midY * CGFloat(zoom)),
                                 zoom: zoom))
    }

    private func animateCamera(to target: Camera) {
        stopCameraAnimation()
        guard scene.camera != target else { return }
        cameraAnimation = CameraAnimation(from: scene.camera,
                                          to: target,
                                          start: ProcessInfo.processInfo.systemUptime,
                                          duration: 0.28)
        cameraTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.stepCameraAnimation()
            }
        }
        stepCameraAnimation()
    }

    private func stepCameraAnimation() {
        guard let animation = cameraAnimation else {
            stopCameraAnimation()
            return
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - animation.start
        let time = min(1, max(0, elapsed / animation.duration))
        let progress = 1 - exp(-12 * time) * (1 + 12 * time)
        scene.camera = Camera(
            panX: animation.from.panX + (animation.to.panX - animation.from.panX) * progress,
            panY: animation.from.panY + (animation.to.panY - animation.from.panY) * progress,
            zoom: animation.from.zoom + (animation.to.zoom - animation.from.zoom) * progress
        )
        redraw()
        if time >= 1 {
            scene.camera = animation.to
            stopCameraAnimation()
            redraw()
            onCommit?(scene)
        }
    }

    private func stopCameraAnimation(committingProgress: Bool = false) {
        let wasAnimating = cameraAnimation != nil
        cameraTimer?.invalidate()
        cameraTimer = nil
        cameraAnimation = nil
        if committingProgress, wasAnimating { onCommit?(scene) }
    }

    private func selectionHandle(at p: CGPoint) -> SelectionHandle? {
        guard showsSelectionBox,
              let frame = selectionFrame,
              let element = scene.elements.first(where: { selectedIDs.contains($0.id) }) else { return nil }
        let local = Self.localPoint(p, in: element)
        let tolerance = 10 / CGFloat(scene.camera.zoom)
        return selectionHandles.first { distance(local, to: handlePoint($0, in: frame.box)) <= tolerance }
    }

    private func controlPoint(for element: Element) -> CGPoint {
        guard element.points.count >= 3 else {
            let start = element.points[0].cg
            let end = element.points.last?.cg ?? start
            return CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        }
        return element.points[1].cg
    }

    private func pointHandle(at p: CGPoint) -> PointHandle? {
        guard let element = editableElement else { return nil }
        let tolerance = 12 / CGFloat(scene.camera.zoom)
        let candidates: [(PointHandle, CGPoint)] = [
            (.start, element.points[0].cg),
            (.control, controlPoint(for: element)),
            (.end, element.points.last?.cg ?? element.points[0].cg),
        ]
        return candidates.first { distance(p, to: $0.1) <= tolerance }?.0
    }

    private func togglePointEditing() {
        guard editableElement != nil else { return }
        isEditingPoints.toggle()
        redraw()
    }

    private func resizeBounds(_ original: CGRect, handle: SelectionHandle, pointer: CGPoint, preserveAspect: Bool) -> CGRect {
        let opposite: CGPoint
        switch handle {
        case .topLeft: opposite = CGPoint(x: original.maxX, y: original.maxY)
        case .top: opposite = CGPoint(x: original.midX, y: original.maxY)
        case .topRight: opposite = CGPoint(x: original.minX, y: original.maxY)
        case .right: opposite = CGPoint(x: original.minX, y: original.midY)
        case .bottomRight: opposite = CGPoint(x: original.minX, y: original.minY)
        case .bottom: opposite = CGPoint(x: original.midX, y: original.minY)
        case .bottomLeft: opposite = CGPoint(x: original.maxX, y: original.minY)
        case .left: opposite = CGPoint(x: original.maxX, y: original.midY)
        case .rotate: return original
        }

        var point = pointer
        if preserveAspect, [.topLeft, .topRight, .bottomRight, .bottomLeft].contains(handle) {
            let ratio = max(original.width, 1) / max(original.height, 1)
            var width = abs(point.x - opposite.x)
            var height = abs(point.y - opposite.y)
            if width / max(height, 1) > ratio { height = width / ratio } else { width = height * ratio }
            point.x = opposite.x + (point.x >= opposite.x ? width : -width)
            point.y = opposite.y + (point.y >= opposite.y ? height : -height)
        }
        switch handle {
        case .top, .bottom:
            return CGRect(x: original.minX, y: min(point.y, opposite.y), width: original.width, height: max(abs(point.y - opposite.y), 1))
        case .left, .right:
            return CGRect(x: min(point.x, opposite.x), y: original.minY, width: max(abs(point.x - opposite.x), 1), height: original.height)
        default:
            return CGRect(corner: point, opposite)
        }
    }

    private func resizedPoints(_ points: [Point],
                               from original: CGRect,
                               handle: SelectionHandle,
                               pointer: CGPoint,
                               preserveAspect: Bool) -> [Point] {
        let anchor = handlePoint(opposite(of: handle), in: original)
        let grabbed = handlePoint(handle, in: original)
        let movesX = handle != .top && handle != .bottom
        let movesY = handle != .left && handle != .right
        let flatX = original.width < 1
        let flatY = original.height < 1
        var scaleX: CGFloat = movesX && !flatX ? (pointer.x - anchor.x) / (grabbed.x - anchor.x) : 1
        var scaleY: CGFloat = movesY && !flatY ? (pointer.y - anchor.y) / (grabbed.y - anchor.y) : 1
        if preserveAspect, movesX, movesY, !flatX, !flatY {
            let scale = max(abs(scaleX), abs(scaleY))
            scaleX = scaleX < 0 ? -scale : scale
            scaleY = scaleY < 0 ? -scale : scale
        }
        let lastIndex = CGFloat(max(points.count - 1, 1))
        func spread(_ offset: CGFloat, extent: CGFloat, anchoredAtMax: Bool, index: Int) -> CGFloat {
            guard extent >= 1 else { return CGFloat(index) / lastIndex }
            let fraction = offset / extent
            return anchoredAtMax ? 1 - fraction : fraction
        }
        return points.enumerated().map { index, point in
            let x = movesX && flatX
                ? anchor.x + (pointer.x - anchor.x) * spread(point.y - original.minY,
                                                             extent: original.height,
                                                             anchoredAtMax: anchor.y > original.midY,
                                                             index: index)
                : anchor.x + (point.x - anchor.x) * scaleX
            let y = movesY && flatY
                ? anchor.y + (pointer.y - anchor.y) * spread(point.x - original.minX,
                                                             extent: original.width,
                                                             anchoredAtMax: anchor.x > original.midX,
                                                             index: index)
                : anchor.y + (point.y - anchor.y) * scaleY
            return Point(x: x, y: y)
        }
    }

    private func opposite(of handle: SelectionHandle) -> SelectionHandle {
        switch handle {
        case .topLeft: .bottomRight
        case .top: .bottom
        case .topRight: .bottomLeft
        case .right: .left
        case .bottomRight: .topLeft
        case .bottom: .top
        case .bottomLeft: .topRight
        case .left: .right
        case .rotate: .rotate
        }
    }

    private func recentered(_ points: [Point], rotatedBy angle: CGFloat, around center: CGPoint) -> [Point] {
        guard angle != 0, let first = points.first, let last = points.last else { return points }
        let box = CGRect(corner: first.cg, last.cg)
        let localCenter = CGPoint(x: box.midX, y: box.midY)
        let sceneCenter = Self.rotated(localCenter, around: center, by: angle)
        return points.map {
            Point(x: $0.x + sceneCenter.x - localCenter.x, y: $0.y + sceneCenter.y - localCenter.y)
        }
    }

    nonisolated private static func rotated(_ point: CGPoint, around center: CGPoint, by angle: CGFloat) -> CGPoint {
        let x = point.x - center.x
        let y = point.y - center.y
        return CGPoint(x: center.x + x * cos(angle) - y * sin(angle),
                       y: center.y + x * sin(angle) + y * cos(angle))
    }

    private func beginNewText(at click: CGPoint, box: TextBox? = nil) {
        endTextEditing()
        let anchor = box == nil
            ? CGPoint(x: click.x, y: click.y - TextLayout.lineHeight(for: style) / 2)
            : click
        let resolved = box ?? TextBox(sizing: .auto, width: Double(wrapWidthToVisibleEdge(from: anchor.x)))
        selectedIDs.removeAll()
        notifySelectionChange()
        beginTextEditing(TextSession(elementID: nil, anchor: anchor, box: resolved, style: style),
                         text: "",
                         caret: nil)
    }

    private func beginEditing(_ element: Element, caretAt point: CGPoint?) {
        endTextEditing()
        guard let anchor = element.points.first?.cg else { return }
        selectedIDs = [element.id]
        notifySelectionChange()
        beginTextEditing(TextSession(elementID: element.id,
                                     anchor: anchor,
                                     box: element.textBox ?? upgradedTextBox(for: element),
                                     style: element.style),
                         text: element.text,
                         caret: point)
    }

    private func upgradedTextBox(for element: Element) -> TextBox {
        guard element.style.textAlignment == .leading, let anchor = element.points.first else {
            let width = TextLayout.containerWidth(for: element.text, style: element.style, box: nil)
            return TextBox(sizing: .fixed, width: Double(width))
        }
        return TextBox(sizing: .auto, width: Double(wrapWidthToVisibleEdge(from: CGFloat(anchor.x))))
    }

    private func wrapWidthToVisibleEdge(from x: CGFloat) -> CGFloat {
        let visibleRight = scenePoint(CGPoint(x: bounds.maxX, y: bounds.minY)).x
        return max(160, visibleRight - x - 24 / CGFloat(scene.camera.zoom))
    }

    private func beginTextEditing(_ session: TextSession, text: String, caret: CGPoint?) {
        let editor = CanvasTextView()
        editor.string = text
        editor.onCommit = { [weak self] in self?.endTextEditing() }
        editor.onTextChange = { [weak self] in self?.layoutTextEditor() }
        editor.onResign = { [weak self] in self?.endTextEditing(restoringFocus: false) }
        textSession = session
        textEditor = editor
        textLayer.addSubview(editor)
        applyTextEditorStyle()
        window?.makeFirstResponder(editor)
        let length = (editor.string as NSString).length
        if let caret {
            let local = CGPoint(x: caret.x - session.anchor.x, y: caret.y - session.anchor.y)
            let index = min(editor.characterIndexForInsertion(at: local), length)
            editor.setSelectedRange(NSRange(location: index, length: 0))
        } else {
            editor.setSelectedRange(NSRange(location: length, length: 0))
        }
        redraw()
    }

    private func applyTextEditorStyle() {
        guard let editor = textEditor, let session = textSession else { return }
        let attributes = TextLayout.attributes(for: session.style)
        editor.typingAttributes = attributes
        editor.defaultParagraphStyle = attributes[.paragraphStyle] as? NSParagraphStyle
        if let storage = editor.textStorage {
            storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        }
        let ink = attributes[.foregroundColor] as? NSColor
        editor.insertionPointColor = (ink?.alphaComponent ?? 0) > 0.2 ? ink ?? .controlAccentColor : .controlAccentColor
        layoutTextEditor()
    }

    private func layoutTextEditor() {
        guard let editor = textEditor, let session = textSession,
              let container = editor.textContainer, let layoutManager = editor.layoutManager else { return }
        let zoom = CGFloat(scene.camera.zoom)
        textLayer.frame = bounds
        textLayer.bounds = CGRect(origin: scenePoint(.zero),
                                  size: CGSize(width: bounds.width / zoom, height: bounds.height / zoom))
        let width = TextLayout.containerWidth(for: editor.string, style: session.style, box: session.box)
        let layoutWidth = session.box.sizing == .auto && session.style.textAlignment == .leading
            ? max(width, CGFloat(session.box.width))
            : width
        if container.size.width != layoutWidth {
            container.size = NSSize(width: layoutWidth, height: .greatestFiniteMagnitude)
        }
        let used = TextLayout.usedSize(of: layoutManager, in: container)
        editor.frame = CGRect(x: session.anchor.x,
                              y: session.anchor.y,
                              width: width + 2 / zoom,
                              height: max(used.height, TextLayout.lineHeight(for: session.style)))
        liveOverlayView.needsDisplay = true
    }

    private func endTextEditing(restoringFocus: Bool = true) {
        guard let editor = textEditor, let session = textSession else { return }
        textEditor = nil
        textSession = nil
        editor.onCommit = nil
        editor.onTextChange = nil
        editor.onResign = nil
        if restoringFocus {
            if window?.firstResponder === editor { window?.makeFirstResponder(self) }
            editor.removeFromSuperview()
        } else {
            // Still resigning first responder; removing the view now would re-enter makeFirstResponder.
            editor.isHidden = true
            Task { @MainActor in editor.removeFromSuperview() }
        }

        let text = Self.trimmingTrailingWhitespace(editor.string)
        var updated = scene
        var committedID: UUID?
        if let id = session.elementID, let index = updated.elements.firstIndex(where: { $0.id == id }) {
            if text.isEmpty {
                updated.elements.remove(at: index)
            } else {
                updated.elements[index].text = text
                updated.elements[index].textBox = session.box
                updated.elements[index].style = session.style
                committedID = id
            }
        } else if !text.isEmpty {
            var element = Element(kind: .text, points: [Point(session.anchor)], style: session.style, text: text)
            element.textBox = session.box
            element.zIndex = (updated.elements.map(\.zIndex).max() ?? 0) + 1
            updated.elements.append(element)
            committedID = element.id
        }
        selectedIDs = committedID.map { [$0] } ?? []
        commit(updated)
        notifySelectionChange()
        if tool == .text { tool = .select }
        redraw()
    }

    private static func trimmingTrailingWhitespace(_ text: String) -> String {
        var value = text
        while let last = value.last, last.isWhitespace { value.removeLast() }
        return value
    }

    private func resizedText(_ source: Element,
                             handle: SelectionHandle,
                             from original: CGRect,
                             pointer: CGPoint) -> Element {
        var element = source
        switch handle {
        case .left, .right:
            let target = resizeBounds(original, handle: handle, pointer: pointer, preserveAspect: false)
            let width = max(TextLayout.minimumWidth, target.width)
            let x = handle == .left ? original.maxX - width : original.minX
            element.points = [Point(x: x, y: original.minY)]
            element.textBox = TextBox(sizing: .fixed, width: Double(width))
        default:
            let target = resizeBounds(original, handle: handle, pointer: pointer, preserveAspect: true)
            let requested = CGFloat(source.style.fontSize) * target.width / max(original.width, 1)
            let fontSize = min(max(requested, 8), 200)
            let scale = fontSize / CGFloat(source.style.fontSize)
            let box = source.textBox ?? TextBox(sizing: .fixed, width: Double(original.width))
            element.style.fontSize = Double(fontSize)
            element.textBox = TextBox(sizing: box.sizing, width: (box.width * Double(scale)).rounded(.up))
            let size = CGSize(width: original.width * scale, height: original.height * scale)
            let x = handle == .topLeft || handle == .bottomLeft ? original.maxX - size.width : original.minX
            let y = handle == .topLeft || handle == .topRight ? original.maxY - size.height : original.minY
            element.points = [Point(x: x, y: y)]
        }
        return element
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds,
                                       options: [.activeInKeyWindow, .inVisibleRect, .cursorUpdate],
                                       owner: self,
                                       userInfo: nil))
    }

    override func cursorUpdate(with event: NSEvent) {
        if tool == .hand {
            NSCursor.openHand.set()
        } else {
            super.cursorUpdate(with: event)
        }
    }

    private func pickElement(_ p: CGPoint) -> Element? {
        let zoom = CGFloat(scene.camera.zoom)
        return scene.elements.sorted(by: { $0.zIndex > $1.zIndex }).first(where: { Self.hits($0, p, zoom: zoom) })
    }

    nonisolated static func hits(_ element: Element, _ p: CGPoint, zoom: CGFloat = 1) -> Bool {
        let points = element.points.map(\.cg)
        guard !points.isEmpty, let box = localBounds(of: element) else { return false }
        let tolerance = max(8, CGFloat(element.style.strokeWidth) * zoom + 6) / zoom
        let local = localPoint(p, in: element)
        switch element.kind {
        case .rectangle, .text, .image:
            return box.insetBy(dx: -tolerance, dy: -tolerance).contains(local)
        case .ellipse:
            let outer = box.insetBy(dx: -tolerance, dy: -tolerance)
            let dx = (local.x - outer.midX) / (outer.width / 2)
            let dy = (local.y - outer.midY) / (outer.height / 2)
            return dx * dx + dy * dy <= 1
        case .diamond:
            let a = box.width / 2, b = box.height / 2
            guard a > 0, b > 0 else { return box.insetBy(dx: -tolerance, dy: -tolerance).contains(local) }
            return abs(local.x - box.midX) / a + abs(local.y - box.midY) / b <= 1 + tolerance * hypot(a, b) / (a * b)
        case .line, .arrow:
            guard points.count >= 2 else { return false }
            if points.count >= 3 {
                return quadraticDistance(p, start: points[0], control: points[1], end: points[2]) <= tolerance
            }
            return segmentDistance(p, segment: points[0], points[points.count - 1]) <= tolerance
        case .freedraw:
            return (0 ..< max(0, points.count - 1)).contains { index in
                segmentDistance(p, segment: points[index], points[index + 1]) <= tolerance
            }
        }
    }

    nonisolated static func bounds(of element: Element) -> CGRect? {
        guard let box = localBounds(of: element) else { return nil }
        let angle = rotation(of: element)
        guard angle != 0 else { return box }
        let center = CGPoint(x: box.midX, y: box.midY)
        return [box.topLeft, box.topRight, box.bottomRight, box.bottomLeft]
            .map { CGRect(origin: rotated($0, around: center, by: angle), size: .zero) }
            .reduce(CGRect.null) { $0.union($1) }
    }

    nonisolated private static func localBounds(of element: Element) -> CGRect? {
        let points = element.points.map(\.cg)
        guard let first = points.first else { return nil }
        if element.kind == .text {
            return TextLayout.frame(for: element)
        }
        if element.kind == .line || element.kind == .arrow, points.count >= 3 {
            return quadraticBounds(start: points[0], control: points[1], end: points[2])
        }
        return points.dropFirst().reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
    }

    nonisolated private static func rotation(of element: Element) -> CGFloat {
        element.kind.isBoxShape ? CGFloat(element.rotation) : 0
    }

    nonisolated private static func localPoint(_ p: CGPoint, in element: Element) -> CGPoint {
        let angle = rotation(of: element)
        guard angle != 0, let box = localBounds(of: element) else { return p }
        return rotated(p, around: CGPoint(x: box.midX, y: box.midY), by: -angle)
    }

    nonisolated private static func intersects(_ element: Element, _ box: CGRect) -> Bool {
        let points = element.points.map(\.cg)
        let path: [CGPoint]
        switch element.kind {
        case .line, .arrow:
            guard points.count >= 2 else { return false }
            path = points.count >= 3
                ? (0 ... 24).map { quadraticPoint(start: points[0], control: points[1], end: points[2], at: CGFloat($0) / 24) }
                : [points[0], points[points.count - 1]]
        case .freedraw:
            path = points
        case .rectangle, .ellipse, .diamond, .text, .image:
            guard let bounds = bounds(of: element) else { return false }
            return box.intersects(bounds) || box.contains(bounds)
        }
        if path.contains(where: { box.contains($0) }) { return true }
        let edges = [(box.topLeft, box.topRight), (box.topRight, box.bottomRight),
                     (box.bottomRight, box.bottomLeft), (box.bottomLeft, box.topLeft)]
        return zip(path, path.dropFirst()).contains { start, end in
            edges.contains { segmentsCross(start, end, $0.0, $0.1) }
        }
    }

    nonisolated private static func segmentsCross(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> Bool {
        func side(_ p: CGPoint, _ q: CGPoint, _ r: CGPoint) -> CGFloat {
            (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)
        }
        return side(a, b, c) * side(a, b, d) < 0 && side(c, d, a) * side(c, d, b) < 0
    }

    private func distance(_ p: CGPoint, to other: CGPoint) -> CGFloat {
        hypot(p.x - other.x, p.y - other.y)
    }

    nonisolated private static func segmentDistance(_ p: CGPoint, segment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    nonisolated private static func quadraticDistance(_ p: CGPoint,
                                                      start a: CGPoint,
                                                      control c: CGPoint,
                                                      end b: CGPoint) -> CGFloat {
        var previous = a
        var closest = CGFloat.greatestFiniteMagnitude
        for step in 1 ... 24 {
            let point = quadraticPoint(start: a, control: c, end: b, at: CGFloat(step) / 24)
            closest = min(closest, segmentDistance(p, segment: previous, point))
            previous = point
        }
        return closest
    }

    nonisolated private static func quadraticPoint(start a: CGPoint,
                                                   control c: CGPoint,
                                                   end b: CGPoint,
                                                   at t: CGFloat) -> CGPoint {
        let inverse = 1 - t
        return CGPoint(x: inverse * inverse * a.x + 2 * inverse * t * c.x + t * t * b.x,
                       y: inverse * inverse * a.y + 2 * inverse * t * c.y + t * t * b.y)
    }

    nonisolated private static func quadraticBounds(start a: CGPoint, control c: CGPoint, end b: CGPoint) -> CGRect {
        [extremum(a.x, c.x, b.x), extremum(a.y, c.y, b.y)]
            .compactMap { $0 }
            .map { quadraticPoint(start: a, control: c, end: b, at: $0) }
            .reduce(CGRect(corner: a, b)) { $0.union(CGRect(origin: $1, size: .zero)) }
    }

    nonisolated private static func extremum(_ start: CGFloat, _ control: CGFloat, _ end: CGFloat) -> CGFloat? {
        let denominator = start - 2 * control + end
        guard abs(denominator) > 0.0001 else { return nil }
        let t = (start - control) / denominator
        return t > 0 && t < 1 ? t : nil
    }

    private static func curveValue(for element: Element) -> Double {
        guard element.points.count >= 3 else { return 0 }
        let start = element.points[0].cg
        let control = element.points[1].cg
        let end = element.points[2].cg
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = max(1, hypot(dx, dy))
        let midpoint = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        let offset = (control.x - midpoint.x) * (-dy / length) + (control.y - midpoint.y) * (dx / length)
        return max(-1, min(1, offset / (length * 0.5)))
    }
}

private final class CanvasCommittedSceneView: NSView {
    weak var owner: CanvasNSView?

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        owner?.drawCommittedScene(in: ctx)
    }
}

private final class CanvasLiveOverlayView: NSView {
    weak var owner: CanvasNSView?

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        owner?.drawLiveOverlay(in: ctx)
    }
}
