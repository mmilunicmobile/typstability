import AppKit
import ImageIO
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

final class Workspace: ObservableObject {
    @Published private(set) var project: LocalProject?
    @Published private(set) var projects: [ProjectSummary] = []
    @Published private(set) var previews: [String: Preview] = [:]
    @Published private(set) var stylesPreview: Preview?
    @Published private(set) var saveStatus = "Saved"
    @Published private(set) var busy = false
    @Published var failure: String?
    @Published var tool: CanvasTool = .select
    @Published private(set) var selection: Selection?
    @Published private(set) var activePageId: String?
    @Published private(set) var pageJump: String?
    @Published private(set) var pageJumpVersion = 0
    @Published private(set) var editorFocusVersion = 0
    @Published var showingStyles = false {
        didSet { if oldValue != showingStyles { schedulePreviews() } }
    }
    @Published var showPages = true
    @Published var showInspector = true
    @Published var penColor = Color(nsColor: NSColor(rgbHex: "#252525"))
    @Published var penRadius = 2.0
    @Published var eraserRadius = 10.0
    @Published var zoom = 1.0
    @Published var showGrid = UserDefaults.standard.bool(forKey: "showGrid") {
        didSet { UserDefaults.standard.set(showGrid, forKey: "showGrid") }
    }
    @Published var snap = UserDefaults.standard.bool(forKey: "snap") {
        didSet { UserDefaults.standard.set(snap, forKey: "snap") }
    }
    @Published private(set) var agentSocket: String?
    private var agentServer: AgentServer?
    private var agentSession: UUID?

    private let library = Library()
    private let saveQueue = DispatchQueue(label: "Typstability.save", qos: .utility)
    private lazy var previewQueue: PreviewQueue = {
        let queue = PreviewQueue(render: Engine.render)
        queue.onResult = { [weak self] job, preview in self?.receivePreview(preview, for: job) }
        return queue
    }()
    private let fileQueue = DispatchQueue(label: "Typstability.files", qos: .userInitiated)
    private var saveJob: DispatchWorkItem?
    private var viewport: PreviewViewport?
    private var thumbnailPages: Set<String> = []
    private var requestedBoxes: [String: PreviewJob] = [:]
    private var requestedStyles: PreviewJob?
    private var draft: (job: PreviewJob, receive: (Preview) -> Void)?
    private var finishedDraft: (job: PreviewJob, preview: Preview)?
    private var cachedBytes = 0
    private var previewRecency: [String] = []
    private var dirty = false
    private var undoHistory: [EditorDocument] = []
    private var redoHistory: [EditorDocument] = []
    private var editingGroup: String?
    private var editTime = Date.distantPast
    private(set) var revision = 0
    private(set) var original: PDFDocument?

    init() { refresh() }

    var document: EditorDocument? { project?.document }
    var activePage: Page? { document?.pages.first(where: { $0.id == activePageId }) }
    var canUndo: Bool { !undoHistory.isEmpty }
    var canRedo: Bool { !redoHistory.isEmpty }
    var selected: Element? {
        guard let selection else { return nil }
        return document?.pages.first(where: { $0.id == selection.pageId })?
            .elements.first(where: { $0.id == selection.elementId })
    }

    func refresh() {
        fileQueue.async { [weak self, library] in
            do {
                let result = try library.summaries()
                DispatchQueue.main.async {
                    self?.projects = result.projects
                    if result.skipped > 0 {
                        self?.failure = "Some local projects could not be read. Their files are still in the project library."
                    }
                }
            } catch {
                DispatchQueue.main.async { self?.report(error) }
            }
        }
    }

    func report(_ error: Error) { failure = error.localizedDescription }

    func open(_ id: String) {
        guard flush() else { return }
        background({ [library] in try library.read(id) }, complete: load)
    }

    func newDocument(name: String = "Untitled") {
        guard flush() else { return }
        create(EditorDocument(name: cleanName(name)))
    }

    func importFile(_ url: URL) {
        guard flush() else { return }
        background({
            let bytes = try Data(contentsOf: url)
            let project: PortableProject
            if url.pathExtension.lowercased() == "typstability" {
                let portable = try JSONDecoder().decode(PortableProject.self, from: bytes)
                project = try Engine.call("projectValidate", ProjectInput(project: portable))
            } else {
                project = try Engine.call("pdfImport", PDFInput(pdf: bytes, name: url.lastPathComponent))
            }
            return project.document
        }, complete: create)
    }

