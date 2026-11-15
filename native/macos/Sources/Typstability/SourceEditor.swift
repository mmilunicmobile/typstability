import AppKit
import CodeEditLanguages
import CodeEditSourceEditor
import CodeEditTextView
import SwiftUI

enum EditorTheme: String, CaseIterable, Identifiable {
    case githubAuto = "github-auto"
    case githubLight = "github-light"
    case githubDark = "github-dark"
    case catppuccinLatte = "catppuccin-latte"
    case catppuccinFrappe = "catppuccin-frappe"
    case catppuccinMacchiato = "catppuccin-macchiato"
    case catppuccinMocha = "catppuccin-mocha"
    case monokaiLight = "monokai-light"
    case monokaiDark = "monokai-dark"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .githubAuto: "GitHub (System)"
        case .githubLight: "GitHub Light"
        case .githubDark: "GitHub Dark"
        case .catppuccinLatte: "Catppuccin Latte"
        case .catppuccinFrappe: "Catppuccin Frappé"
        case .catppuccinMacchiato: "Catppuccin Macchiato"
        case .catppuccinMocha: "Catppuccin Mocha"
        case .monokaiLight: "Monokai Light"
        case .monokaiDark: "Monokai Dark"
        }
    }

    fileprivate func palette(dark: Bool) -> EditorPalette {
        switch self {
        case .githubAuto:
            return (dark ? Self.githubDark : .githubLight).palette(dark: dark)
        case .githubLight: return EditorPalette(0xFFFFFF, 0x24292F, 0xDDF4FF, 0x6E7781, 0xCF222E, 0x0550AE, 0x0A3069, 0x8250DF)
        case .githubDark: return EditorPalette(0x0D1117, 0xE6EDF3, 0x264F78, 0x8B949E, 0xFF7B72, 0x79C0FF, 0xA5D6FF, 0xD2A8FF)
        case .catppuccinLatte: return EditorPalette(0xEFF1F5, 0x4C4F69, 0xCCD0DA, 0x7C7F93, 0x8839EF, 0x1E66F5, 0x237910, 0xAE4700)
        case .catppuccinFrappe: return EditorPalette(0x303446, 0xC6D0F5, 0x51576D, 0x949CBB, 0xCA9EE6, 0x8CAAEE, 0xA6D189, 0xEF9F76)
        case .catppuccinMacchiato: return EditorPalette(0x24273A, 0xCAD3F5, 0x494D64, 0x939AB7, 0xC6A0F6, 0x8AADF4, 0xA6DA95, 0xF5A97F)
        case .catppuccinMocha: return EditorPalette(0x1E1E2E, 0xCDD6F4, 0x45475A, 0x9399B2, 0xCBA6F7, 0x89B4FA, 0xA6E3A1, 0xFAB387)
        case .monokaiLight: return EditorPalette(0xFAFAF7, 0x383830, 0xDCD9EF, 0x737367, 0xB61957, 0x006D80, 0x766600, 0x7440A6)
        case .monokaiDark: return EditorPalette(0x272822, 0xF8F8F2, 0x49483E, 0xA8A47E, 0xF92672, 0x66D9EF, 0xE6DB74, 0xAE81FF)
        }
    }
}

private struct EditorPalette {
    let background: NSColor
    let foreground: NSColor
    let selection: NSColor
    let comment: NSColor
    let keyword: NSColor
    let function: NSColor
    let string: NSColor
    let number: NSColor

    init(_ background: Int, _ foreground: Int, _ selection: Int, _ comment: Int,
         _ keyword: Int, _ function: Int, _ string: Int, _ number: Int) {
        func color(_ value: Int) -> NSColor {
            NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                    blue: CGFloat(value & 255) / 255, alpha: 1)
        }
        self.background = color(background)
        self.foreground = color(foreground)
        self.selection = color(selection)
        self.comment = color(comment)
        self.keyword = color(keyword)
        self.function = color(function)
        self.string = color(string)
        self.number = color(number)
    }

    var codeEditTheme: CodeEditSourceEditor.EditorTheme {
        CodeEditSourceEditor.EditorTheme(
            text: .init(color: foreground), insertionPoint: foreground,
            invisibles: .init(color: comment), background: background,
            lineHighlight: foreground.withAlphaComponent(0.05), selection: selection,
            keywords: .init(color: keyword), commands: .init(color: function),
            types: .init(color: function), attributes: .init(color: function),
            variables: .init(color: function), values: .init(color: number),
            numbers: .init(color: number), strings: .init(color: string),
            characters: .init(color: string), comments: .init(color: comment)
        )
    }
}

