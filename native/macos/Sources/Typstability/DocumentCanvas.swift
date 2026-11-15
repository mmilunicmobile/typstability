import AppKit
import PDFKit
import SwiftUI

struct DocumentCanvas: NSViewRepresentable {
    @ObservedObject var workspace: Workspace
    let fitRequest: Int

    func makeNSView(context: Context) -> PageScrollView {
        PageScrollView(workspace: workspace)
    }

    func updateNSView(_ view: PageScrollView, context: Context) {
        view.update(fitRequest: fitRequest)
    }
}

final class PageScrollView: NSScrollView {
    private unowned let workspace: Workspace
    private let projectId: String?
    private let canvas: PageCanvasView
    private var scrollObserver: NSObjectProtocol?
    private var zoomObserver: NSObjectProtocol?
    private var lastViewport = CGSize.zero
    private var lastFit = -1
    private var lastJump = -1
    private var applyingZoom = false
    private var viewportSyncQueued = false

    init(workspace: Workspace) {
        self.workspace = workspace
        projectId = workspace.project?.id
        canvas = PageCanvasView(workspace: workspace)
        super.init(frame: .zero)
        documentView = canvas
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        drawsBackground = true
        backgroundColor = .windowBackgroundColor
        allowsMagnification = true
        minMagnification = 0.1
        maxMagnification = 5
        contentView.postsBoundsChangedNotifications = true
        scrollObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                                                               object: contentView, queue: nil) { [weak self] _ in
            self?.scrollChanged()
        }
        zoomObserver = NotificationCenter.default.addObserver(forName: NSScrollView.didEndLiveMagnifyNotification,
                                                             object: self, queue: nil) { [weak self] _ in
            self?.scrollChanged()
        }
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        scrollChanged()
    }

    deinit {
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
        if let zoomObserver { NotificationCenter.default.removeObserver(zoomObserver) }
    }

    override func layout() {
        super.layout()
        let viewport = bounds.size
        guard viewport.width > 1, viewport != lastViewport else { return }
        lastViewport = viewport
        fit()
    }

    func update(fitRequest: Int) {
        canvas.layoutPages(width: contentView.bounds.width)
        if lastFit != fitRequest {
            lastFit = fitRequest
            fit()
        } else if !applyingZoom, abs(magnification - workspace.zoom) > 0.005 {
            let visible = documentVisibleRect
            setMagnification(workspace.zoom, centeredAt: CGPoint(x: visible.midX, y: visible.midY))
        }
        if lastJump != workspace.pageJumpVersion {
            lastJump = workspace.pageJumpVersion
            if let id = workspace.pageJump, let rect = canvas.frameForPage(id) {
                contentView.scroll(to: CGPoint(x: contentView.bounds.minX, y: max(0, rect.minY - 14)))
                reflectScrolledClipView(contentView)
            }
        }
        canvas.updateDrawing()
        queueViewportSync()
    }

    private func fit() {
        guard let widest = workspace.document?.pages.map(\.width).max(), contentSize.width > 1 else { return }
        let zoom = max(minMagnification, min(1, (contentSize.width - 44) / widest))
        let center = CGPoint(x: documentVisibleRect.midX, y: documentVisibleRect.midY)
        applyingZoom = true
        if abs(zoom - magnification) > 0.005 { setMagnification(zoom, centeredAt: center) }
        canvas.layoutPages(width: contentView.bounds.width)
        scrollChanged()
    }

    override func scrollWheel(with event: NSEvent) {
        guard event.modifierFlags.contains(.control), event.scrollingDeltaY != 0 else {
            super.scrollWheel(with: event)
            return
        }
        let point = canvas.convert(event.locationInWindow, from: nil)
        let limit = max(minMagnification, min(maxMagnification, magnification * exp(event.scrollingDeltaY / 100)))
        setMagnification(limit, centeredAt: point)
        scrollChanged()
    }

    private func scrollChanged() {
        queueViewportSync()
    }

    private func queueViewportSync() {
        guard !viewportSyncQueued else { return }
        viewportSyncQueued = true
        // Clip-view notifications also fire inside SwiftUI's update pass.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.viewportSyncQueued = false
            guard self.window != nil, let projectId = self.projectId, self.workspace.project?.id == projectId else { return }
            self.canvas.layoutPages(width: self.contentView.bounds.width)
            self.applyingZoom = false
            if abs(self.workspace.zoom - self.magnification) > 0.005 {
                self.workspace.zoom = self.magnification
            }
            if let page = self.canvas.pageNearest(self.documentVisibleRect.midY) {
                self.workspace.setActivePage(page)
            }
            self.workspace.updatePreviewViewport(self.canvas.previewViewport(self.documentVisibleRect), projectId: projectId)
        }
    }
}