    func chooseImport(_ allowed: [UTType] = [.pdf, .typstability]) {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = allowed
        show(picker) { [weak self] in
            if let url = picker.url { self?.importFile(url) }
        }
    }

    func rename(_ id: String, to name: String) {
        if project?.id == id {
            edit { $0.name = cleanName(name) }
            return
        }
        changeLibrary { library in
            var item = try library.read(id)
            item.document.name = cleanName(name)
            item.document.updatedAt = timestamp()
            try library.write(item)
        }
    }

    func duplicate(_ id: String) {
        changeLibrary { library in
            var document = try library.read(id).document
            document.name += " Copy"
            document.updatedAt = timestamp()
            try library.write(LocalProject(document: document))
        }
    }

    func delete(_ id: String) { changeLibrary { try $0.remove(id) } }

    func closeProject() {
        guard flush() else { return }
        stopAgent()
        resetPreviews()
        project = nil
        original = nil
        selection = nil
        refresh()
    }

    func export(pdf: Bool) {
        guard let document, !busy else { return }
        let picker = NSSavePanel()
        picker.allowedContentTypes = pdf ? [.pdf] : [.typstability]
        let baseName = document.name.replacingOccurrences(of: "/", with: "_")
        let extensionName = pdf ? "pdf" : "typstability"
        picker.nameFieldStringValue = baseName.lowercased().hasSuffix(".\(extensionName)")
            ? baseName
            : "\(baseName).\(extensionName)"
        picker.canCreateDirectories = true
        show(picker) { [weak self] in
            guard let self, let url = picker.url else { return }
            self.background({
                let portable = PortableProject(document: document)
                let data: Data = pdf
                    ? try Engine.call("pdfExport", ProjectInput(project: portable))
                    : try JSONEncoder().encode(portable)
                try data.write(to: url, options: .atomic)
            }, complete: { _ in })
        }
    }

    func edit(group: String? = nil, _ transform: (inout EditorDocument) throws -> Void) rethrows {
        guard let previous = document else { return }
        var next = previous
        try transform(&next)
        guard next != previous else { return }
        let now = Date()
        if group == nil || group != editingGroup || now.timeIntervalSince(editTime) > 0.85 {
            undoHistory.append(previous)
            if undoHistory.count > 100 { undoHistory.removeFirst() }
        }
        editingGroup = group
        editTime = now
        redoHistory.removeAll()
        commit(next)
    }

    func undo() {
        guard let document, let previous = undoHistory.popLast() else { return }
        redoHistory.append(document)
        editingGroup = nil
        commit(previous)
    }

    func redo() {
        guard let document, let next = redoHistory.popLast() else { return }
        undoHistory.append(document)
        editingGroup = nil
        commit(next)
    }

    func setActivePage(_ id: String?, jump: Bool = false) {
        if jump {
            pageJump = id
            pageJumpVersion += 1
        }
        if id != activePageId { activePageId = id }
        if jump, selection?.pageId != id { selection = nil }
    }

    func select(pageId: String, element: Element?, focus: Bool = false) {
        setActivePage(pageId)
        selection = element.map { Selection(pageId: pageId, elementId: $0.id) }
        if element != nil { showingStyles = false; showInspector = true }
        if focus { editorFocusVersion += 1 }
        schedulePreviews()
    }

    func insertPage() {
        let page = Page(width: activePage?.width ?? 612, height: activePage?.height ?? 792)
        edit { document in
            let index = document.pages.firstIndex(where: { $0.id == activePageId })
            document.pages.insert(page, at: (index ?? document.pages.count - 1) + 1)
        }
        setActivePage(page.id, jump: true)
    }

    func movePage(_ source: String, before target: String?) {
        guard source != target else { return }
        edit { document in
            guard let index = document.pages.firstIndex(where: { $0.id == source }) else { return }
            let page = document.pages.remove(at: index)
            let targetIndex = document.pages.firstIndex(where: { $0.id == target }) ?? document.pages.endIndex
            document.pages.insert(page, at: targetIndex)
        }
        setActivePage(source, jump: true)
    }