private struct SyntaxResponse: Decodable {
    struct Span: Decodable {
        let start: Int
        let end: Int
        let tag: String?
        func range(in length: Int) -> NSRange? {
            guard start >= 0, end > start, end <= length else { return nil }
            return NSRange(location: start, length: end - start)
        }
    }
    let styles: [Span]
}

struct SourceEditor: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var editorState = SourceEditorState(
        cursorPositions: [CursorPosition(range: NSRange(location: 0, length: 0))]
    )
    @StateObject private var bridge = Coordinator()
    @AppStorage("automaticTypstCompletion") private var automaticTypstCompletion = false
    @Binding var text: String
    let request: CompileRequest
    var section: EditorSourceSection = .source
    var diagnostics: [TypstDiagnostic] = []
    var theme: EditorTheme = .githubAuto
    var languageServer: TinymistSession?
    var focusRequest: Int?
    var command: SourceEditorCommand?

    private struct Update: Equatable {
        let request: CompileRequest
        let diagnostics: [TypstDiagnostic]
        let session: ObjectIdentifier?
        let status: String?
        let focus: Int?
        let automaticCompletion: Bool
    }

    var body: some View {
        let palette = theme.palette(dark: colorScheme == .dark)
        let options = SourceEditorConfiguration(
            appearance: .init(theme: palette.codeEditTheme, font: .monospacedSystemFont(ofSize: 12, weight: .regular),
                              wrapLines: true, tabWidth: 2),
            behavior: .init(indentOption: .spaces(count: 2)),
            peripherals: .init(showMinimap: false)
        )
        CodeEditSourceEditor.SourceEditor($text, language: .default, configuration: options, state: $editorState,
                                          highlightProviders: [bridge.highlights], coordinators: [bridge])
            .onChange(of: Update(request: request, diagnostics: diagnostics, session: languageServer.map(ObjectIdentifier.init),
                                 status: languageServer?.status, focus: focusRequest,
                                 automaticCompletion: automaticTypstCompletion), initial: true) {
                bridge.update(with: .init(request: request, section: section, diagnostics: diagnostics,
                                          languageServer: languageServer, focusRequest: focusRequest,
                                          automaticTypstCompletion: automaticTypstCompletion))
            }
            .onChange(of: command?.id, initial: true) {
                switch command?.action {
                case .find: editorState.findPanelVisible = true
                case .format: bridge.format()
                case nil: break
                }
            }
    }

    struct Context {
        let request: CompileRequest
        let section: EditorSourceSection
        let diagnostics: [TypstDiagnostic]
        let languageServer: TinymistSession?
        let focusRequest: Int?
        let automaticTypstCompletion: Bool
    }

    @MainActor
    final class Coordinator: NSObject, ObservableObject, @preconcurrency TextViewCoordinator {
        let highlights = TypstHighlights()
        private var parent: Context?
        private weak var controller: TextViewController?
        private var editor: TextView? { controller?.textView }
        private var eventMonitor: Any?
        private var scrollObserver: NSObjectProtocol?
        private var overlay: DiagnosticOverlay?
        private var markings: [EditorLSPDiagnostic] = []
        private var completionTask: DispatchWorkItem?
        private var hoverTask: DispatchWorkItem?
        private weak var server: TinymistSession?
        private let owner = UUID()
        private var languageDocument: EditorLanguageDocument?
        private var languageRequest: CompileRequest?
        private var languageDiagnostics: [EditorLSPDiagnostic] = []
        private var completionRequest: Int?
        private var hoverRequest: Int?
        private var popover: NSPopover?
        private var hoverPopover: NSPopover?
        private weak var suggestions: SuggestionList?
        private var completionEdits: [Completion] = []
        private var completionSource: String?
        private var lastHover: Int?
        private var snippet: [NSRange] = []
        private var snippetIndex = 0
        private var applyingCompletion = false
        private var focusID: Int?
        private var formatting = false

        func prepareCoordinator(controller: TextViewController) {
            self.controller = controller
            let editor = controller.textView!
            let overlay = DiagnosticOverlay(editor: editor)
            editor.addSubview(overlay, positioned: .above, relativeTo: nil)
            self.overlay = overlay
            scrollObserver = NotificationCenter.default.addObserver(
                forName: TextViewController.scrollPositionDidUpdateNotification, object: controller, queue: .main
            ) { [weak overlay] _ in overlay?.needsDisplay = true }
            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .mouseMoved, .leftMouseDown]) {
                [weak self] event in
                guard let self else { return event }
                return self.handle(event)
            }
            refreshContext()
        }

        func controllerDidAppear(controller: TextViewController) { refreshContext() }

        func update(with parent: Context) {
            self.parent = parent
            refreshContext()
        }

        private func refreshContext() {
            guard let parent, let editor else { return }
            editor.setAccessibilityLabel(parent.section == .source ? "Typst source" : "Shared styles source")
            let source = parent.section == .source ? parent.request.source : parent.request.prelude
            if source != editor.string {
                closeCompletion()
                closeHover()
                snippet = []
                let offset = min(editor.selectedRange().location, source.utf16.count)
                controller?.setText(source)
                controller?.setCursorPositions([CursorPosition(range: NSRange(location: offset, length: 0))])
            }
            if server !== parent.languageServer {
                closeCompletion()
                closeHover()
                server?.detach(owner: owner)
                server = parent.languageServer
                languageRequest = nil
                languageDocument = nil
                languageDiagnostics = []
            }
            synchronizeLanguage()
            drawDiagnostics()
            if let focus = parent.focusRequest, focusID != focus, editor.window != nil {
                focusID = focus
                DispatchQueue.main.async { [weak editor] in
                    if let editor { editor.window?.makeFirstResponder(editor) }
                }
            }
        }

        func destroy() {
            closeCompletion()
            closeHover()
            server?.detach(owner: owner)
            server = nil
            if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
            if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
            eventMonitor = nil
            scrollObserver = nil
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let editor else { return event }
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if event.type == .keyDown, flags.isEmpty, popover?.isShown == true,
               event.window === editor.window || event.window === suggestions?.view.window,
               handleCompletionKey(event.keyCode) {
                return nil
            }
            guard event.window === editor.window else { return event }
            if event.type == .mouseMoved {
                let point = editor.convert(event.locationInWindow, from: nil)
                if editor.visibleRect.contains(point) { hover(at: point) } else { closeHover() }
                return event
            }
            if event.type == .leftMouseDown { closeHover(); return event }
            guard editor.window?.firstResponder === editor, !editor.hasMarkedText() else { return event }
            if flags == .control, event.keyCode == 49 { requestCompletion(explicit: true); return nil }
            if flags == [.option, .shift], event.charactersIgnoringModifiers?.lowercased() == "f" {
                format()
                return nil
            }
            if event.keyCode == 49, flags.isEmpty || flags == .shift,
               navigateSnippet(backwards: flags == .shift) { return nil }
            closeHover()
            return event
        }

        func textViewDidChangeText(controller: TextViewController) {
            guard let parent, editor != nil else { return }
            closeCompletion()
            closeHover()
            languageDiagnostics = []
            setMarkings([])
            synchronizeLanguage()

            if parent.automaticTypstCompletion, !applyingCompletion, server?.ready == true {
                let task = DispatchWorkItem { [weak self] in
                    guard let self, self.parent?.automaticTypstCompletion == true else { return }
                    self.requestCompletion(explicit: false)
                }
                completionTask = task
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250), execute: task)
            }
        }

        func textViewDidChangeSelection(controller: TextViewController, newPositions: [CursorPosition]) {
            if completionSource != nil, !applyingCompletion { closeCompletion() }
        }

        private func synchronizeLanguage() {
            guard let parent, let editor, let server else { return }
            guard server.running else {
                if languageRequest != nil {
                    server.detach(owner: owner)
                    languageRequest = nil
                    languageDocument = nil
                }
                return
            }
            let request = parent.request
            let activeRequest = CompileRequest(
                id: request.id, source: parent.section == .source ? editor.string : request.source,
                prelude: parent.section == .prelude ? editor.string : request.prelude,
                width: request.width, height: request.height, topInset: request.topInset, pageFill: request.pageFill
            )
            if languageRequest == activeRequest { return }
            guard let wrapped = try? Engine.call("virtualSource", activeRequest) as VirtualSource else { return }
            let document = EditorLanguageDocument(wrapped: wrapped, section: parent.section, activeText: editor.string)
            languageRequest = activeRequest
            languageDocument = document
            server.synchronize(owner: owner, document: document) { [weak self] diagnostics in
                self?.languageDiagnostics = diagnostics
                self?.drawDiagnostics()
            }
        }

        private func drawDiagnostics() {
            guard let parent, let editor else { return }
            let text = editor.string as NSString
            let currentSource = parent.section == .source ? parent.request.source : parent.request.prelude
            let compiler: [EditorLSPDiagnostic] = (editor.string == currentSource ? parent.diagnostics : []).compactMap { diagnostic in
                guard diagnostic.section == parent.section.rawValue, let start = diagnostic.start,
                      let end = diagnostic.end ?? diagnostic.start, start >= 0, end >= start,
                      end <= text.length else { return nil }
                return EditorLSPDiagnostic(range: NSRange(location: start, length: end - start),
                    message: [diagnostic.message, diagnostic.hint].compactMap { $0 }.joined(separator: "\n"),
                    warning: diagnostic.severity == "warning")
            }
            var seen = Set<String>()
            let markings: [EditorLSPDiagnostic] = (compiler + languageDiagnostics).compactMap { diagnostic in
                guard NSMaxRange(diagnostic.range) <= text.length, text.length > 0 else { return nil }
                let range = diagnostic.range.length > 0 ? diagnostic.range
                    : text.rangeOfComposedCharacterSequence(at: min(diagnostic.range.location, text.length - 1))
                let key = "\(range.location):\(range.length):\(diagnostic.message)"
                guard seen.insert(key).inserted else { return nil }
                return EditorLSPDiagnostic(range: range, message: diagnostic.message, warning: diagnostic.warning)
            }
            setMarkings(markings)
        }

        private func setMarkings(_ markings: [EditorLSPDiagnostic]) {
            guard self.markings != markings else { return }
            self.markings = markings
            overlay?.markings = markings
        }

        private func applyEdits(_ edits: [SourceEdit], selection: NSRange, undoName: String) {
            guard let editor, let controller else { return }
            let undo = editor.undoManager
            undo?.beginUndoGrouping()
            for edit in edits.sorted(by: { $0.range.location > $1.range.location }) {
                editor.replaceCharacters(in: edit.range, with: edit.text, skipUpdateSelection: true)
            }
            controller.setCursorPositions([CursorPosition(range: selection)], scrollToVisible: true)
            undo?.setActionName(undoName)
            undo?.endUndoGrouping()
        }

        fileprivate func format() {
            guard !formatting, let editor else { return }
            let text = editor.string
            formatting = true
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let formatted = try? Engine.call("format", ["source": text]) as String
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.formatting = false
                    guard let editor = self.editor, editor.string == text, let formatted else {
                        NSSound.beep()
                        return
                    }
                    guard formatted != text else { return }
                    let location = min(editor.selectedRange().location, formatted.utf16.count)
                    editor.window?.makeFirstResponder(editor)
                    self.applyEdits([SourceEdit(range: NSRange(location: 0, length: text.utf16.count), text: formatted)],
                                      selection: NSRange(location: location, length: 0), undoName: "Format Typst")
                }
            }
        }

        fileprivate func navigateSnippet(backwards: Bool) -> Bool {
            guard controller != nil, !snippet.isEmpty else { return false }
            let index = snippetIndex + (backwards ? -1 : 1)
            guard snippet.indices.contains(index) else {
                snippet = []
                return false
            }
            snippetIndex = index
            controller?.setCursorPositions([CursorPosition(range: snippet[index])], scrollToVisible: true)
            if index == snippet.count - 1, snippet[index].length == 0 { snippet = [] }
            return true
        }

        fileprivate func requestCompletion(explicit: Bool) {
            guard let editor, let server, let document = languageDocument, editor.window?.firstResponder === editor,
                  !editor.hasMarkedText() else { return }
            let selection = editor.selectedRange()
            let text = editor.string as NSString
            guard selection.length == 0, selection.location <= text.length else { return }
            closeCompletion()
            closeHover()
            let caret = selection.location
            var start = caret
            while start > 0 {
                let range = text.rangeOfComposedCharacterSequence(at: start - 1)
                guard Self.isWord(text.substring(with: range)) else { break }
                start = range.location
            }
            let preceding = caret > 0 ? text.substring(with: text.rangeOfComposedCharacterSequence(at: caret - 1)) : ""
            let trigger = !explicit && server.completionTriggers.contains(preceding) ? preceding : nil
            guard explicit || trigger != nil || (!preceding.isEmpty && Self.isWord(preceding)) else { return }
            let fallback = NSRange(location: start, length: caret - start)
            completionRequest = server.complete(owner: owner, offset: caret, trigger: trigger) { [weak self, weak editor] response in
                guard let self, let editor, editor.string == text as String, editor.selectedRange() == selection,
                      editor.window?.firstResponder === editor else { return }
                self.completionRequest = nil
                let list = response as? [String: Any]
                let items = response as? [[String: Any]] ?? list?["items"] as? [[String: Any]] ?? []
                let defaults = list?["itemDefaults"] as? [String: Any] ?? [:]
                let completions = items.sorted {
                    ($0["sortText"] as? String ?? $0["label"] as? String ?? "") <
                        ($1["sortText"] as? String ?? $1["label"] as? String ?? "")
                }.prefix(200).compactMap { Completion($0, defaults: defaults, document: document, fallback: fallback) }
                if !completions.isEmpty { self.showCompletions(completions, at: selection) }
            }
        }

        private static func isWord(_ character: String) -> Bool {
            character == "_" || character == "-" || character.unicodeScalars.allSatisfy {
                CharacterSet.alphanumerics.contains($0) || CharacterSet.nonBaseCharacters.contains($0)
            }
        }

        private func showCompletions(_ completions: [Completion], at selection: NSRange) {
            guard let editor, let anchor = editor.layoutManager.rectForOffset(selection.location) else { return }
            let list = SuggestionList(items: completions)
            list.pick = { [weak self] index in self?.acceptCompletion(index) }
            let popover = NSPopover()
            popover.behavior = .semitransient
            popover.animates = false
            popover.contentViewController = list
            popover.contentSize = NSSize(width: 300, height: Double(min(completions.count, 8)) * 32 + 6)
            completionEdits = completions
            completionSource = editor.string
            suggestions = list
            self.popover = popover
            popover.show(relativeTo: anchor, of: editor, preferredEdge: .maxY)
        }

        fileprivate func handleCompletionKey(_ keyCode: UInt16) -> Bool {
            guard popover?.isShown == true, let suggestions else { return false }
            switch keyCode {
            case 125: suggestions.move(by: 1)
            case 126: suggestions.move(by: -1)
            case 36, 48: acceptCompletion(suggestions.selected)
            case 53: closeCompletion()
            default: return false
            }
            return true
        }

        private func acceptCompletion(_ index: Int) {
            guard let editor, completionEdits.indices.contains(index), completionSource == editor.string else { return }
            let completion = completionEdits[index]
            closeCompletion()
            applyingCompletion = true
            defer { applyingCompletion = false }
            let adjustment = completion.additional
                .filter { $0.range.location < completion.primary.range.location }
                .reduce(0) { $0 + $1.text.utf16.count - $1.range.length }
            let start = completion.primary.range.location + adjustment
            let end = start + completion.primary.text.utf16.count
            snippet = completion.placeholders.map { NSRange(location: start + $0.location, length: $0.length) }
            if !snippet.isEmpty, snippet.last != NSRange(location: end, length: 0) {
                snippet.append(NSRange(location: end, length: 0))
            }
            snippetIndex = 0
            editor.window?.makeFirstResponder(editor)
            applyEdits([completion.primary] + completion.additional,
                              selection: snippet.first ?? NSRange(location: end, length: 0),
                              undoName: "Complete Typst")
        }

        private func closeCompletion() {
            completionTask?.cancel()
            completionTask = nil
            server?.cancel(completionRequest)
            completionRequest = nil
            popover?.close()
            popover = nil
            completionEdits = []
            completionSource = nil
        }

        fileprivate func hover(at point: NSPoint) {
            guard let editor, let offset = editor.layoutManager.textOffsetAtPoint(point) else {
                closeHover()
                return
            }
            if lastHover == offset { return }
            closeHover()
            lastHover = offset
            let task = DispatchWorkItem { [weak self, weak editor] in
                guard let self, let editor else { return }
                let diagnostics = self.markings.filter { NSLocationInRange(offset, $0.range) }
                if let first = diagnostics.first {
                    self.showHover(diagnostics.map(\.message).joined(separator: "\n\n"), range: first.range)
                    return
                }
                guard let server = self.server, let document = self.languageDocument else { return }
                let text = editor.string
                self.hoverRequest = server.hover(owner: self.owner, offset: offset) { [weak self, weak editor] response in
                    guard let self, editor?.string == text, self.lastHover == offset,
                          let response = response as? [String: Any],
                          let message = Self.plaintext(response["contents"]), !message.isEmpty else { return }
                    let range = document.visibleRange(response["range"]) ?? NSRange(location: offset, length: 1)
                    self.showHover(message, range: range)
                }
            }
            hoverTask = task
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(500), execute: task)
        }

        private static func plaintext(_ content: Any?) -> String? {
            if let text = content as? String { return text }
            if let markup = content as? [String: Any] { return markup["value"] as? String }
            if let list = content as? [Any] { return list.compactMap { plaintext($0) }.joined(separator: "\n\n") }
            return nil
        }

        private func showHover(_ message: String, range: NSRange) {
            guard popover?.isShown != true, let editor, let anchor = editor.layoutManager.rectForOffset(range.location) else { return }
            let popover = NSPopover()
            popover.behavior = .semitransient
            popover.animates = false
            popover.contentViewController = NSHostingController(rootView:
                ScrollView {
                    Text(message).font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                }.frame(width: 320, height: Double(min(max(message.count / 40 + 1, 2), 13)) * 15 + 10)
            )
            hoverPopover = popover
            popover.show(relativeTo: anchor, of: editor, preferredEdge: .maxY)
        }

        fileprivate func closeHover() {
            hoverTask?.cancel()
            hoverTask = nil
            server?.cancel(hoverRequest)
            hoverRequest = nil
            hoverPopover?.close()
            hoverPopover = nil
            lastHover = nil
        }
    }
}

