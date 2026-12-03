import XCTest
import AppKit
import CoreGraphics
import ServiceManagement
import SwiftUI
@testable import Quikanva

@MainActor
final class CanvasTests: XCTestCase {
    func testTransparentExportHasClearPaddingAndVisibleContent() throws {
        let scene = CanvasScene(elements: [Element(kind: .rectangle,
                                                    points: [Point(x: 0, y: 0), Point(x: 100, y: 80)])],
                                background: .beige)
        let transparent = try XCTUnwrap(Exporter.bitmap(for: scene, scale: 1, background: false))
        let opaque = try XCTUnwrap(Exporter.bitmap(for: scene, scale: 1, background: true))
        XCTAssertEqual(try XCTUnwrap(transparent.colorAt(x: 0, y: 0)).alphaComponent, 0)
        XCTAssertEqual(try XCTUnwrap(opaque.colorAt(x: 0, y: 0)).alphaComponent, 1)
        let image = try XCTUnwrap(Exporter.data(for: scene, format: .png, background: false))
        let decoded = try XCTUnwrap(NSBitmapImageRep(data: image))
        XCTAssertEqual(try XCTUnwrap(decoded.colorAt(x: 0, y: 0)).alphaComponent, 0)
        XCTAssertTrue((0 ..< decoded.pixelsWide).contains { x in
            (0 ..< decoded.pixelsHigh).contains { y in (decoded.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0 }
        })
    }

    func testExportShortcutsWorkBeforeOpeningTheShareMenu() {
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(for: view)
        defer { window.orderOut(nil) }
        var exports = 0
        var copies = 0
        view.onExportPNG = { exports += 1 }
        view.onCopyImage = { copies += 1 }

        XCTAssertTrue(view.performKeyEquivalent(with: keyEvent(for: window, modifiers: .command,
                                                               characters: "e", keyCode: 14)))
        XCTAssertTrue(view.performKeyEquivalent(with: keyEvent(for: window, modifiers: [.command, .shift],
                                                               characters: "C", keyCode: 8)))
        XCTAssertFalse(view.performKeyEquivalent(with: keyEvent(for: window, modifiers: [.command, .option],
                                                                characters: "e", keyCode: 14)))
        XCTAssertEqual(exports, 1)
        XCTAssertEqual(copies, 1)
    }

    func testHandDrawnEllipseIsDeterministicAndStaysNearItsBounds() {
        let rect = CGRect(x: 20, y: 30, width: 180, height: 90)
        for seed: UInt64 in [1, 42, 600] {
            let first = CGMutablePath()
            var firstRNG = SketchRNG(seed: seed)
            Sketch.roughEllipse(in: rect, roughness: 1.2, rng: &firstRNG, into: first)
            let second = CGMutablePath()
            var secondRNG = SketchRNG(seed: seed)
            Sketch.roughEllipse(in: rect, roughness: 1.2, rng: &secondRNG, into: second)

            XCTAssertEqual(pathSignature(first), pathSignature(second))
            XCTAssertTrue(rect.insetBy(dx: -6, dy: -6).contains(first.boundingBoxOfPath))
            XCTAssertGreaterThan(first.boundingBoxOfPath.width, rect.width - 6)
            XCTAssertGreaterThan(first.boundingBoxOfPath.height, rect.height - 6)
        }
    }

    func testLiveStrokeDoesNotInvalidateCommittedDrawing() throws {
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(for: view)
        defer { window.orderOut(nil) }
        window.makeKeyAndOrderFront(nil)
        view.layoutSubtreeIfNeeded()
        view.scene = CanvasScene(elements: [Element(kind: .rectangle,
                                                    points: [Point(x: 20, y: 20), Point(x: 100, y: 100)])])
        let committedDrawing = try XCTUnwrap(view.subviews.first)
        view.mouseDown(with: mouseEvent(.leftMouseDown, at: CGPoint(x: 150, y: 150), window: window))
        view.displayIfNeeded()
        view.needsDisplay = false
        view.subviews.forEach { $0.needsDisplay = false }

        view.mouseDragged(with: mouseEvent(.leftMouseDragged, at: CGPoint(x: 200, y: 180), window: window))

        XCTAssertFalse(committedDrawing.needsDisplay, "Live ink must reuse the committed drawing")
        view.mouseUp(with: mouseEvent(.leftMouseUp, at: CGPoint(x: 200, y: 180), window: window))
        XCTAssertEqual(view.scene.elements.count, 2)
    }

    func testSceneCodableRoundTrip() throws {
        var image = Element(kind: .image,
                            points: [Point(x: 10, y: 20), Point(x: 210, y: 160)])
        image.imageData = Data([0, 1, 2, 3])
        let scene = CanvasScene(elements: [image], camera: Camera(panX: 12, panY: -8, zoom: 1.5), background: .beige)

        let decoded = try JSONDecoder().decode(CanvasScene.self, from: JSONEncoder().encode(scene))

        XCTAssertEqual(decoded, scene)
    }

    func testElementStyleRoundTripKeepsPresentationSettings() throws {
        var style = ElementStyle()
        style.drawingStyle = .handDrawn
        style.strokeStyle = .dotted
        style.arrowheadStyle = .bar
        style.arrowheadPlacement = .both
        style.fontFamily = "Menlo"
        style.fontWeight = .semibold
        style.textAlignment = .center
        style.textDecoration = .underline

        let decoded = try JSONDecoder().decode(ElementStyle.self,
                                                from: JSONEncoder().encode(style))

        XCTAssertEqual(decoded, style)
    }

    func testLegacyElementStyleDefaultsToAnEndOnlyArrowhead() throws {
        let legacyStyle = """
        {
          "stroke": { "r": 0, "g": 0, "b": 0, "a": 1 },
          "fill": { "r": 0, "g": 0, "b": 0, "a": 0 },
          "arrowheadStyle": "open"
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(ElementStyle.self, from: legacyStyle)

        XCTAssertEqual(decoded.arrowheadPlacement, .end)
    }

    func testBarArrowheadPlacementDrawsTheRequestedEnds() {
        var style = ElementStyle()
        style.arrowheadStyle = .bar
        style.arrowheadPlacement = .end
        let endOnly = Element(kind: .arrow,
                              points: [Point(x: 30, y: 40), Point(x: 130, y: 40)],
                              style: style)

        let endOnlyPixels = renderedPixels(for: endOnly, width: 160, height: 80)
        XCTAssertFalse(containsInk(endOnlyPixels, width: 160, x: 30, y: 31))
        XCTAssertTrue(containsInk(endOnlyPixels, width: 160, x: 130, y: 31))

        style.arrowheadPlacement = .both
        let bothEnds = Element(kind: .arrow,
                               points: [Point(x: 30, y: 40), Point(x: 130, y: 40)],
                               style: style)
        let bothEndsPixels = renderedPixels(for: bothEnds, width: 160, height: 80)

        XCTAssertTrue(containsInk(bothEndsPixels, width: 160, x: 30, y: 31))
        XCTAssertTrue(containsInk(bothEndsPixels, width: 160, x: 130, y: 31))
    }

    func testDefaultElementStyleUsesPreciseGeometry() {
        XCTAssertEqual(ElementStyle().drawingStyle, .precise)
    }

    func testVisibleFillStylesMaterializeAVisibleFillColor() {
        for fillStyle in [FillStyle.solid, .hachure] {
            var style = ElementStyle()

            style.setFillStyle(fillStyle)

            XCTAssertEqual(style.fillStyle, fillStyle)
            XCTAssertGreaterThan(style.fill.a, 0)
        }
    }

    func testVisibleFillStylesRenderEvenFromAnInconsistentInMemoryStyle() {
        for fillStyle in [FillStyle.solid, .hachure] {
            var style = ElementStyle()
            style.fillStyle = fillStyle
            let rectangle = Element(kind: .rectangle,
                                    points: [Point(x: 20, y: 20), Point(x: 140, y: 70)],
                                    style: style)

            let pixels = renderedPixels(for: rectangle, width: 160, height: 90)
            let interiorAlpha = (30 ..< 60).flatMap { y in
                (30 ..< 130).map { x in pixels[(y * 160 + x) * 4 + 3] }
            }

            XCTAssertTrue(interiorAlpha.contains { $0 > 0 }, "\(fillStyle) should paint inside the shape")
        }
    }

    func testDecodingRepairsAVisibleFillStyleWithTransparentColor() throws {
        let brokenStyle = """
        {
          "stroke": { "r": 0.8, "g": 0.1, "b": 0.2, "a": 1 },
          "fill": { "r": 0, "g": 0, "b": 0, "a": 0 },
          "fillStyle": "solid"
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(ElementStyle.self, from: brokenStyle)

        XCTAssertEqual(decoded.fillStyle, .solid)
        XCTAssertEqual(decoded.fill, decoded.stroke)
    }

    func testSelectionStyleChangesRemainActiveForTheNextElement() {
        var active = ElementStyle()
        var selected: ElementStyle? = ElementStyle()

        CanvasStyleState.apply(.strokeStyle(.dashed), active: &active, selected: &selected)
        CanvasStyleState.apply(.arrowheadStyle(.filled), active: &active, selected: &selected)

        XCTAssertEqual(selected?.strokeStyle, .dashed)
        XCTAssertEqual(selected?.arrowheadStyle, .filled)
        XCTAssertEqual(active.strokeStyle, .dashed)
        XCTAssertEqual(active.arrowheadStyle, .filled)
        XCTAssertEqual(Element(kind: .arrow,
                               points: [Point(x: 0, y: 0), Point(x: 100, y: 100)],
                               style: active).style,
                       selected)
    }

    func testHitTestingUsesElementGeometry() {
        let rectangle = Element(kind: .rectangle,
                                points: [Point(x: 20, y: 20), Point(x: 120, y: 100)])
        let line = Element(kind: .line,
                           points: [Point(x: 20, y: 20), Point(x: 120, y: 100)])

        XCTAssertTrue(CanvasNSView.hits(rectangle, CGPoint(x: 60, y: 60)))
        XCTAssertFalse(CanvasNSView.hits(rectangle, CGPoint(x: 180, y: 180)))
        XCTAssertTrue(CanvasNSView.hits(line, CGPoint(x: 70, y: 70)))
        XCTAssertFalse(CanvasNSView.hits(line, CGPoint(x: 70, y: 70), zoom: 4))

        let curvedLine = Element(kind: .line,
                                 points: [Point(x: 20, y: 20), Point(x: 70, y: 110), Point(x: 120, y: 20)])
        XCTAssertTrue(CanvasNSView.hits(curvedLine, CGPoint(x: 70, y: 65)))
    }

    func testAlignmentSnapperAlignsElementCenters() {
        let result = AlignmentSnapper.snap(
            bounds: CGRect(x: 10, y: 20, width: 40, height: 40),
            translation: CGPoint(x: 78, y: 0),
            targets: [CGRect(x: 100, y: 80, width: 20, height: 20)],
            viewport: CGRect(x: 0, y: 0, width: 400, height: 300)
        )

        XCTAssertEqual(result.translation.x, 80)
        XCTAssertTrue(result.guides.contains { $0.axis == .vertical && $0.position == 110 })
    }

    func testAlignmentSnapperAlignsElementEdges() {
        let result = AlignmentSnapper.snap(
            bounds: CGRect(x: 10, y: 10, width: 40, height: 40),
            translation: CGPoint(x: 47, y: 46),
            targets: [CGRect(x: 60, y: 60, width: 80, height: 50)],
            viewport: CGRect(x: 0, y: 0, width: 400, height: 300)
        )

        XCTAssertEqual(result.translation, CGPoint(x: 50, y: 50))
        XCTAssertEqual(Set(result.guides.map(\.axis)), Set([.vertical, .horizontal]))
    }

    func testAlignmentSnapperFallsBackToTheGrid() {
        let result = AlignmentSnapper.snap(
            bounds: CGRect(x: 3, y: 3, width: 30, height: 30),
            translation: CGPoint(x: 14, y: 14),
            targets: [],
            viewport: CGRect(x: 0, y: 0, width: 403, height: 303)
        )

        XCTAssertEqual(result.translation, CGPoint(x: 17, y: 17))
        XCTAssertEqual(result.guides.count, 2)
    }

    func testAlignmentSnapperLeavesDistantAnchorsUnchanged() {
        let result = AlignmentSnapper.snap(
            bounds: CGRect(x: 7, y: 7, width: 30, height: 30),
            translation: CGPoint(x: 0, y: 0),
            targets: [CGRect(x: 100, y: 100, width: 20, height: 20)],
            viewport: CGRect(x: 1, y: 1, width: 398, height: 298),
            threshold: 1
        )

        XCTAssertEqual(result.translation, .zero)
        XCTAssertTrue(result.guides.isEmpty)
    }

    func testCanvasDragShowsAndClearsAlignmentGuides() {
        var moving = Element(kind: .rectangle,
                             points: [Point(x: 40, y: 40), Point(x: 140, y: 120)])
        moving.zIndex = 1
        let target = Element(kind: .rectangle,
                             points: [Point(x: 200, y: 40), Point(x: 300, y: 120)])
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = NSWindow(contentRect: view.frame,
                              styleMask: [.titled],
                              backing: .buffered,
                              defer: false)
        window.contentView = view
        view.scene = CanvasScene(elements: [moving, target])
        view.tool = .select

        view.mouseDown(with: mouseEvent(.leftMouseDown,
                                        at: windowPoint(for: CGPoint(x: 90, y: 80), in: view),
                                        window: window))
        view.mouseDragged(with: mouseEvent(.leftMouseDragged,
                                           at: windowPoint(for: CGPoint(x: 247, y: 80), in: view),
                                           window: window))

        XCTAssertTrue(view.alignmentGuides.contains { $0.axis == .vertical })
        XCTAssertEqual(CanvasNSView.bounds(of: view.scene.elements[0])?.midX, 250)

        view.mouseUp(with: mouseEvent(.leftMouseUp,
                                      at: windowPoint(for: CGPoint(x: 247, y: 80), in: view),
                                      window: window))
        XCTAssertTrue(view.alignmentGuides.isEmpty)
        window.orderOut(nil)
    }

    func testSketchGenerationIsDeterministic() {
        var firstRNG = SketchRNG(seed: 42)
        let firstPath = CGMutablePath()
        Sketch.roughLine(CGPoint(x: 10, y: 20), CGPoint(x: 120, y: 80), roughness: 1.2, rng: &firstRNG, into: firstPath)

        var secondRNG = SketchRNG(seed: 42)
        let secondPath = CGMutablePath()
        Sketch.roughLine(CGPoint(x: 10, y: 20), CGPoint(x: 120, y: 80), roughness: 1.2, rng: &secondRNG, into: secondPath)

        XCTAssertEqual(pathSignature(firstPath), pathSignature(secondPath))
    }

    func testExporterProducesReadableImages() {
        var filledStyle = ElementStyle()
        filledStyle.fillStyle = .solid
        filledStyle.fill = RGBAColor(r: 0.2, g: 0.6, b: 0.9, a: 1)

        var hatchedStyle = ElementStyle()
        hatchedStyle.fillStyle = .hachure
        hatchedStyle.fill = RGBAColor(r: 0.9, g: 0.3, b: 0.2, a: 1)

        var image = Element(kind: .image,
                            points: [Point(x: 240, y: 190), Point(x: 360, y: 280)])
        image.imageData = testImageData()
        let scene = CanvasScene(elements: [
            Element(kind: .rectangle,
                    points: [Point(x: 20, y: 20), Point(x: 180, y: 120)],
                    style: filledStyle),
            Element(kind: .ellipse,
                    points: [Point(x: 200, y: 20), Point(x: 360, y: 120)],
                    style: hatchedStyle),
            Element(kind: .diamond,
                    points: [Point(x: 380, y: 20), Point(x: 520, y: 120)]),
            Element(kind: .line,
                    points: [Point(x: 20, y: 150), Point(x: 160, y: 220)]),
            Element(kind: .arrow,
                    points: [Point(x: 180, y: 150), Point(x: 320, y: 220)]),
            Element(kind: .freedraw,
                    points: [Point(x: 340, y: 150), Point(x: 380, y: 180), Point(x: 440, y: 150)]),
            Element(kind: .text,
                    points: [Point(x: 20, y: 250)],
                    text: "Quikanva"),
            image,
        ])

        let png = Exporter.data(for: scene, format: .png)
        let jpeg = Exporter.data(for: scene, format: .jpeg)

        XCTAssertNotNil(png)
        XCTAssertNotNil(jpeg)
        XCTAssertNotNil(png.flatMap(NSImage.init(data:)))
        XCTAssertNotNil(jpeg.flatMap(NSImage.init(data:)))
        XCTAssertEqual(png, Exporter.data(for: scene, format: .png))
    }

    func testCanvasMoveSupportsUndoAndRedo() {
        let element = Element(kind: .rectangle,
                               points: [Point(x: 40, y: 40), Point(x: 140, y: 120)])
        let initial = CanvasScene(elements: [element])
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = NSWindow(contentRect: view.frame,
                              styleMask: [.titled],
                              backing: .buffered,
                              defer: false)
        window.contentView = view
        view.scene = initial
        view.tool = .select

        let down = mouseEvent(.leftMouseDown, at: CGPoint(x: 90, y: 220), window: window)
        let drag = mouseEvent(.leftMouseDragged, at: CGPoint(x: 120, y: 200), window: window)
        view.mouseDown(with: down)
        view.mouseDragged(with: drag)
        view.mouseUp(with: mouseEvent(.leftMouseUp, at: CGPoint(x: 120, y: 200), window: window))

        XCTAssertNotEqual(view.scene, initial)
        view.undoManager?.undo()
        XCTAssertEqual(view.scene, initial)
        view.undoManager?.redo()
        XCTAssertNotEqual(view.scene, initial)
        window.orderOut(nil)
    }

    func testFloatingWindowRoutesUndoAndRedoToTheCanvasResponder() {
        let element = Element(kind: .rectangle,
                              points: [Point(x: 40, y: 40), Point(x: 140, y: 120)])
        let initial = CanvasScene(elements: [element])
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = FloatingCanvasWindow(contentRect: view.frame,
                                          styleMask: [.titled],
                                          backing: .buffered,
                                          defer: false)
        window.contentView = view
        window.makeFirstResponder(view)
        view.scene = initial
        view.tool = .select

        dragSelection(in: view,
                      window: window,
                      from: CGPoint(x: 90, y: 80),
                      to: CGPoint(x: 120, y: 100))

        XCTAssertNotEqual(view.scene, initial)
        window.activeUndoManager?.undo()
        XCTAssertEqual(view.scene, initial)
        window.activeUndoManager?.redo()
        XCTAssertNotEqual(view.scene, initial)
        window.orderOut(nil)
    }

    func testAlwaysOnTopPreferenceMapsToFloatingWindowLevel() {
        XCTAssertEqual(CanvasWindowLevel.value(alwaysOnTop: false), .normal)
        XCTAssertEqual(CanvasWindowLevel.value(alwaysOnTop: true), .floating)
    }

    func testAlwaysOnTopPreferenceDefaultsOffAndPersists() {
        let defaults = UserDefaults.standard
        let oldValue = defaults.object(forKey: CanvasPreferences.alwaysOnTopKey)
        defer {
            if let oldValue {
                defaults.set(oldValue, forKey: CanvasPreferences.alwaysOnTopKey)
            } else {
                defaults.removeObject(forKey: CanvasPreferences.alwaysOnTopKey)
            }
        }

        defaults.removeObject(forKey: CanvasPreferences.alwaysOnTopKey)
        XCTAssertFalse(CanvasPreferences.alwaysOnTop)

        CanvasPreferences.alwaysOnTop = true
        XCTAssertTrue(CanvasPreferences.alwaysOnTop)
    }

    func testCommandsSurviveLaterSwiftUIUpdates() throws {
        let ellipse = Element(kind: .ellipse, points: [Point(x: 40, y: 40), Point(x: 200, y: 160)])
        let model = CommandHostModel()
        let host = NSHostingView(rootView: CommandHost(model: model, scene: CanvasScene(elements: [ellipse])))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                              styleMask: [.titled],
                              backing: .buffered,
                              defer: false)
        window.contentView = host
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let canvas = try XCTUnwrap(canvasView(in: host))
        clickElement(at: CGPoint(x: 120, y: 100), in: canvas, window: window)

        model.edit = .fillStyle(.solid)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        model.passes += 1
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        XCTAssertEqual(canvas.scene.elements.first?.style.fillStyle, .solid)
        XCTAssertEqual(model.reportedScene?.elements.first?.style.fillStyle, .solid)
        XCTAssertNil(canvas.command)
        window.orderOut(nil)
    }

    func testCommandReturnEntersPointEditingAndDraggingMidpointBendsArrow() {
        let arrow = Element(kind: .arrow,
                             points: [Point(x: 40, y: 80), Point(x: 160, y: 80)])
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(for: view)
        view.scene = CanvasScene(elements: [arrow])
        view.tool = .select

        selectElement(at: CGPoint(x: 100, y: 80), in: view, window: window)
        view.keyDown(with: keyEvent(for: window, modifiers: [.command], characters: "\r", keyCode: 36))

        XCTAssertTrue(view.pointEditingEnabled)

        dragSelection(in: view,
                      window: window,
                      from: CGPoint(x: 100, y: 80),
                      to: CGPoint(x: 100, y: 140))

        XCTAssertEqual(view.scene.elements[0].points.count, 3)
        XCTAssertEqual(view.scene.elements[0].points[1].x, 100, accuracy: 0.001)
        XCTAssertEqual(view.scene.elements[0].points[1].y, 140, accuracy: 0.001)
        window.orderOut(nil)
    }

    func testNewLineEntersPointEditingByDefault() {
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(for: view)
        view.tool = .line

        dragSelection(in: view,
                      window: window,
                      from: CGPoint(x: 40, y: 80),
                      to: CGPoint(x: 160, y: 80))

        XCTAssertEqual(view.tool, .select)
        XCTAssertTrue(view.pointEditingEnabled)
        XCTAssertEqual(view.scene.elements.first?.kind, .line)
        window.orderOut(nil)
    }

    func testClickingAwayFromTextReturnsToSelectTool() {
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(for: view)
        view.tool = .text

        clickElement(at: CGPoint(x: 40, y: 80), in: view, window: window)
        view.textEditorView?.string = "Hello"

        clickElement(at: CGPoint(x: 240, y: 180), in: view, window: window)

        XCTAssertEqual(view.tool, .select)
        XCTAssertEqual(view.scene.elements.last?.text, "Hello")
        XCTAssertNil(view.textEditorView)
        window.orderOut(nil)
    }

    func testReturnAddsALineAndEscapeCommitsText() throws {
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(for: view)
        view.tool = .text

        clickElement(at: CGPoint(x: 40, y: 80), in: view, window: window)
        let editor = try XCTUnwrap(view.textEditorView)
        XCTAssertTrue(editor.clipsToBounds)
        type("First", into: editor)
        let oneLineHeight = editor.frame.height
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        type("Second", into: editor)
        XCTAssertGreaterThan(editor.frame.height, oneLineHeight * 1.5)
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))