private final class PageCanvasView: NSView {
    private enum Mode { case text, move, resize, draw, erase }
    private enum Corner: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight
        var left: Bool { self == .topLeft || self == .bottomLeft }
        var top: Bool { self == .topLeft || self == .topRight }
        func position(_ rect: CGRect) -> CGPoint {
            CGPoint(x: left ? rect.minX : rect.maxX, y: top ? rect.minY : rect.maxY)
        }
    }

    private struct Gesture {
        let id = UUID()
        let mode: Mode
        let sourcePageId: String
        let start: CGPoint
        var pageId: String
        var element: Element?
        var frame = CGRect.zero
        var corner: Corner?
        var points: [DocumentPoint] = []
        var erased: Set<String> = []
        var guides = Guides()
        var moved = false
    }

    private struct VisualElement: Equatable {
        let element: Element
        let artworkId: UUID?
        let hasError: Bool
        let hasSource: Bool
    }

    private unowned let workspace: Workspace
    private let renderer = PageRenderer()
    private var frames: [(id: String, frame: CGRect)] = []
    private var sizes: [(String, Double, Double)] = []
    private var layoutWidth = 0.0
    private var gesture: Gesture?
    private var resizedPreview: Preview?
    private var drawnElements: [String: [VisualElement]] = [:]
    private var drawnSelection: Selection?
    private var drawnGrid = false
    private var cursorTool: CanvasTool?

    init(workspace: Workspace) {
        self.workspace = workspace
        super.init(frame: .zero)
        registerForDraggedTypes([.fileURL])
        setAccessibilityElement(true)
        setAccessibilityLabel("Document canvas")
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private var viewScale: Double { Double(enclosingScrollView?.magnification ?? 1) }
    private var previewDensity: Double {
        let target = viewScale * Double(window?.backingScaleFactor ?? 2)
        let densities: [Double] = [0.35, 0.5, 0.75, 1, 1.5, 2, 2.5, 3, 4, 6, 8, 10]
        return densities.first(where: { $0 >= target }) ?? target
    }

    func previewViewport(_ visible: CGRect) -> PreviewViewport {
        let pages = frames.compactMap { id, frame -> PreviewViewport.VisiblePage? in
            let intersection = frame.intersection(visible)
            guard !intersection.isEmpty else { return nil }
            return .init(id: id, rect: intersection.offsetBy(dx: -frame.minX, dy: -frame.minY))
        }
        return PreviewViewport(pages: pages, density: previewDensity)
    }

    func frameForPage(_ id: String) -> CGRect? { frames.first(where: { $0.id == id })?.frame }

    func pageNearest(_ y: Double) -> String? {
        frames.min { abs($0.frame.midY - y) < abs($1.frame.midY - y) }?.id
    }

    func layoutPages(width: Double) {
        let pages = workspace.document?.pages ?? []
        let nextSizes = pages.map { ($0.id, $0.width, $0.height) }
        guard abs(layoutWidth - width) > 0.5 || !sizes.elementsEqual(nextSizes, by: ==) else { return }
        let widest = max(width, (pages.map(\.width).max() ?? 0) + 44)
        var y = 22.0
        frames = pages.map { page in
            let rect = CGRect(x: (widest - page.width) / 2, y: y, width: page.width, height: page.height)
            y += page.height + 24
            return (page.id, rect)
        }
        layoutWidth = width
        sizes = nextSizes
        setFrameSize(CGSize(width: widest, height: y))
        needsDisplay = true
    }

    func updateDrawing() {
        if cursorTool != workspace.tool {
            cursorTool = workspace.tool
            window?.invalidateCursorRects(for: self)
        }
        if drawnSelection != workspace.selection || drawnGrid != workspace.showGrid {
            drawnSelection = workspace.selection
            drawnGrid = workspace.showGrid
            needsDisplay = true
        }
        guard let pages = workspace.document?.pages else { return }
        var current: [String: [VisualElement]] = [:]
        for (index, item) in frames.enumerated() where item.frame.intersects(visibleRect) {
            guard pages.indices.contains(index), pages[index].id == item.id else { continue }
            let visual = pages[index].elements.map { element in
                var rendered = element
                rendered.source = nil
                let preview = workspace.previews[element.id]
                return VisualElement(element: rendered, artworkId: preview?.artwork?.id,
                                     hasError: preview?.hasErrors == true, hasSource: hasTypstContents(element))
            }
            current[item.id] = visual
            guard let previous = drawnElements[item.id], previous.count == visual.count else {
                setNeedsDisplay(item.frame)
                continue
            }
            for (before, after) in zip(previous, visual) where before != after {
                guard before.element.id == after.element.id, after.element.kind != .stroke else {
                    setNeedsDisplay(item.frame)
                    break
                }
                let region = before.element.frame.union(after.element.frame).insetBy(dx: -6 / viewScale, dy: -6 / viewScale)
                setNeedsDisplay(region.offsetBy(dx: item.frame.minX, dy: item.frame.minY))
            }
        }
        drawnElements = current
    }

    override func resetCursorRects() {
        let cursor: NSCursor
        switch workspace.tool {
        case .select: cursor = .arrow
        case .text, .draw, .erase: cursor = .crosshair
        }
        addCursorRect(visibleRect, cursor: cursor)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, let document = workspace.document else { return }
        for (index, item) in frames.enumerated() where item.frame.insetBy(dx: -6, dy: -6).intersects(dirtyRect) {
            guard document.pages.indices.contains(index), document.pages[index].id == item.id else { continue }
            let page = document.pages[index]
            let rect = item.frame
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -1), blur: 4, color: NSColor.black.withAlphaComponent(0.21).cgColor)
            context.setFillColor(NSColor.white.cgColor)
            context.fill(rect)
            context.restoreGState()

            context.saveGState()
            context.clip(to: rect)
            context.translateBy(x: rect.minX, y: rect.minY)
            let localRect = CGRect(origin: .zero, size: rect.size)
            let active = gesture?.pageId == item.id ? gesture : nil
            let hidesOriginal = gesture?.mode == .move || gesture?.mode == .resize
            let hidden = hidesOriginal && gesture?.sourcePageId == item.id ? gesture?.element?.id : nil
            let erased = active?.erased ?? []
            renderer.draw(page, original: workspace.original, previews: workspace.previews, in: context,
                          ignoring: erased, hidden: hidden, outlines: true, scale: viewScale)
            if workspace.showGrid { drawGrid(context, in: localRect) }
            if let active {
                switch active.mode {
                case .text:
                    drawOutline(active.frame, in: context, handles: false)
                case .move, .resize:
                    if var element = active.element {
                        element.frame = active.frame
                        let preview = resizedPreview ?? workspace.previews[element.id]
                        renderer.draw(element, preview: preview, in: context, outlines: true, scale: viewScale)
                        drawOutline(active.frame, in: context, handles: true)
                    }
                case .draw:
                    renderer.draw(Element(kind: .stroke, points: active.points, radius: workspace.penRadius,
                                          color: NSColor(workspace.penColor).rgbHex),
                                  preview: nil, in: context, outlines: false, scale: viewScale)
                case .erase:
                    break
                }
                drawGuides(active.guides, in: context, bounds: localRect)
            } else if gesture == nil, workspace.selection?.pageId == item.id, let selected = workspace.selected {
                drawOutline(selected.frame, in: context, handles: true)
            }
            context.restoreGState()
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        guard let pageId = hitPage(point), let page = page(pageId),
              let pageFrame = frameForPage(pageId) else { return }
        workspace.setActivePage(pageId)
        let local = CGPoint(x: point.x - pageFrame.minX, y: point.y - pageFrame.minY)
        let hit = page.elements.reversed().first { $0.kind != .stroke && $0.frame.contains(local) }
        switch workspace.tool {
        case .text:
            gesture = Gesture(mode: .text, sourcePageId: pageId, start: local,
                              pageId: pageId, element: hit?.kind == .typst ? hit : nil)
        case .select:
            if workspace.selection?.pageId == pageId, let element = workspace.selected,
               let corner = Corner.allCases.first(where: { corner in
                   let p = corner.position(element.frame)
                   return hypot(local.x - p.x, local.y - p.y) <= 8 / viewScale
               }) {
                gesture = Gesture(mode: .resize, sourcePageId: pageId, start: local,
                                  pageId: pageId, element: element, frame: element.frame, corner: corner)
            } else if let hit {
                let focus = hit.kind == .typst && (event.clickCount > 1 || hit.source?.isEmpty != false)
                workspace.select(pageId: pageId, element: hit, focus: focus)
                if hit.kind == .typst && event.clickCount > 1 { return }
                gesture = Gesture(mode: .move, sourcePageId: pageId, start: local,
                                  pageId: pageId, element: hit, frame: hit.frame)
            } else {
                workspace.select(pageId: pageId, element: nil)
            }
        case .draw:
            workspace.select(pageId: pageId, element: nil)
            gesture = Gesture(mode: .draw, sourcePageId: pageId, start: local,
                              pageId: pageId, points: [DocumentPoint(local)])
        case .erase:
            workspace.select(pageId: pageId, element: nil)
            gesture = Gesture(mode: .erase, sourcePageId: pageId, start: local,
                              pageId: pageId, points: [DocumentPoint(local)],
                              erased: erased(page: page, at: local, from: local))
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard var draft = gesture else { return }
        _ = autoscroll(with: event)
        let point = convert(event.locationInWindow, from: nil)
        draft.pageId = draft.mode == .move ? (hitPage(point) ?? draft.sourcePageId) : draft.sourcePageId
        guard let page = page(draft.pageId), let rect = frameForPage(draft.pageId) else { return }
        let local = CGPoint(x: point.x - rect.minX, y: point.y - rect.minY)
        let bounded = CGPoint(x: max(0, min(page.width, local.x)), y: max(0, min(page.height, local.y)))
        draft.moved = true
        let shouldSnap = workspace.snap && !event.modifierFlags.contains(.option)
        switch draft.mode {
        case .text:
            let start = draft.start
            draft.frame = CGRect(x: min(start.x, bounded.x), y: min(start.y, bounded.y),
                                 width: abs(start.x - bounded.x), height: abs(start.y - bounded.y))
            (draft.frame, draft.guides) = align(draft.frame, on: page, enabled: shouldSnap, excluding: nil)
        case .move:
            guard let element = draft.element else { return }
            let offset = CGPoint(x: draft.start.x - element.frame.minX, y: draft.start.y - element.frame.minY)
            draft.frame = CGRect(origin: CGPoint(x: local.x - offset.x, y: local.y - offset.y), size: element.frame.size)
            (draft.frame, draft.guides) = align(draft.frame, on: page, enabled: shouldSnap, excluding: element.id)
        case .resize:
            guard var element = draft.element, let corner = draft.corner else { return }
            draft.frame = resize(element.frame, corner: corner, point: bounded, page: page,
                                 locked: event.modifierFlags.contains(.shift))
            if element.kind == .typst {
                element.frame = draft.frame
                let request = element.compileRequest(prelude: workspace.document?.prelude ?? "")
                let gestureId = draft.id
                workspace.temporaryPreview(request, density: previewDensity, gesture: gestureId) { [weak self] preview in
                    guard let self, self.gesture?.id == gestureId else { return }
                    self.resizedPreview = preview
                    self.needsDisplay = true
                }
            }
        case .draw:
            draft.points.append(DocumentPoint(bounded))
        case .erase:
            draft.erased.formUnion(erased(page: page, at: bounded, from: draft.points.last?.cgPoint ?? bounded))
            draft.points = [DocumentPoint(bounded)]
        }
        gesture = draft
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let draft = gesture else { return }
        gesture = nil
        resizedPreview = nil
        workspace.endTemporaryPreview()
        switch draft.mode {
        case .text:
            if draft.frame.width >= 1 / viewScale, draft.frame.height >= 1 / viewScale {
                workspace.addText(draft.frame, to: draft.pageId)
            } else if let element = draft.element {
                workspace.select(pageId: draft.pageId, element: element, focus: true)
            }
        case .move, .resize:
            if draft.moved, var element = draft.element {
                element.frame = draft.frame
                workspace.move(element, from: draft.sourcePageId, to: draft.pageId)
            }
        case .draw:
            let ink = Element(kind: .stroke, points: draft.points, radius: workspace.penRadius,
                              color: NSColor(workspace.penColor).rgbHex)
            workspace.append(ink, to: draft.pageId)
        case .erase:
            workspace.erase(draft.erased, on: draft.pageId)
        }
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           workspace.selection != nil {
            let step = event.modifierFlags.contains(.shift) ? 10.0 : 1.0
            switch event.keyCode {
            case 123: workspace.nudge(dx: -step, dy: 0); return
            case 124: workspace.nudge(dx: step, dy: 0); return
            case 125: workspace.nudge(dx: 0, dy: step); return
            case 126: workspace.nudge(dx: 0, dy: -step); return
            case 51, 117: workspace.deleteSelected(); return
            case 36:
                if let selection = workspace.selection, let element = workspace.selected, element.kind == .typst {
                    workspace.select(pageId: selection.pageId, element: element, focus: true)
                    return
                }
            default: break
            }
        }
        super.keyDown(with: event)
    }

    @objc func paste(_ sender: Any?) { _ = workspace.pasteImage() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        files(sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = files(sender)
        guard !urls.isEmpty else { return false }
        let point = convert(sender.draggingLocation, from: nil)
        if let id = hitPage(point), let rect = frameForPage(id) {
            workspace.addImages(urls: urls, pageId: id, at: CGPoint(x: point.x - rect.minX, y: point.y - rect.minY))
        } else { workspace.addImages(urls: urls) }
        return true
    }

    private func files(_ sender: NSDraggingInfo) -> [URL] {
        let imageExtensions: Set<String> = ["png", "jpeg", "jpg", "gif", "webp"]
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { imageExtensions.contains($0.pathExtension.lowercased()) }
    }

    private func hitPage(_ point: CGPoint) -> String? { frames.first(where: { $0.frame.contains(point) })?.id }
    private func page(_ id: String) -> Page? { workspace.document?.pages.first(where: { $0.id == id }) }

    private func drawGrid(_ context: CGContext, in bounds: CGRect) {
        context.setStrokeColor(NSColor(srgbRed: 0.28, green: 0.38, blue: 0.49, alpha: 0.2).cgColor)
        context.setLineWidth(0.5 / viewScale)
        let visible = bounds.intersection(context.boundingBoxOfClipPath)
        guard !visible.isNull else { return }
        for x in stride(from: floor(visible.minX / 12) * 12, to: visible.maxX, by: 12) {
            context.move(to: CGPoint(x: x, y: visible.minY))
            context.addLine(to: CGPoint(x: x, y: visible.maxY))
        }
        for y in stride(from: floor(visible.minY / 12) * 12, to: visible.maxY, by: 12) {
            context.move(to: CGPoint(x: visible.minX, y: y))
            context.addLine(to: CGPoint(x: visible.maxX, y: y))
        }
        context.strokePath()
    }

    private func drawOutline(_ rect: CGRect, in context: CGContext, handles: Bool) {
        context.setStrokeColor(NSColor.controlAccentColor.cgColor)
        context.setLineWidth(1.5 / viewScale)
        context.stroke(rect)
        guard handles else { return }
        let radius = 3.5 / viewScale
        for corner in Corner.allCases {
            let point = corner.position(rect)
            let handle = CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius)
            context.setFillColor(NSColor.white.cgColor)
            context.fillEllipse(in: handle)
            context.strokeEllipse(in: handle)
        }
    }

    private func drawGuides(_ guides: Guides, in context: CGContext, bounds: CGRect) {
        context.setStrokeColor(NSColor.systemPink.cgColor)
        context.setLineWidth(1 / viewScale)
        if let x = guides.x {
            context.move(to: CGPoint(x: x, y: bounds.minY))
            context.addLine(to: CGPoint(x: x, y: bounds.maxY))
        }
        if let y = guides.y {
            context.move(to: CGPoint(x: bounds.minX, y: y))
            context.addLine(to: CGPoint(x: bounds.maxX, y: y))
        }
        context.strokePath()
    }

    private func align(_ frame: CGRect, on page: Page, enabled: Bool, excluding id: String?) -> (CGRect, Guides) {
        guard enabled else { return (constrained(frame, to: page), Guides()) }
        let neighbors = page.elements.filter { $0.kind != .stroke && $0.id != id }.map(\.frame)
        var xs: [Double] = [0, page.width / 2, page.width]
        var ys: [Double] = [0, page.height / 2, page.height]
        for neighbor in neighbors {
            xs.append(contentsOf: [Double(neighbor.minX), Double(neighbor.midX), Double(neighbor.maxX)])
            ys.append(contentsOf: [Double(neighbor.minY), Double(neighbor.midY), Double(neighbor.maxY)])
        }
        let x = snap(position: frame.minX, length: frame.width, limit: page.width, targets: xs)
        let y = snap(position: frame.minY, length: frame.height, limit: page.height, targets: ys)
        return (CGRect(x: x.value, y: y.value, width: frame.width, height: frame.height), Guides(x: x.guide, y: y.guide))
    }

    private func snap(position: Double, length: Double, limit: Double, targets: [Double]) -> (value: Double, guide: Double?) {
        var movement = (position / 12).rounded() * 12 - position
        var guide: Double?
        for target in targets {
            for edge in [position, position + length / 2, position + length] {
                let delta = target - edge
                if abs(delta) <= min(abs(movement), 6 / viewScale) {
                    guide = target
                    movement = delta
                }
            }
        }
        let raw = position + movement
        let bounded = max(0, min(limit - length, raw))
        return (bounded, bounded == raw ? guide : nil)
    }

    private func resize(_ frame: CGRect, corner: Corner, point: CGPoint, page: Page, locked: Bool) -> CGRect {
        let anchorX = corner.left ? frame.maxX : frame.minX
        let anchorY = corner.top ? frame.maxY : frame.minY
        let minimum = 1 / viewScale
        var width = max(minimum, corner.left ? anchorX - point.x : point.x - anchorX)
        var height = max(minimum, corner.top ? anchorY - point.y : point.y - anchorY)
        if locked, frame.width > 0, frame.height > 0 {
            let maxWidth = corner.left ? anchorX : page.width - anchorX
            let maxHeight = corner.top ? anchorY : page.height - anchorY
            let ratio = max(0.001, min(maxWidth / frame.width, maxHeight / frame.height,
                                      max(width / frame.width, height / frame.height)))
            width = frame.width * ratio
            height = frame.height * ratio
        }
        return CGRect(x: corner.left ? anchorX - width : anchorX, y: corner.top ? anchorY - height : anchorY,
                      width: width, height: height)
    }

    private func erased(page: Page, at point: CGPoint, from start: CGPoint) -> Set<String> {
        let radius = max(1, workspace.eraserRadius)
        let samples = min(128, max(1, Int(ceil(hypot(start.x - point.x, start.y - point.y) / radius))))
        return Set(page.elements.compactMap { element in
            guard element.kind == .stroke, let points = element.points, let first = points.first else { return nil }
            let strokeRadius = (element.radius ?? 1) + radius
            for sample in 0...samples {
                let ratio = Double(sample) / Double(samples)
                let local = CGPoint(x: start.x + (point.x - start.x) * ratio, y: start.y + (point.y - start.y) * ratio)
                if distance(local, first.cgPoint, first.cgPoint) <= strokeRadius { return element.id }
                for (a, b) in zip(points, points.dropFirst()) {
                    if distance(local, a.cgPoint, b.cgPoint) <= strokeRadius { return element.id }
                }
            }
            return nil
        })
    }

    private func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> Double {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let square = dx * dx + dy * dy
        if square == 0 { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / square))
        return hypot(a.x + t * dx - p.x, a.y + t * dy - p.y)
    }

    private struct Guides { var x: Double?; var y: Double? }
}