struct SourceEditorCommand {
    enum Action { case format, find }
    let action: Action
    let id = UUID()
}

private struct SourceEdit {
    let range: NSRange
    let text: String
}

private struct Completion {
    let title: String
    let detail: String?
    let primary: SourceEdit
    let additional: [SourceEdit]
    let placeholders: [NSRange]

    init?(_ item: [String: Any], defaults: [String: Any], document: EditorLanguageDocument, fallback: NSRange) {
        guard let label = item["label"] as? String else { return nil }
        title = label
        detail = item["detail"] as? String
        let textEdit = item["textEdit"] as? [String: Any]
        let defaultEdit = defaults["editRange"] as? [String: Any]
        let wireRange: Any? = textEdit?["range"] ?? textEdit?["replace"] ?? defaultEdit?["replace"] ?? defaultEdit.map { $0 as Any }
        let range: NSRange
        if let wireRange {
            guard let mapped = document.visibleRange(wireRange) else { return nil }
            range = mapped
        } else { range = fallback }

        let insert = textEdit?["newText"] as? String ?? item["textEditText"] as? String ?? item["insertText"] as? String ?? label
        if (item["insertTextFormat"] as? Int ?? defaults["insertTextFormat"] as? Int) == 2 {
            guard let (parsed, placeholders) = Self.snippet(insert) else { return nil }
            primary = SourceEdit(range: range, text: parsed)
            self.placeholders = placeholders
        } else {
            primary = SourceEdit(range: range, text: insert)
            placeholders = []
        }

        var additional: [SourceEdit] = []
        for edit in item["additionalTextEdits"] as? [[String: Any]] ?? [] {
            guard let range = document.visibleRange(edit["range"]), let insertion = edit["newText"] as? String else { return nil }
            additional.append(SourceEdit(range: range, text: insertion))
        }
        let ranges = ([primary] + additional).map(\.range).sorted { $0.location < $1.location }
        for (left, right) in zip(ranges, ranges.dropFirst()) {
            if left.location == right.location || NSMaxRange(left) > right.location { return nil }
        }
        self.additional = additional
    }