        XCTAssertNil(view.textEditorView)
        XCTAssertEqual(view.tool, .select)
        let note = try XCTUnwrap(view.scene.elements.last)
        XCTAssertEqual(note.text, "First\nSecond")
        XCTAssertGreaterThan(TextLayout.frame(for: note).height, TextLayout.lineHeight(for: note.style) * 1.5)
        window.orderOut(nil)
    }

    func testNewTextWrapsBeforeTheVisibleCanvasEdge() throws {
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(for: view)
        view.tool = .text

        clickElement(at: CGPoint(x: 40, y: 80), in: view, window: window)
        let editor = try XCTUnwrap(view.textEditorView)
        type("Something like message_processor_mx, message_processor_us, and message_processor_eu", into: editor)
        let editingFrame = editor.frame
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))

        let note = try XCTUnwrap(view.scene.elements.last)
        let frame = try XCTUnwrap(CanvasNSView.bounds(of: note))
        XCTAssertEqual(note.textBox?.sizing, .auto)
        XCTAssertLessThanOrEqual(frame.maxX, 400)
        XCTAssertGreaterThan(frame.height, TextLayout.lineHeight(for: note.style) * 2)
        XCTAssertEqual(editingFrame.minX, frame.minX, accuracy: 0.5)
        XCTAssertEqual(editingFrame.minY, frame.minY, accuracy: 0.5)
        XCTAssertEqual(editingFrame.height, frame.height, accuracy: 0.5)
        window.orderOut(nil)
    }

    func testDoubleClickingTextEditsItInPlace() throws {
        var note = Element(kind: .text, points: [Point(x: 40, y: 40)], text: "Draft")
        note.textBox = TextBox(sizing: .auto, width: 300)
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(for: view)
        view.scene = CanvasScene(elements: [note])
        view.tool = .select

        clickElement(at: CGPoint(x: 50, y: 50), in: view, window: window)
        clickElement(at: CGPoint(x: 50, y: 50), in: view, window: window, clickCount: 2)
        let editor = try XCTUnwrap(view.textEditorView)
        XCTAssertEqual(editor.string, "Draft")
        editor.string = "Final draft"
        clickElement(at: CGPoint(x: 300, y: 250), in: view, window: window)

        XCTAssertEqual(view.scene.elements.count, 1)
        XCTAssertEqual(view.scene.elements.first?.id, note.id)
        XCTAssertEqual(view.scene.elements.first?.text, "Final draft")
        view.undoManager?.undo()
        XCTAssertEqual(view.scene.elements.first?.text, "Draft")
        window.orderOut(nil)
    }

    func testDoubleClickingEmptyCanvasStartsNewText() {
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(for: view)
        view.tool = .select

        clickElement(at: CGPoint(x: 120, y: 120), in: view, window: window)
        clickElement(at: CGPoint(x: 120, y: 120), in: view, window: window, clickCount: 2)

        XCTAssertEqual(view.textEditorView?.string, "")
        window.orderOut(nil)
    }

    func testReturnKeyEditsTheSelectedText() {
        var note = Element(kind: .text, points: [Point(x: 40, y: 40)], text: "Selected")
        note.textBox = TextBox(sizing: .auto, width: 300)
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(for: view)
        view.scene = CanvasScene(elements: [note])
        view.tool = .select

        selectElement(at: CGPoint(x: 50, y: 50), in: view, window: window)
        view.keyDown(with: keyEvent(for: window, modifiers: [], characters: "\r", keyCode: 36))

        XCTAssertEqual(view.textEditorView?.string, "Selected")
        window.orderOut(nil)
    }

    func testClearingEditedTextRemovesTheElement() throws {
        var note = Element(kind: .text, points: [Point(x: 40, y: 40)], text: "Remove me")
        note.textBox = TextBox(sizing: .auto, width: 300)
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(for: view)
        view.scene = CanvasScene(elements: [note])
        view.tool = .text

        clickElement(at: CGPoint(x: 50, y: 50), in: view, window: window)
        let editor = try XCTUnwrap(view.textEditorView)
        editor.string = "  \n"
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))

        XCTAssertTrue(view.scene.elements.isEmpty)
        window.orderOut(nil)
    }

    func testTextToolDragSetsAFixedWrapWidth() throws {
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(for: view)
        view.tool = .text

        dragSelection(in: view, window: window, from: CGPoint(x: 40, y: 60), to: CGPoint(x: 220, y: 120))
        let editor = try XCTUnwrap(view.textEditorView)
        type("Boxed", into: editor)
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))

        let note = try XCTUnwrap(view.scene.elements.last)
        XCTAssertEqual(note.textBox, TextBox(sizing: .fixed, width: 180))
        XCTAssertEqual(note.points.first, Point(x: 40, y: 60))
        XCTAssertEqual(CanvasNSView.bounds(of: note)?.width, 180)
        window.orderOut(nil)
    }

    func testPasteShortcutWhileEditingTextStaysInTheEditor() throws {
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(for: view)
        view.tool = .text
        clickElement(at: CGPoint(x: 40, y: 80), in: view, window: window)
        let editor = try XCTUnwrap(view.textEditorView)
        XCTAssertTrue(window.firstResponder === editor)

        _ = view.performKeyEquivalent(with: keyEvent(for: window, modifiers: [.command], characters: "v", keyCode: 9))

        XCTAssertTrue(view.textEditorView === editor)
        XCTAssertTrue(view.scene.elements.isEmpty)
        window.orderOut(nil)
    }

    func testTextSideHandleSetsTheWrapWidth() throws {
        var note = Element(kind: .text,
                           points: [Point(x: 40, y: 40)],
                           text: "A longer note that has to wrap once the box gets narrow")
        note.textBox = TextBox(sizing: .fixed, width: 300)
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(for: view)
        view.scene = CanvasScene(elements: [note])
        view.tool = .select
        selectElement(at: CGPoint(x: 60, y: 50), in: view, window: window)
        let before = try XCTUnwrap(CanvasNSView.bounds(of: note))

        dragSelection(in: view,
                      window: window,
                      from: CGPoint(x: before.maxX + 6, y: before.midY),
                      to: CGPoint(x: before.maxX - 144, y: before.midY))

        let resized = view.scene.elements[0]
        XCTAssertEqual(resized.textBox?.sizing, .fixed)
        XCTAssertEqual(resized.textBox?.width ?? 0, 150, accuracy: 0.5)
        XCTAssertEqual(resized.style.fontSize, note.style.fontSize)
        XCTAssertGreaterThan(CanvasNSView.bounds(of: resized)?.height ?? 0, before.height)
        window.orderOut(nil)
    }

    func testTextCornerHandleScalesTheFont() throws {
        var note = Element(kind: .text, points: [Point(x: 40, y: 40)], text: "Scale me")
        note.textBox = TextBox(sizing: .fixed, width: 100)
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(for: view)
        view.scene = CanvasScene(elements: [note])
        view.tool = .select
        selectElement(at: CGPoint(x: 60, y: 50), in: view, window: window)
        let before = try XCTUnwrap(CanvasNSView.bounds(of: note))
        var publishedStyle: ElementStyle?
        view.onSelectionChange = { style, _ in publishedStyle = style }

        dragSelection(in: view,
                      window: window,
                      from: CGPoint(x: before.maxX + 6, y: before.maxY + 6),
                      to: CGPoint(x: before.maxX + 100, y: before.maxY + 100))

        let resized = view.scene.elements[0]
        XCTAssertEqual(publishedStyle, resized.style)
        XCTAssertEqual(resized.points.first, Point(x: 40, y: 40))
        XCTAssertGreaterThan(resized.style.fontSize, note.style.fontSize * 1.8)
        XCTAssertGreaterThan(resized.textBox?.width ?? 0, 180)
        window.orderOut(nil)
    }

    func testRotatingABoxRotatesItInsteadOfReshapingIt() {
        let square = Element(kind: .rectangle, points: [Point(x: 100, y: 100), Point(x: 200, y: 200)])
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        let window = testWindow(for: view)
        view.scene = CanvasScene(elements: [square])
        view.tool = .select
        selectElement(at: CGPoint(x: 150, y: 150), in: view, window: window)

        rotate(view, window: window, from: CGPoint(x: 150, y: 64), to: CGPoint(x: 250, y: 50))

        let rotated = view.scene.elements[0]
        XCTAssertEqual(rotated.points, square.points)
        XCTAssertEqual(rotated.rotation, .pi / 4, accuracy: 0.001)
        XCTAssertEqual(CanvasNSView.bounds(of: rotated)?.width ?? 0, 100 * 2.squareRoot(), accuracy: 0.01)
        XCTAssertTrue(CanvasNSView.hits(rotated, CGPoint(x: 150, y: 85)))
        XCTAssertFalse(CanvasNSView.hits(rotated, CGPoint(x: 102, y: 102)))
        window.orderOut(nil)
    }

    func testSingleFreehandClickLeavesAVisibleDot() throws {
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(for: view)
        view.tool = .freedraw

        clickElement(at: CGPoint(x: 60, y: 60), in: view, window: window)

        let dot = try XCTUnwrap(view.scene.elements.first)
        XCTAssertEqual(dot.points.count, 2)
        XCTAssertTrue(CanvasNSView.hits(dot, CGPoint(x: 62, y: 60)))
        XCTAssertTrue(containsInk(renderedPixels(for: dot, width: 120, height: 120), width: 120, x: 60, y: 60))
        window.orderOut(nil)
    }

    func testEmptySpaceBesideAStrokeDoesNotSelectIt() {
        let line = Element(kind: .line, points: [Point(x: 20, y: 20), Point(x: 220, y: 220)])
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(for: view)
        view.scene = CanvasScene(elements: [line])
        view.tool = .select
        var hasSelection = false
        view.onSelectionChange = { _, isSelected in hasSelection = isSelected }

        clickElement(at: CGPoint(x: 200, y: 40), in: view, window: window)
        XCTAssertFalse(hasSelection)
        dragSelection(in: view, window: window, from: CGPoint(x: 180, y: 30), to: CGPoint(x: 210, y: 60))
        XCTAssertFalse(hasSelection)
        dragSelection(in: view, window: window, from: CGPoint(x: 100, y: 80), to: CGPoint(x: 160, y: 140))
        XCTAssertTrue(hasSelection)
        window.orderOut(nil)
    }

    func testEllipseAndDiamondHitOnlyTheirOwnShape() {
        let ellipse = Element(kind: .ellipse, points: [Point(x: 0, y: 0), Point(x: 100, y: 100)])
        let diamond = Element(kind: .diamond, points: [Point(x: 0, y: 0), Point(x: 100, y: 100)])

        XCTAssertFalse(CanvasNSView.hits(ellipse, CGPoint(x: 5, y: 5)))
        XCTAssertTrue(CanvasNSView.hits(ellipse, CGPoint(x: 50, y: 3)))
        XCTAssertFalse(CanvasNSView.hits(diamond, CGPoint(x: 15, y: 15)))
        XCTAssertTrue(CanvasNSView.hits(diamond, CGPoint(x: 50, y: 3)))
    }

    func testStyleEditsApplyToAMixedSelection() {
        var thin = Element(kind: .rectangle, points: [Point(x: 20, y: 20), Point(x: 100, y: 100)])
        thin.style.strokeWidth = 1.5
        var bold = Element(kind: .ellipse, points: [Point(x: 200, y: 20), Point(x: 280, y: 100)])
        bold.style.strokeWidth = 4
        let red = RGBAColor(r: 1, g: 0, b: 0, a: 1)
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(for: view)
        view.scene = CanvasScene(elements: [thin, bold])
        view.tool = .select

        dragSelection(in: view, window: window, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 290, y: 110))
        view.command = .updateSelectionStyle(.stroke(red))

        XCTAssertEqual(view.scene.elements.map(\.style.stroke), [red, red])
        XCTAssertEqual(view.scene.elements.map(\.style.strokeWidth), [1.5, 4])
        window.orderOut(nil)
    }

    func testSwitchingToolsClearsTheSelection() {
        let rectangle = Element(kind: .rectangle, points: [Point(x: 40, y: 40), Point(x: 140, y: 120)])
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(for: view)
        view.scene = CanvasScene(elements: [rectangle])
        view.tool = .select
        selectElement(at: CGPoint(x: 90, y: 80), in: view, window: window)

        view.tool = .rectangle
        deleteSelection(in: view, window: window)

        XCTAssertEqual(view.scene.elements.count, 1)
        window.orderOut(nil)
    }

    func testResizeHandlesTrackThePointer() {
        let rectangle = Element(kind: .rectangle, points: [Point(x: 40, y: 40), Point(x: 140, y: 120)])
        let line = Element(kind: .line, points: [Point(x: 200, y: 40), Point(x: 300, y: 140)])
        let flat = Element(kind: .rectangle, points: [Point(x: 40, y: 180), Point(x: 40, y: 260)])
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(for: view)
        view.scene = CanvasScene(elements: [rectangle, line, flat])
        view.tool = .select

        selectElement(at: CGPoint(x: 90, y: 80), in: view, window: window)
        dragSelection(in: view, window: window, from: CGPoint(x: 146, y: 126), to: CGPoint(x: 147, y: 127))
        XCTAssertEqual(view.scene.elements[0].points[1], Point(x: 141, y: 121))

        selectElement(at: CGPoint(x: 250, y: 90), in: view, window: window)
        dragSelection(in: view, window: window, from: CGPoint(x: 306, y: 146), to: CGPoint(x: 186, y: 26))
        XCTAssertEqual(view.scene.elements[1].points, [Point(x: 200, y: 40), Point(x: 180, y: 20)])

        selectElement(at: CGPoint(x: 40, y: 220), in: view, window: window)
        dragSelection(in: view, window: window, from: CGPoint(x: 46, y: 220), to: CGPoint(x: 106, y: 220))
        XCTAssertEqual(CanvasNSView.bounds(of: view.scene.elements[2])?.width ?? 0, 60, accuracy: 0.001)
        window.orderOut(nil)
    }

    func testCurvedLinePointEditingKeepsItsResizeHandles() throws {
        let curve = Element(kind: .line, points: [Point(x: 40, y: 200), Point(x: 140, y: 100), Point(x: 240, y: 200)])
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(for: view)
        view.scene = CanvasScene(elements: [curve])
        view.tool = .select
        selectElement(at: CGPoint(x: 140, y: 150), in: view, window: window)
        view.keyDown(with: keyEvent(for: window, modifiers: [.command], characters: "\r", keyCode: 36))

        clickElement(at: CGPoint(x: 140, y: 100), in: view, window: window)
        clickElement(at: CGPoint(x: 140, y: 100), in: view, window: window, clickCount: 2)
        XCTAssertNil(view.textEditorView)

        dragSelection(in: view, window: window, from: CGPoint(x: 34, y: 144), to: CGPoint(x: 14, y: 124))
        let first = try XCTUnwrap(view.scene.elements.first?.points.first)
        XCTAssertEqual(first.x, 20, accuracy: 0.001)
        XCTAssertEqual(first.y, 200, accuracy: 0.001)
        XCTAssertTrue(view.pointEditingEnabled)
        window.orderOut(nil)
    }

    func testUndoKeepsTheCurrentCamera() {
        let rectangle = Element(kind: .rectangle, points: [Point(x: 40, y: 40), Point(x: 140, y: 120)])
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(for: view)
        view.scene = CanvasScene(elements: [rectangle])
        view.tool = .select
        dragSelection(in: view, window: window, from: CGPoint(x: 90, y: 80), to: CGPoint(x: 120, y: 90))
        let camera = Camera(panX: 40, panY: 30, zoom: 2)
        view.scene.camera = camera

        view.undoManager?.undo()

        XCTAssertEqual(view.scene.elements, [rectangle])
        XCTAssertEqual(view.scene.camera, camera)
        window.orderOut(nil)
    }

    func testBackgroundChangesAreUndoable() {
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(for: view)
        view.scene = CanvasScene(background: .beige)

        view.command = .setBackground(.black)
        XCTAssertEqual(view.scene.background, .black)
        view.undoManager?.undo()

        XCTAssertEqual(view.scene.background, .beige)
        window.orderOut(nil)
    }

    func testCameraCommandsCompoundAndCommitWhenInterrupted() {
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(for: view)
        view.tool = .select
        view.scene = CanvasScene(elements: [Element(kind: .line, points: [Point(x: 40, y: 100), Point(x: 240, y: 100)])])

        view.command = .zoomIn
        view.command = nil
        view.command = .zoomIn
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(view.scene.camera.zoom, 1.44, accuracy: 0.001)

        var committedScenes = [CanvasScene]()
        view.onCommit = { committedScenes.append($0) }
        view.command = .zoomToFit
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        clickElement(at: CGPoint(x: 200, y: 250), in: view, window: window)

        XCTAssertEqual(committedScenes.last?.camera, view.scene.camera)
        XCTAssertNotEqual(view.scene.camera.zoom, 1.44, accuracy: 0.001)
        window.orderOut(nil)
    }

    func testFontWeightsUseTheirOwnFaces() {
        func fontName(_ family: String, _ weight: FontWeight) -> String {
            var style = ElementStyle()
            style.fontFamily = family
            style.fontWeight = weight
            return TextLayout.font(for: style).fontName
        }

        XCTAssertEqual(fontName("Avenir Next", .medium), "AvenirNext-Medium")
        XCTAssertEqual(fontName("Avenir Next", .semibold), "AvenirNext-DemiBold")
        XCTAssertEqual(fontName("Georgia", .medium), "Georgia")
        XCTAssertEqual(fontName("Helvetica Neue", .semibold), "HelveticaNeue-Bold")
    }

    func testFillColorChoiceKeepsFillStyleInSync() {
        var style = ElementStyle()
        style.setFill(RGBAColor(r: 1, g: 0, b: 0, a: 1))
        XCTAssertEqual(style.fillStyle, .solid)
        style.setFillStyle(.hachure)
        style.setFill(RGBAColor(r: 0, g: 0, b: 1, a: 1))
        XCTAssertEqual(style.fillStyle, .hachure)
        style.setFill(.clear)
        XCTAssertEqual(style.fillStyle, .none)
    }

    func testStyleMergeCopiesOnlyChangedFields() {
        var stored = ElementStyle()
        stored.fontSize = 32
        let old = ElementStyle()
        var new = old
        new.strokeWidth = 4

        let merged = stored.merging(changesFrom: old, to: new)

        XCTAssertEqual(merged.fontSize, 32)
        XCTAssertEqual(merged.strokeWidth, 4)
    }

    func testHandDrawnArrowShaftEndsAtItsTip() {
        var rng = SketchRNG(seed: 7)
        let path = CGMutablePath()

        Sketch.roughLine(CGPoint(x: 0, y: 0), CGPoint(x: 200, y: 0), roughness: 2, pinsEnds: true, rng: &rng, into: path)

        XCTAssertEqual(path.currentPoint, CGPoint(x: 200, y: 0))
    }

    func testAutoTextBoxHugsItsText() {
        var label = Element(kind: .text, points: [Point(x: 10, y: 20)], text: "Hi")
        label.textBox = TextBox(sizing: .auto, width: 600)

        let frame = CanvasNSView.bounds(of: label)

        XCTAssertEqual(frame?.origin, CGPoint(x: 10, y: 20))
        XCTAssertLessThan(frame?.width ?? .infinity, 60)
    }

    func testLegacyTextKeepsItsSingleLineLayout() throws {
        let legacy = Data("""
        {
          "id": "6F9619FF-8B86-D011-B42D-00C04FC964FF",
          "kind": "text",
          "points": [{ "x": 10, "y": 10 }],
          "rotation": 0,
          "style": { "fontSize": 20, "textWidth": 260 },
          "text": "Something like message_processor_mx, message_processor_us, and more",
          "seed": 1,
          "zIndex": 1
        }
        """.utf8)

        let note = try JSONDecoder().decode(Element.self, from: legacy)
        let frame = TextLayout.frame(for: note)

        XCTAssertNil(note.textBox)
        XCTAssertEqual(frame.height, TextLayout.lineHeight(for: note.style), accuracy: 1)
        XCTAssertGreaterThan(frame.width, TextLayout.legacyWidth)
    }

    func testExportBoundsCoverWrappedText() throws {
        var note = Element(kind: .text,
                           points: [Point(x: 0, y: 0)],
                           text: "An exported note that wraps across a few lines of text")
        note.textBox = TextBox(sizing: .auto, width: 140)
        let scene = CanvasScene(elements: [note])
        let frame = TextLayout.frame(for: note)

        let bounds = try XCTUnwrap(Thumbnailer.contentBounds(scene))
        XCTAssertTrue(bounds.contains(frame))

        let rep = try XCTUnwrap(Exporter.bitmap(for: scene, scale: 1, background: false))
        let lineHeight = TextLayout.lineHeight(for: note.style)
        let lastLineTop = Int(12 + 24 + frame.height - lineHeight)
        let hasInkOnLastLine = (lastLineTop ..< lastLineTop + Int(lineHeight)).contains { y in
            (0 ..< rep.pixelsWide).contains { x in (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0 }
        }
        XCTAssertTrue(hasInkOnLastLine)
    }

    func testDefaultToolShortcutsSelectEveryCanvasTool() {
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(for: view)
        view.toolShortcuts = .defaultValue

        for tool in ToolKind.allCases {
            view.tool = tool == .select ? .hand : .select
            let key = view.toolShortcuts.shortcut(for: tool).lowercased()
            view.keyDown(with: keyEvent(for: window, modifiers: [], characters: key, keyCode: 0))
            XCTAssertEqual(view.tool, tool)
        }
        window.orderOut(nil)
    }

    func testConfiguredToolShortcutUpdatesDispatchAndRejectsModifiers() {
        var shortcuts = ToolShortcutConfiguration.defaultValue
        shortcuts.assign("X", to: .rectangle)
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(for: view)
        view.toolShortcuts = shortcuts
        view.tool = .select

        view.keyDown(with: keyEvent(for: window, modifiers: [], characters: "x", keyCode: 0))
        XCTAssertEqual(view.tool, .rectangle)

        view.tool = .select
        view.keyDown(with: keyEvent(for: window, modifiers: [.shift], characters: "x", keyCode: 0))
        XCTAssertEqual(view.tool, .select)

        view.keyDown(with: keyEvent(for: window, modifiers: [], characters: "r", keyCode: 0))
        XCTAssertEqual(view.tool, .select)
        window.orderOut(nil)
    }

    func testToolShortcutPreferencesPersistAndSwapConflicts() {
        let defaults = UserDefaults.standard
        let previousData = defaults.data(forKey: CanvasPreferences.toolShortcutsKey)
        defer {
            if let previousData {
                defaults.set(previousData, forKey: CanvasPreferences.toolShortcutsKey)
            } else {
                defaults.removeObject(forKey: CanvasPreferences.toolShortcutsKey)
            }
        }

        defaults.removeObject(forKey: CanvasPreferences.toolShortcutsKey)
        var shortcuts = CanvasPreferences.toolShortcuts
        XCTAssertEqual(shortcuts, .defaultValue)

        shortcuts.assign("H", to: .select)
        XCTAssertEqual(shortcuts.shortcut(for: .select), "H")
        XCTAssertEqual(shortcuts.shortcut(for: .hand), "V")

        CanvasPreferences.toolShortcuts = shortcuts
        XCTAssertEqual(CanvasPreferences.toolShortcuts, shortcuts)

        defaults.set(Data([0xFF]), forKey: CanvasPreferences.toolShortcutsKey)
        XCTAssertEqual(CanvasPreferences.toolShortcuts, .defaultValue)
    }

    func testLaunchAtLoginControllerRegistersAndUnregisters() {
        let service = FakeLaunchAtLoginService(status: .notRegistered)
        let controller = LaunchAtLoginController(service: service)

        controller.setEnabled(true)
        XCTAssertTrue(controller.isEnabled)
        XCTAssertEqual(service.registerCallCount, 1)

        controller.setEnabled(false)
        XCTAssertFalse(controller.isEnabled)
        XCTAssertEqual(service.unregisterCallCount, 1)
    }

    func testLaunchAtLoginControllerReportsApprovalAndErrors() {
        let service = FakeLaunchAtLoginService(status: .requiresApproval)
        let controller = LaunchAtLoginController(service: service)

        XCTAssertTrue(controller.statusMessage.contains("System Settings"))

        service.registerError = NSError(domain: "LaunchAtLoginTests", code: 1,
                                        userInfo: [NSLocalizedDescriptionKey: "Registration failed"])
        controller.setEnabled(true)

        XCTAssertEqual(controller.errorMessage, "Registration failed")
        XCTAssertEqual(controller.status, .requiresApproval)
    }

    func testLaunchAtLoginControllerAllowsRetryWhenServiceIsNotFound() {
        let service = FakeLaunchAtLoginService(status: .notFound)
        let controller = LaunchAtLoginController(service: service)

        XCTAssertTrue(controller.canChangeRegistration)
        XCTAssertTrue(controller.statusMessage.contains("try again"))
    }

    func testCameraAnimationCommitsOnlyItsFinalState() {
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(for: view)
        view.scene.camera = Camera(panX: 80, panY: -40, zoom: 2)
        var committedScenes = [CanvasScene]()
        view.onCommit = { committedScenes.append($0) }

        view.command = .resetZoom
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))

        XCTAssertEqual(committedScenes.map(\.camera), [Camera()])
        XCTAssertEqual(view.scene.camera, Camera())
        window.orderOut(nil)
    }

    func testSelectedStyleCommandUpdatesShape() {
        let element = Element(kind: .rectangle,
                               points: [Point(x: 40, y: 40), Point(x: 140, y: 120)])
        let initial = CanvasScene(elements: [element])
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = NSWindow(contentRect: view.frame,
                              styleMask: [.titled],
                              backing: .buffered,
                              defer: false)
        window.contentView = view
        view.scene = initial
        view.tool = .select

        view.mouseDown(with: mouseEvent(.leftMouseDown, at: CGPoint(x: 90, y: 220), window: window))
        view.mouseUp(with: mouseEvent(.leftMouseUp, at: CGPoint(x: 90, y: 220), window: window))

        var updatedStyle = element.style
        updatedStyle.setFillStyle(.solid)
        updatedStyle.strokeWidth = 4
        updatedStyle.roughness = 0.6
        view.command = .updateSelectionStyle(.fillStyle(.solid))
        view.command = .updateSelectionStyle(.strokeWidth(4))
        view.command = .updateSelectionStyle(.roughness(0.6))

        XCTAssertEqual(view.scene.elements.first?.style, updatedStyle)
        window.orderOut(nil)
    }

    func testSelectionResizeRotateDeleteSupportsUndoAndRedo() {
        let element = Element(kind: .rectangle,
                               points: [Point(x: 40, y: 40), Point(x: 140, y: 120)])
        let initial = CanvasScene(elements: [element])
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(for: view)
        view.scene = initial
        view.tool = .select

        selectElement(at: CGPoint(x: 90, y: 80), in: view, window: window)

        resize(view,
               window: window,
               from: CGPoint(x: 40, y: 40),
               to: CGPoint(x: 20, y: 20))
        XCTAssertEqual(view.scene.elements[0].points[0].x, 20, accuracy: 0.001)
        XCTAssertEqual(view.scene.elements[0].points[0].y, 20, accuracy: 0.001)
        view.undoManager?.undo()
        XCTAssertEqual(view.scene, initial)
        view.undoManager?.redo()
        XCTAssertEqual(view.scene.elements[0].points[0].x, 20, accuracy: 0.001)

        view.undoManager?.undo()
        rotate(view,
               window: window,
               from: CGPoint(x: 90, y: 4),
               to: CGPoint(x: 140, y: 80))
        XCTAssertEqual(view.scene.elements[0].rotation, .pi / 2, accuracy: 0.02)
        view.undoManager?.undo()
        XCTAssertEqual(view.scene, initial)
        view.undoManager?.redo()
        XCTAssertEqual(view.scene.elements[0].rotation, .pi / 2, accuracy: 0.02)

        deleteSelection(in: view, window: window)
        XCTAssertTrue(view.scene.elements.isEmpty)
        view.undoManager?.undo()
        XCTAssertEqual(view.scene.elements.count, 1)
        view.undoManager?.redo()
        XCTAssertTrue(view.scene.elements.isEmpty)
        window.orderOut(nil)
    }

    func testMultiSelectionMovesAsOneUndoableOperation() {
        let first = Element(kind: .rectangle,
                            points: [Point(x: 40, y: 40), Point(x: 140, y: 120)])
        let second = Element(kind: .ellipse,
                             points: [Point(x: 200, y: 40), Point(x: 300, y: 120)])
        let initial = CanvasScene(elements: [first, second])
        let view = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(for: view)
        view.scene = initial
        view.tool = .select

        selectElement(at: CGPoint(x: 90, y: 80), in: view, window: window)
        clickElement(at: CGPoint(x: 250, y: 80), in: view, window: window, modifiers: [.shift])
        dragSelection(in: view,
                      window: window,
                      from: CGPoint(x: 90, y: 80),
                      to: CGPoint(x: 110, y: 95))

        XCTAssertEqual(view.scene.elements[0].points[0], Point(x: 60, y: 60))
        XCTAssertEqual(view.scene.elements[1].points[0], Point(x: 220, y: 60))
        view.undoManager?.undo()
        XCTAssertEqual(view.scene, initial)
        view.undoManager?.redo()
        XCTAssertEqual(view.scene.elements[1].points[1], Point(x: 320, y: 140))
        window.orderOut(nil)
    }

    func testCanvasTitleUsesRandomWordPairPrefix() {
        let title = CanvasTitle.dated(
            Date(timeIntervalSince1970: 0),
            adjective: "Cosmic",
            noun: "Ladle"
        )

        let separator = "Cosmic Ladle - "
        XCTAssertTrue(title.hasPrefix(separator))
        XCTAssertFalse(title.dropFirst(separator.count).isEmpty)
    }

    func testCanvasTitleUsesSortableDateFormat() throws {
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let title = CanvasTitle.dated(
            Date(timeIntervalSince1970: 0),
            adjective: "Cosmic",
            noun: "Ladle",
            dateFormat: .sortable,
            timeZone: utc
        )

        XCTAssertEqual(title, "Cosmic Ladle - 1970-01-01 00:00")
    }

    func testAutoTitleDateFormatPreferenceDefaultsToSystem() {
        let defaults = UserDefaults.standard
        let oldValue = defaults.object(forKey: CanvasPreferences.autoTitleDateFormatKey)
        defer {
            if let oldValue {
                defaults.set(oldValue, forKey: CanvasPreferences.autoTitleDateFormatKey)
            } else {
                defaults.removeObject(forKey: CanvasPreferences.autoTitleDateFormatKey)
            }
        }

        defaults.removeObject(forKey: CanvasPreferences.autoTitleDateFormatKey)
        XCTAssertEqual(CanvasPreferences.autoTitleDateFormat, .system)

        CanvasPreferences.autoTitleDateFormat = .sortable
        XCTAssertEqual(CanvasPreferences.autoTitleDateFormat, .sortable)
    }

    func testGalleryPreviewSizesAreCappedPerAspectRatio() {
        XCTAssertEqual(CanvasAspectRatio.portrait.galleryPreviewSize, CGSize(width: 150, height: 800.0 / 3.0))
        XCTAssertEqual(CanvasAspectRatio.square.galleryPreviewSize, CGSize(width: 190, height: 190))
        XCTAssertEqual(CanvasAspectRatio.standard.galleryPreviewSize, CGSize(width: 220, height: 165))
        XCTAssertEqual(CanvasAspectRatio.widescreen.galleryPreviewSize, CGSize(width: 240, height: 135))
    }

    func testGallerySelectAllButtonTogglesBackToNoSelection() {
        let ids = [UUID(), UUID(), UUID()]
        let selected = GallerySelection.togglingAll([], within: ids)

        XCTAssertEqual(selected, Set(ids))
        XCTAssertTrue(GallerySelection.togglingAll(selected, within: ids).isEmpty)
    }

    func testGalleryGridCreatesOnlyVisibleCards() {
        let counter = AppearanceCounter()
        let host = NSHostingController(rootView:
            ScrollView {
                GalleryGrid {
                    ForEach(0 ..< 1_000, id: \.self) { _ in
                        CountingGalleryCard(counter: counter)
                    }
                }
            }
        )
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
                              styleMask: [.titled],
                              backing: .buffered,
                              defer: false)
        window.contentViewController = host
        window.makeKeyAndOrderFront(nil)
        host.view.frame = window.contentView?.bounds ?? .zero
        host.view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
        defer { window.orderOut(nil) }

        XCTAssertGreaterThan(counter.count, 0)
        XCTAssertLessThan(counter.count, 1_000, "The gallery must not instantiate every card at once")
    }

    func testGalleryThumbnailDoesNotDecodeAgainWhenItsBodyUpdates() {
        var decodeCount = 0
        let thumbnail = GalleryThumbnail(data: Data([1])) { _ in
            decodeCount += 1
            return NSImage(size: NSSize(width: 1, height: 1))
        }

        _ = thumbnail.body
        _ = thumbnail.body

        XCTAssertEqual(decodeCount, 1, "Hover updates must reuse the already-decoded gallery thumbnail")
    }

    func testDocumentStoresItsCanvasAspectRatio() {
        let doc = CanvasDocument(title: "Wide",
                                 sceneData: SceneCodec.encode(CanvasScene()),
                                 aspectRatio: .widescreen)

        XCTAssertEqual(doc.aspectRatio, .widescreen)
    }

    func testThumbnailMatchesTheCanvasAspectRatio() {
        let portrait = Thumbnailer.png(for: CanvasScene(), aspectRatio: .portrait)
            .flatMap(NSImage.init(data:))
        let widescreen = Thumbnailer.png(for: CanvasScene(), aspectRatio: .widescreen)
            .flatMap(NSImage.init(data:))

        XCTAssertEqual(portrait?.size.width ?? 0, 270, accuracy: 0.5)
        XCTAssertEqual(portrait?.size.height ?? 0, 480, accuracy: 0.5)
        XCTAssertEqual(widescreen?.size.width ?? 0, 480, accuracy: 0.5)
        XCTAssertEqual(widescreen?.size.height ?? 0, 270, accuracy: 0.5)
    }

    func testCanvasPreferencesUsePortraitAndDiscardEmptyDefaults() {
        let defaults = UserDefaults.standard
        let oldAspectRatio = defaults.object(forKey: CanvasPreferences.defaultAspectRatioKey)
        let oldDiscardEmpty = defaults.object(forKey: CanvasPreferences.discardEmptyCanvasesKey)
        defer {
            if let oldAspectRatio {
                defaults.set(oldAspectRatio, forKey: CanvasPreferences.defaultAspectRatioKey)
            } else {
                defaults.removeObject(forKey: CanvasPreferences.defaultAspectRatioKey)
            }
            if let oldDiscardEmpty {
                defaults.set(oldDiscardEmpty, forKey: CanvasPreferences.discardEmptyCanvasesKey)
            } else {
                defaults.removeObject(forKey: CanvasPreferences.discardEmptyCanvasesKey)
            }
        }

        defaults.removeObject(forKey: CanvasPreferences.defaultAspectRatioKey)
        defaults.removeObject(forKey: CanvasPreferences.discardEmptyCanvasesKey)

        XCTAssertEqual(CanvasPreferences.defaultAspectRatio, .portrait)
        XCTAssertTrue(CanvasPreferences.discardEmptyCanvases)

        CanvasPreferences.defaultAspectRatio = .widescreen
        CanvasPreferences.discardEmptyCanvases = false

        XCTAssertEqual(CanvasPreferences.defaultAspectRatio, .widescreen)
        XCTAssertFalse(CanvasPreferences.discardEmptyCanvases)
    }

    private func pathSignature(_ path: CGPath) -> [String] {
        var signature: [String] = []
        path.applyWithBlock { element in
            let points = (0 ..< Self.pointCount(for: element.pointee.type)).map { index in
                let point = element.pointee.points[index]
                return "\(point.x),\(point.y)"
            }
            signature.append("\(element.pointee.type.rawValue):\(points.joined(separator: ";"))")
        }
        return signature
    }

    private static func pointCount(for type: CGPathElementType) -> Int {
        switch type {
        case .moveToPoint, .addLineToPoint: 1
        case .addQuadCurveToPoint: 2
        case .addCurveToPoint: 3
        case .closeSubpath: 0
        @unknown default: 0
        }
    }

    private func mouseEvent(_ type: NSEvent.EventType, at point: CGPoint, window: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(with: type,
                           location: point,
                           modifierFlags: [],
                           timestamp: 0,
                           windowNumber: window.windowNumber,
                           context: nil,
                           eventNumber: 0,
                           clickCount: 1,
                           pressure: 1)!
    }

    private func canvasView(in view: NSView) -> CanvasNSView? {
        (view as? CanvasNSView) ?? view.subviews.lazy.compactMap(canvasView(in:)).first
    }

    private func testWindow(for view: CanvasNSView) -> NSWindow {
        let window = NSWindow(contentRect: view.frame,
                              styleMask: [.titled],
                              backing: .buffered,
                              defer: false)
        window.contentView = view
        return window
    }

    private func selectElement(at point: CGPoint, in view: CanvasNSView, window: NSWindow) {
        clickElement(at: point, in: view, window: window)
    }

    private func clickElement(at point: CGPoint,
                              in view: CanvasNSView,
                              window: NSWindow,
                              modifiers: NSEvent.ModifierFlags = [],
                              clickCount: Int = 1) {
        view.mouseDown(with: mouseEvent(.leftMouseDown,
                                         at: windowPoint(for: point, in: view),
                                         window: window,
                                         modifiers: modifiers,
                                         clickCount: clickCount))
        view.mouseUp(with: mouseEvent(.leftMouseUp,
                                       at: windowPoint(for: point, in: view),
                                       window: window,
                                       modifiers: modifiers,
                                       clickCount: clickCount))
    }

    private func type(_ text: String, into editor: NSTextView) {
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    private func dragSelection(in view: CanvasNSView,
                               window: NSWindow,
                               from start: CGPoint,
                               to end: CGPoint) {
        view.mouseDown(with: mouseEvent(.leftMouseDown,
                                         at: windowPoint(for: start, in: view),
                                         window: window))
        view.mouseDragged(with: mouseEvent(.leftMouseDragged,
                                            at: windowPoint(for: end, in: view),
                                            window: window))
        view.mouseUp(with: mouseEvent(.leftMouseUp,
                                      at: windowPoint(for: end, in: view),
                                      window: window))
    }

    private func resize(_ view: CanvasNSView,
                        window: NSWindow,
                        from start: CGPoint,
                        to end: CGPoint) {
        dragSelection(in: view, window: window, from: start, to: end)
    }

    private func rotate(_ view: CanvasNSView,
                        window: NSWindow,
                        from start: CGPoint,
                        to end: CGPoint) {
        dragSelection(in: view, window: window, from: start, to: end)
    }

    private func deleteSelection(in view: CanvasNSView, window: NSWindow) {
        view.keyDown(with: NSEvent.keyEvent(with: .keyDown,
                                            location: .zero,
                                            modifierFlags: [],
                                            timestamp: 0,
                                            windowNumber: window.windowNumber,
                                            context: nil,
                                            characters: "",
                                            charactersIgnoringModifiers: "",
                                            isARepeat: false,
                                            keyCode: 51)!)
    }

    private func keyEvent(for window: NSWindow,
                          modifiers: NSEvent.ModifierFlags,
                          characters: String,
                          keyCode: UInt16) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown,
                         location: .zero,
                         modifierFlags: modifiers,
                         timestamp: 0,
                         windowNumber: window.windowNumber,
                         context: nil,
                         characters: characters,
                         charactersIgnoringModifiers: characters,
                         isARepeat: false,
                         keyCode: keyCode)!
    }

    private func windowPoint(for scenePoint: CGPoint, in view: CanvasNSView) -> CGPoint {
        CGPoint(x: scenePoint.x, y: view.bounds.height - scenePoint.y)
    }

    private func mouseEvent(_ type: NSEvent.EventType,
                            at point: CGPoint,
                            window: NSWindow,
                            modifiers: NSEvent.ModifierFlags = [],
                            clickCount: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(with: type,
                           location: point,
                           modifierFlags: modifiers,
                           timestamp: 0,
                           windowNumber: window.windowNumber,
                           context: nil,
                           eventNumber: 0,
                           clickCount: clickCount,
                           pressure: 1)!
    }

    private func testImageData() -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                   pixelsWide: 40,
                                   pixelsHigh: 40,
                                   bitsPerSample: 8,
                                   samplesPerPixel: 4,
                                   hasAlpha: true,
                                   isPlanar: false,
                                   colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0,
                                   bitsPerPixel: 0)!
        let context = NSGraphicsContext(bitmapImageRep: rep)!
        context.cgContext.setFillColor(RGBAColor(r: 0.2, g: 0.8, b: 0.4, a: 1).cgColor)
        context.cgContext.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        return rep.representation(using: .png, properties: [:])!
    }

    private func renderedPixels(for element: Element, width: Int, height: Int) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { storage in
            let context = CGContext(data: storage.baseAddress,
                                    width: width,
                                    height: height,
                                    bitsPerComponent: 8,
                                    bytesPerRow: width * 4,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            Renderer.draw(element, in: context)
        }
        return pixels
    }

    private func containsInk(_ pixels: [UInt8], width: Int, x: Int, y: Int) -> Bool {
        let radius = 3
        for sampleY in (y - radius) ... (y + radius) {
            for sampleX in (x - radius) ... (x + radius) {
                let alphaIndex = (sampleY * width + sampleX) * 4 + 3
                if pixels[alphaIndex] > 0 { return true }
            }
        }
        return false
    }
}