final class PageRenderer {
    private let images = NSCache<NSString, NSImage>()

    init() { images.totalCostLimit = 96 * 1024 * 1024 }

    func draw(_ page: Page, original: PDFDocument?, previews: [String: Preview], in context: CGContext,
              ignoring: Set<String> = [], hidden: String? = nil, outlines: Bool = false, scale: Double = 1) {
        if let source = page.sourceIndex.flatMap({ original?.page(at: $0) }) {
            drawPDF(source, in: CGRect(x: 0, y: 0, width: page.width, height: page.height), context: context)
        }
        let clip = context.boundingBoxOfClipPath
        for element in page.elements where element.id != hidden && !ignoring.contains(element.id)
            && (element.kind == .stroke || element.frame.insetBy(dx: -1, dy: -1).intersects(clip)) {
            draw(element, preview: previews[element.id], in: context, outlines: outlines, scale: scale)
        }
    }

    func draw(_ element: Element, preview: Preview?, in context: CGContext, outlines: Bool, scale: Double) {
        switch element.kind {
        case .image:
            let key = element.id as NSString
            let image: NSImage
            if let cached = images.object(forKey: key) { image = cached }
            else if let bytes = element.imageData, let decoded = NSImage(data: bytes) {
                image = decoded
                let cost = min(96 * 1024 * 1024, Double(decoded.size.width * decoded.size.height * 4))
                images.setObject(decoded, forKey: key, cost: Int(cost))
            } else { return }
            let crop = element.crop?.rect ?? CGRect(x: 0, y: 0, width: 1, height: 1)
            let source = CGRect(x: crop.minX * image.size.width, y: (1 - crop.maxY) * image.size.height,
                                width: crop.width * image.size.width, height: crop.height * image.size.height)
            image.draw(in: element.frame, from: source, operation: .sourceOver, fraction: 1, respectFlipped: true,
                       hints: [.interpolation: NSImageInterpolation.high])
        case .typst:
            if let artwork = preview?.artwork {
                context.saveGState()
                context.clip(to: element.frame)
                let rect = CGRect(origin: element.frame.origin, size: artwork.size)
                switch artwork.contents {
                case .bitmap(let image):
                    context.translateBy(x: rect.minX, y: rect.maxY)
                    context.scaleBy(x: 1, y: -1)
                    context.interpolationQuality = .low
                    context.draw(image, in: CGRect(origin: .zero, size: rect.size))
                case .vector(let document, _):
                    if let page = document.page(at: 0) { drawPDF(page, in: rect, context: context) }
                }
                context.restoreGState()
            }
            let hasError = preview?.hasErrors == true
            if outlines, preview?.artwork == nil || !hasTypstContents(element) || hasError {
                context.saveGState()
                context.setLineDash(phase: 0, lengths: [4 / scale, 3 / scale])
                context.setLineWidth(1 / scale)
                context.setStrokeColor((hasError ? NSColor.systemRed : NSColor.systemGray).cgColor)
                context.stroke(element.frame)
                context.restoreGState()
            }
        case .stroke:
            guard let points = element.points, let first = points.first else { return }
            let color = NSColor(rgbHex: element.color ?? "#252525").cgColor
            let radius = element.radius ?? 2
            if points.count == 1 {
                context.setFillColor(color)
                context.fillEllipse(in: CGRect(x: first.x - radius, y: first.y - radius, width: radius * 2, height: radius * 2))
            } else {
                context.setLineWidth(radius * 2)
                context.setLineJoin(.round)
                context.setLineCap(.round)
                context.setStrokeColor(color)
                context.move(to: first.cgPoint)
                for point in points.dropFirst() { context.addLine(to: point.cgPoint) }
                context.strokePath()
            }
        }
    }