    private static let snippetPattern = try! NSRegularExpression(pattern: #"\$(?:([0-9]+)|\{([0-9]+)(?::([^{}]*))?\})"#)

    private static func snippet(_ source: String) -> (String, [NSRange])? {
        let original = source as NSString
        var result = ""
        var positions: [(Int, NSRange)] = []
        var index = 0
        var outputLength = 0
        while index < original.length {
            let unit = original.character(at: index)
            if unit == 36 {
                let tail = NSRange(location: index, length: original.length - index)
                if let match = snippetPattern.firstMatch(in: source, options: .anchored, range: tail) {
                    let number = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
                    guard let stop = Int(original.substring(with: number)) else { return nil }
                    let replacement = match.range(at: 3)
                    let value = replacement.location != NSNotFound ? original.substring(with: replacement) : ""
                    guard !value.contains("$") else { return nil }
                    positions.append((stop, NSRange(location: outputLength, length: value.utf16.count)))
                    result += value
                    outputLength += value.utf16.count
                    index = NSMaxRange(match.range)
                    continue
                }
                if index + 1 < original.length {
                    let next = original.character(at: index + 1)
                    if next == 123 || next == 95 || (65...90).contains(next) || (97...122).contains(next) { return nil }
                }
            }
            if unit == 92, index + 1 < original.length, [36, 92, 125].contains(original.character(at: index + 1)) {
                index += 1
            }
            let range = original.rangeOfComposedCharacterSequence(at: index)
            result += original.substring(with: range)
            outputLength += range.length
            index = NSMaxRange(range)
        }
        let numbered = positions.filter { $0.0 != 0 }.sorted { $0.0 < $1.0 }
        let final = positions.filter { $0.0 == 0 }
        var seen: Set<Int> = []
        return (result, (numbered + final).filter { seen.insert($0.0).inserted }.map(\.1))
    }
}

@MainActor
private final class SuggestionList: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    let items: [Completion]
    var pick: ((Int) -> Void)?
    private let table = NSTableView()
    var selected: Int { max(0, table.selectedRow) }