    func deletePage(_ id: String) {
        edit { document in
            guard document.pages.count > 1 else { return }
            document.pages.removeAll { $0.id == id }
        }
    }

    func addText(_ frame: CGRect, to pageId: String) {
        var element = Element(kind: .typst, source: "", topInset: document?.defaultTopInset ?? 4)
        element.frame = frame
        append(element, to: pageId)
        tool = .select
        select(pageId: pageId, element: element, focus: true)
    }

    func append(_ element: Element, to pageId: String) {
        edit { document in
            guard let index = document.pages.firstIndex(where: { $0.id == pageId }) else { return }
            document.pages[index].elements.append(element)
        }
    }

    func updateSelected(group: String? = nil, _ update: (inout Element) -> Void) {
        guard let selection else { return }
        edit(group: group) { document in
            guard let page = document.pages.firstIndex(where: { $0.id == selection.pageId }),
                  let index = document.pages[page].elements.firstIndex(where: { $0.id == selection.elementId })
            else { return }
            update(&document.pages[page].elements[index])
        }
    }

    func move(_ element: Element, from originalId: String, to pageId: String) {
        edit { document in
            guard let from = document.pages.firstIndex(where: { $0.id == originalId }),
                  let to = document.pages.firstIndex(where: { $0.id == pageId }),
                  let index = document.pages[from].elements.firstIndex(where: { $0.id == element.id }) else { return }
            if from == to {
                document.pages[from].elements[index] = element
            } else {
                document.pages[from].elements.remove(at: index)
                document.pages[to].elements.append(element)
            }
        }
        select(pageId: pageId, element: element)
    }

    func erase(_ ids: Set<String>, on pageId: String) {
        edit { document in
            guard let page = document.pages.firstIndex(where: { $0.id == pageId }) else { return }
            document.pages[page].elements.removeAll { ids.contains($0.id) }
        }
    }

    func deleteSelected() {
        guard let selection else { return }
        erase([selection.elementId], on: selection.pageId)
    }

    func nudge(dx: Double, dy: Double) {
        guard let page = document?.pages.first(where: { $0.id == selection?.pageId }) else { return }
        updateSelected { element in
            element.frame = constrained(element.frame.offsetBy(dx: dx, dy: dy), to: page)
        }
    }