@MainActor
private final class CommandHostModel: ObservableObject {
    @Published var edit: StyleEdit?
    @Published var passes = 0
    var reportedScene: CanvasScene?
}

private struct CommandHost: View {
    @ObservedObject var model: CommandHostModel
    @State var scene: CanvasScene
    @State private var command: CanvasCommand?

    var body: some View {
        CanvasRepresentable(scene: scene,
                            tool: .select,
                            style: ElementStyle(),
                            toolShortcuts: .defaultValue,
                            command: command) { updated in
            scene = updated
            model.reportedScene = updated
        } onToolChange: { _ in
        } onSelectionChange: { _, _ in
        } onImageShadowChange: { _ in
        } onCurveChange: { _ in
        } onCommandHandled: {
            command = nil
        }
        .onChange(of: model.edit) { _, edit in
            command = edit.map(CanvasCommand.updateSelectionStyle)
        }
        .onChange(of: model.passes) { _, _ in }
    }
}

@MainActor
private final class AppearanceCounter {
    var count = 0

    func record() {
        count += 1
    }
}

private struct CountingGalleryCard: View {
    let counter: AppearanceCounter

    var body: some View {
        let _ = counter.record()
        Color.clear.frame(width: 240, height: 300)
    }
}

private final class FakeLaunchAtLoginService: LaunchAtLoginService {
    var status: SMAppService.Status
    var registerError: Error?
    var unregisterError: Error?
    private(set) var registerCallCount = 0
    private(set) var unregisterCallCount = 0

    init(status: SMAppService.Status) {
        self.status = status
    }

    func register() throws {
        registerCallCount += 1
        if let registerError { throw registerError }
        status = .enabled
    }

    func unregister() throws {
        unregisterCallCount += 1
        if let unregisterError { throw unregisterError }
        status = .notRegistered
    }

    func openSystemSettingsLoginItems() {}
}