    init(items: [Completion]) {
        self.items = items
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("suggestion")))
        table.headerView = nil
        table.rowHeight = 32
        table.intercellSpacing = .zero
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(pickItem)
        table.allowsEmptySelection = false
        table.style = .plain
        table.setAccessibilityLabel("Typst suggestions")
        scroll.documentView = table
        view = scroll
        table.reloadData()
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let suggestion = items[row]
        let title = NSTextField(labelWithString: suggestion.title)
        title.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        title.lineBreakMode = .byTruncatingTail
        let fields: [NSView]
        if let detail = suggestion.detail, !detail.isEmpty {
            let text = NSTextField(labelWithString: detail)
            text.lineBreakMode = .byTruncatingTail
            text.textColor = .secondaryLabelColor
            text.font = .systemFont(ofSize: 9)
            fields = [title, text]
        } else { fields = [title] }
        let stack = NSStackView(views: fields)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.distribution = .fill
        stack.spacing = 0
        stack.edgeInsets = NSEdgeInsets(top: 2, left: 7, bottom: 2, right: 7)
        return stack
    }

    func move(by difference: Int) {
        let row = max(0, min(items.count - 1, selected + difference))
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc private func pickItem() {
        if table.clickedRow >= 0 { pick?(table.clickedRow) }
    }
}