    func chooseImages() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.png, .jpeg, .webP, .gif]
        picker.allowsMultipleSelection = true
        show(picker) { [weak self] in self?.addImages(urls: picker.urls) }
    }

    func addImages(urls: [URL], pageId: String? = nil, at point: CGPoint? = nil) {
        let id = project?.id
        background({
            try urls.map {
                try Self.decodeImage(Data(contentsOf: $0), name: $0.deletingPathExtension().lastPathComponent,
                                     orientation: true)
            }
        }, complete: { [weak self] images in
            guard let self, self.project?.id == id else { return }
            self.placeImages(images, pageId: pageId, at: point)
        })
    }

    @discardableResult
    func pasteImage() -> Bool {
        let board = NSPasteboard.general
        if let urls = board.readObjects(forClasses: [NSURL.self]) as? [URL],
           !urls.isEmpty, urls.allSatisfy({ ["png", "jpeg", "jpg", "gif", "webp"].contains($0.pathExtension.lowercased()) }) {
            addImages(urls: urls)
            return true
        }
        guard let bytes = board.data(forType: .png) ?? board.data(forType: .tiff) else { return false }
        let id = project?.id
        background({ try Self.decodeImage(bytes, name: "Image", orientation: false) }, complete: { [weak self] image in
            guard let self, self.project?.id == id else { return }
            self.placeImages([image], pageId: nil, at: nil)
        })
        return true
    }

    private struct InputImage {
        let data: Data
        let mime: String
        let width: Int
        let height: Int
        let name: String
    }

    private static func decodeImage(_ data: Data, name: String, orientation: Bool) throws -> InputImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let raw = CGImageSourceGetType(source) else { throw AppFailure("The image could not be read.") }
        let type = UTType(raw as String)
        guard type == .png || type == .jpeg || type == .webP || type == .gif || (!orientation && type == .tiff) else {
            throw AppFailure("Choose a PNG, JPEG, WebP, or GIF image.")
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let rotation = properties?[kCGImagePropertyOrientation] as? Int ?? 1
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw AppFailure("The image could not be decoded.")
        }
        if (type == .png || type == .jpeg) && rotation == 1 {
            return InputImage(data: data, mime: type == .png ? "image/png" : "image/jpeg",
                              width: image.width, height: image.height, name: name)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(image.width, image.height)
        ]
        let pixels = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) ?? image
        guard let encoded = NSBitmapImageRep(cgImage: pixels).representation(using: .png, properties: [:]) else {
            throw AppFailure("The image could not be converted to PNG.")
        }
        return InputImage(data: encoded, mime: "image/png", width: pixels.width, height: pixels.height, name: name)
    }

    private func placeImages(_ images: [InputImage], pageId: String?, at point: CGPoint?) {
        guard !images.isEmpty else { return }
        var fresh = EditorDocument(name: cleanName(images[0].name))
        let target = document?.pages.first(where: { $0.id == pageId }) ?? activePage ?? fresh.pages[0]
        let elements = images.enumerated().map { offset, image in
            let ratio = min(1, target.width * 0.75 / Double(image.width), target.height * 0.75 / Double(image.height))
            let width = ratio * Double(image.width)
            let height = ratio * Double(image.height)
            let origin = point ?? CGPoint(x: (target.width - width) / 2, y: (target.height - height) / 2)
            var element = Element(kind: .image, dataUrl: "data:\(image.mime);base64,\(image.data.base64EncodedString())",
                                  mime: image.mime)
            element.frame = constrained(CGRect(x: origin.x + Double(offset) * 16, y: origin.y + Double(offset) * 16,
                                              width: width, height: height), to: target)
            return element
        }
        if project == nil {
            fresh.pages[0].elements = elements
            create(fresh)
        } else {
            edit { document in
                guard let page = document.pages.firstIndex(where: { $0.id == target.id }) else { return }
                document.pages[page].elements.append(contentsOf: elements)
            }
            select(pageId: target.id, element: elements.last)
        }
        tool = .select
    }

    var stylesRequest: CompileRequest {
        CompileRequest(id: "document-styles", source: "", prelude: document?.prelude ?? "",
                       width: 612, height: 792, topInset: document?.defaultTopInset, pageFill: nil)
    }

    func applyDefaultInset() {
        edit { document in
            for page in document.pages.indices {
                for element in document.pages[page].elements.indices where document.pages[page].elements[element].kind == .typst {
                    document.pages[page].elements[element].topInset = document.defaultTopInset ?? 4
                }
            }
        }
    }

    func updatePreviewViewport(_ viewport: PreviewViewport, projectId: String) {
        guard project?.id == projectId, viewport != self.viewport else { return }
        self.viewport = viewport
        schedulePreviews()
    }

    func showThumbnail(_ pageId: String, projectId: String, shown: Bool) {
        guard project?.id == projectId else { return }
        let changed = shown ? thumbnailPages.insert(pageId).inserted : thumbnailPages.remove(pageId) != nil
        if changed { schedulePreviews() }
    }

    func temporaryPreview(_ request: CompileRequest, density: Double, gesture: UUID,
                          receive: @escaping (Preview) -> Void) {
        guard let project else { return }
        let job = PreviewJob(projectId: project.id, request: request, density: density, destination: .resize(gesture))
        guard draft?.job != job else { return }
        if finishedDraft?.job.destination != job.destination { finishedDraft = nil }
        draft = (job, receive)
        if let finishedDraft, finishedDraft.job == job { receive(finishedDraft.preview) }
        schedulePreviews()
    }

    func endTemporaryPreview() {
        guard draft != nil else { return }
        draft = nil
        schedulePreviews()
    }

    private func resetPreviews() {
        previewQueue.submit([])
        viewport = nil
        thumbnailPages = []
        requestedBoxes = [:]
        requestedStyles = nil
        draft = nil
        finishedDraft = nil
        cachedBytes = 0
        previewRecency = []
        previews = [:]
        stylesPreview = nil
    }

    private func schedulePreviews() {
        guard let project else { return }
        let document = project.document
        let density = viewport?.density ?? 2
        var boxes: [String: PreviewJob] = [:]
        var ordered: [PreviewJob] = []
        func add(_ element: Element, density: Double) {
            guard element.kind == .typst, boxes[element.id] == nil else { return }
            let request = element.compileRequest(prelude: document.prelude)
            let job = PreviewJob(projectId: project.id, request: request, density: density, destination: .box)
            boxes[element.id] = job
            ordered.append(job)
        }

        if let selected { add(selected, density: density) }
        if let viewport {
            for region in viewport.pages {
                guard let page = document.pages.first(where: { $0.id == region.id }) else { continue }
                for element in page.elements where element.kind == .typst && element.frame.intersects(region.rect) {
                    add(element, density: density)
                }
            }
        } else if let activePage {
            for element in activePage.elements { add(element, density: density) }
        }
        if showPages && !thumbnailPages.isEmpty {
            for page in document.pages where thumbnailPages.contains(page.id) {
                for element in page.elements { add(element, density: 0.35) }
            }
        }

        requestedBoxes = boxes
        requestedStyles = showingStyles
            ? PreviewJob(projectId: project.id, request: stylesRequest, density: 0, destination: .styles) : nil
        if let finished = finishedDraft, draft == nil,
           let box = boxes[finished.job.request.id], finished.preview.satisfies(box) {
            finishedDraft = nil
            storePreview(finished.preview)
        }

        var jobs: [PreviewJob] = []
        if let draft, finishedDraft?.job != draft.job { jobs.append(draft.job) }
        if let requestedStyles, stylesPreview?.satisfies(requestedStyles) != true { jobs.append(requestedStyles) }
        jobs.append(contentsOf: ordered.filter { previews[$0.request.id]?.satisfies($0) != true
            && draft?.job.request.id != $0.request.id })
        previewQueue.submit(jobs)
        evictHiddenPreviews()
    }

    private func receivePreview(_ result: Preview, for job: PreviewJob) {
        guard project?.id == job.projectId else { return }
        switch job.destination {
        case .styles:
            if requestedStyles == job { stylesPreview = result }
        case .box:
            let id = job.request.id
            guard let requested = requestedBoxes[id], previews[id]?.satisfies(requested) != true else { return }
            if requested.request != job.request {
                // When a complex box takes longer than a keystroke, keep
                // displaying completed frames while the newest edit is queued.
                // The inspector still uses diagnostics from the exact source.
                let latest = requested.request
                guard selection?.elementId == id, result.artwork != nil,
                      latest.width == job.request.width, latest.height == job.request.height,
                      latest.prelude == job.request.prelude, latest.topInset == job.request.topInset,
                      latest.pageFill == job.request.pageFill else { return }
            } else if previews[id]?.satisfies(job) == true {
                return
            }
            storePreview(result)
        case .resize(let gesture):
            if let draft, draft.job.destination == .resize(gesture) {
                var preview = result
                if preview.artwork == nil { preview.artwork = finishedDraft?.preview.artwork ?? previews[job.request.id]?.artwork }
                finishedDraft = (job, preview)
                draft.receive(preview)
                if draft.job != job { schedulePreviews() }
            } else if let requested = requestedBoxes[job.request.id], result.satisfies(requested) {
                storePreview(result)
                schedulePreviews()
            }
        }
    }

    private func storePreview(_ value: Preview) {
        let id = value.request.id
        var preview = value
        // Keep pixels on screen during incomplete Typst input. Diagnostics
        // still describe the latest source and mark the invalid box.
        let previous = previews[id]?.artwork
        if preview.artwork == nil { preview.artwork = previous }
        cachedBytes += (preview.artwork?.byteCount ?? 0) - (previous?.byteCount ?? 0)
        previewRecency.removeAll { $0 == id }
        previewRecency.append(id)
        previews[id] = preview
        evictHiddenPreviews()
    }

    private func evictHiddenPreviews() {
        let budget = 64 * 1024 * 1024
        guard cachedBytes > budget || previewRecency.count > 256 else { return }
        var retained: [String] = []
        for id in previewRecency {
            if requestedBoxes[id] == nil && (cachedBytes > budget || previews.count > 256) {
                cachedBytes -= previews.removeValue(forKey: id)?.artwork?.byteCount ?? 0
            } else {
                retained.append(id)
            }
        }
        previewRecency = retained
    }

    private func load(_ project: LocalProject) {
        let pdf = project.document.originalPdf.flatMap(PDFDocument.init(data:))
        if project.document.originalPdf != nil && (pdf == nil || pdf?.isLocked == true) {
            failure = "The original PDF could not be opened. Use an unlocked PDF."
            return
        }
        stopAgent()
        resetPreviews()
        original = pdf
        self.project = project
        revision += 1
        undoHistory = []
        redoHistory = []
        editingGroup = nil
        selection = nil
        tool = .select
        showingStyles = false
        activePageId = project.document.pages.first?.id
        saveStatus = "Saved"
        dirty = false
        schedulePreviews()
    }

    private func create(_ document: EditorDocument) {
        let item = LocalProject(document: document)
        background({ [library] in try library.write(item) }, complete: { [weak self] _ in self?.load(item) })
    }

    private func commit(_ document: EditorDocument) {
        guard var item = project else { return }
        item.document = document
        item.document.updatedAt = timestamp()
        project = item
        revision += 1
        if selection != nil && selected == nil { selection = nil }
        if activePage == nil { activePageId = document.pages.first?.id }
        schedulePreviews()
        dirty = true
        saveStatus = "Saving…"
        saveJob?.cancel()
        let revision = self.revision
        let job = DispatchWorkItem { [weak self, library] in
            let result = Result { try library.write(item) }
            DispatchQueue.main.async {
                guard let self, self.project?.id == item.id, self.revision == revision else { return }
                self.handleSave(result)
            }
        }
        saveJob = job
        saveQueue.asyncAfter(deadline: .now() + .milliseconds(500), execute: job)
    }

    private func handleSave(_ result: Result<Void, Error>) {
        switch result {
        case .success:
            dirty = false
            saveStatus = "Saved"
        case .failure(let error):
            saveStatus = "Save failed"
            report(error)
        }
    }

    @discardableResult
    func flush() -> Bool {
        guard let project, dirty else { return true }
        saveJob?.cancel()
        handleSave(saveQueue.sync { Result { try library.write(project) } })
        return !dirty
    }

    func save() { _ = flush() }

    private func changeLibrary(_ action: @escaping (Library) throws -> Void) {
        background({ [library] in try action(library) }, complete: { [weak self] in self?.refresh() })
    }

    private func background<T>(_ task: @escaping () throws -> T, complete: @escaping (T) -> Void) {
        guard !busy else { return }
        busy = true
        fileQueue.async { [weak self] in
            let outcome = Result { try task() }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                switch outcome {
                case .success(let value): complete(value)
                case .failure(let error): self.report(error)
                }
            }
        }
    }

    private func show(_ panel: NSSavePanel, ok: @escaping () -> Void) {
        let completion: (NSApplication.ModalResponse) -> Void = { if $0 == .OK { ok() } }
        panel.begin(completionHandler: completion)
    }

    func startAgent() {
        guard project != nil, agentServer == nil else { return }
        do {
            let session = UUID()
            let server = try AgentServer { [weak self] tool, args in
                guard let self, self.agentSession == session else { throw AppFailure("Agent access is off.") }
                return try self.handleAgent(tool, arguments: args)
            }
            agentSession = session
            agentServer = server
            agentSocket = server.path
        } catch { report(error) }
    }

    func stopAgent() {
        agentSession = nil
        agentServer?.stop()
        agentServer = nil
        agentSocket = nil
    }
}

private struct ProjectInput: Encodable { let project: PortableProject }
private struct PDFInput: Encodable { let pdf: Data; let name: String }

func cleanName(_ proposed: String) -> String {
    let name = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty ? "Untitled" : name
}

func constrained(_ frame: CGRect, to page: Page) -> CGRect {
    CGRect(x: max(0, min(page.width - frame.width, frame.minX)),
           y: max(0, min(page.height - frame.height, frame.minY)),
           width: frame.width, height: frame.height)
}

extension UTType {
    static var typstability: UTType { UTType(exportedAs: "app.typstability.project") }
}