    private func drawPDF(_ pdf: PDFPage, in rect: CGRect, context: CGContext) {
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        let bounds = pdf.bounds(for: .cropBox)
        let rotated = abs(pdf.rotation % 180) == 90
        let natural = rotated ? CGSize(width: bounds.height, height: bounds.width) : bounds.size
        if natural.width > 0, natural.height > 0 {
            context.scaleBy(x: rect.width / natural.width, y: rect.height / natural.height)
        }
        pdf.draw(with: .cropBox, to: context)
        context.restoreGState()
    }
}

private func hasTypstContents(_ element: Element) -> Bool {
    element.source?.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) } == true
}

struct PageThumbnail: NSViewRepresentable {
    let page: Page
    let pdf: PDFDocument?
    let previews: [String: Preview]

    func makeNSView(context: Context) -> ThumbnailView { ThumbnailView() }
    func updateNSView(_ view: ThumbnailView, context: Context) {
        view.page = page
        view.pdf = pdf
        view.previews = previews
        view.needsDisplay = true
    }
}

final class ThumbnailView: NSView {
    private let renderer = PageRenderer()
    var page: Page?
    var pdf: PDFDocument?
    var previews: [String: Preview] = [:]
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: CGRect) {
        guard let page, let context = NSGraphicsContext.current?.cgContext else { return }
        let ratio = min(bounds.width / page.width, bounds.height / page.height)
        let width = ratio * page.width
        let height = ratio * page.height
        let rect = CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
        context.saveGState()
        context.setFillColor(NSColor.white.cgColor)
        context.fill(rect)
        context.clip(to: rect)
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: ratio, y: ratio)
        renderer.draw(page, original: pdf, previews: previews, in: context)
        context.restoreGState()
    }
}