@MainActor
/// Feeds CodeEdit's highlighter with ranges from the same Typst parser used for compilation.
final class TypstHighlights: HighlightProviding {
    private typealias Reply = @MainActor (Result<[HighlightRange], Error>) -> Void
    private let worker = DispatchQueue(label: "Typstability.editor-highlighting", qos: .userInitiated)
    private var text: String?
    private var captures: [HighlightRange] = []
    private var work: DispatchWorkItem?
    private var pending: [(NSRange, Reply)] = []

    func setUp(textView: TextView, codeLanguage: CodeLanguage) {}

    func applyEdit(textView: TextView, range: NSRange, delta: Int,
                   completion: @escaping @MainActor (Result<IndexSet, Error>) -> Void) {
        completion(.success(IndexSet(integersIn: 0..<textView.textStorage.length)))
    }

    func queryHighlightsFor(textView: TextView, range: NSRange,
                            completion: @escaping @MainActor (Result<[HighlightRange], Error>) -> Void) {
        let source = textView.string
        if source == text, work == nil {
            completion(.success(captures.filter { NSIntersectionRange($0.range, range).length > 0 }))
            return
        }
        if source == text {
            pending.append((range, completion))
            return
        }
        work?.cancel()
        let superseded = pending
        text = source
        pending = [(range, completion)]
        let job = DispatchWorkItem { [weak self] in
            let response: SyntaxResponse? = try? Engine.call("editorSyntax", ["source": source])
            DispatchQueue.main.async {
                guard let self, self.text == source else { return }
                let length = source.utf16.count
                self.captures = response?.styles.compactMap { span in
                    guard let range = span.range(in: length) else { return nil }
                    return HighlightRange(range: range, capture: Self.capture(span.tag))
                } ?? []
                self.work = nil
                let pending = self.pending
                self.pending.removeAll()
                for (range, reply) in pending {
                    reply(.success(self.captures.filter { NSIntersectionRange($0.range, range).length > 0 }))
                }
            }
        }
        work = job
        worker.async(execute: job)
        for (_, reply) in superseded { reply(.failure(HighlightProvidingError.operationCancelled)) }
    }

    private static func capture(_ tag: String?) -> CaptureName? {
        switch tag {
        case "typ-comment": .comment
        case "typ-key", "typ-op", "typ-marker", "typ-math-op": .keyword
        case "typ-func", "typ-label", "typ-ref", "typ-heading", "typ-link": .function
        case "typ-str", "typ-math-delim", "typ-raw": .string
        case "typ-num", "typ-pol", "typ-escape": .number
        default: nil
        }
    }
}

private final class DiagnosticOverlay: NSView {
    private weak var editor: TextView?
    var markings: [EditorLSPDiagnostic] = [] { didSet { needsDisplay = true } }

    init(editor: TextView) {
        self.editor = editor
        super.init(frame: editor.bounds)
        autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let editor, let layout = editor.layoutManager else { return }
        for marking in markings where NSMaxRange(marking.range) <= editor.textStorage.length {
            (marking.warning ? NSColor.systemOrange : NSColor.systemRed).setStroke()
            for rect in layout.rectsFor(range: marking.range) where rect.intersects(dirtyRect) {
                let path = NSBezierPath()
                let y = rect.maxY - 2
                path.lineWidth = 1
                path.move(to: NSPoint(x: rect.minX, y: y))
                var x = rect.minX + 2
                var delta: CGFloat = -1.3
                while x <= rect.maxX + 1 {
                    path.line(to: NSPoint(x: x, y: y + delta))
                    delta = -delta
                    x += 2
                }
                path.stroke()
            }
        }
    }
}
