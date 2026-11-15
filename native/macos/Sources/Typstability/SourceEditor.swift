import AppKit
import CoreText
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

    fileprivate func palette(appearance: NSAppearance) -> EditorPalette {
        switch self {
        case .githubAuto:
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return (dark ? Self.githubDark : .githubLight).palette(appearance: appearance)
        case .githubLight: return EditorPalette(0xFFFFFF, 0x24292F, 0xDDF4FF, 0x6E7781, 0xCF222E, 0x0550AE, 0x0A3069, 0x8250DF, false)
        case .githubDark: return EditorPalette(0x0D1117, 0xE6EDF3, 0x264F78, 0x8B949E, 0xFF7B72, 0x79C0FF, 0xA5D6FF, 0xD2A8FF, true)
        case .catppuccinLatte: return EditorPalette(0xEFF1F5, 0x4C4F69, 0xCCD0DA, 0x7C7F93, 0x8839EF, 0x1E66F5, 0x237910, 0xAE4700, false)
        case .catppuccinFrappe: return EditorPalette(0x303446, 0xC6D0F5, 0x51576D, 0x949CBB, 0xCA9EE6, 0x8CAAEE, 0xA6D189, 0xEF9F76, true)
        case .catppuccinMacchiato: return EditorPalette(0x24273A, 0xCAD3F5, 0x494D64, 0x939AB7, 0xC6A0F6, 0x8AADF4, 0xA6DA95, 0xF5A97F, true)
        case .catppuccinMocha: return EditorPalette(0x1E1E2E, 0xCDD6F4, 0x45475A, 0x9399B2, 0xCBA6F7, 0x89B4FA, 0xA6E3A1, 0xFAB387, true)
        case .monokaiLight: return EditorPalette(0xFAFAF7, 0x383830, 0xDCD9EF, 0x737367, 0xB61957, 0x006D80, 0x766600, 0x7440A6, false)
        case .monokaiDark: return EditorPalette(0x272822, 0xF8F8F2, 0x49483E, 0xA8A47E, 0xF92672, 0x66D9EF, 0xE6DB74, 0xAE81FF, true)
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
    let dark: Bool

    init(_ background: Int, _ foreground: Int, _ selection: Int, _ comment: Int,
         _ keyword: Int, _ function: Int, _ string: Int, _ number: Int, _ dark: Bool) {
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
        self.dark = dark
    }

    func color(for tag: String) -> NSColor {
        switch tag {
        case "typ-comment": comment
        case "typ-key", "typ-op", "typ-marker", "typ-math-op": keyword
        case "typ-func", "typ-label", "typ-ref", "typ-heading", "typ-link": function
        case "typ-str", "typ-math-delim", "typ-raw": string
        case "typ-num", "typ-pol", "typ-escape": number
        case "typ-error": dark ? .systemPink : .systemRed
        default: foreground
        }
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
    let folds: [Span]
}

struct SourceEditor: NSViewRepresentable {
    @Binding var text: String
    let request: CompileRequest
    var section: EditorSourceSection = .source
    var diagnostics: [TypstDiagnostic] = []
    var theme: EditorTheme = .githubAuto
    var languageServer: TinymistSession?
    var focusRequest: Int?
    var command: SourceEditorCommand?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let manager = SourceLayoutManager()
        let storage = NSTextStorage()
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        container.widthTracksTextView = true

        let editor = CodeTextView(frame: .zero, textContainer: container)
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.usesFindBar = true
        editor.isIncrementalSearchingEnabled = true
        editor.isGrammarCheckingEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainerInset = NSSize(width: 8, height: 9)
        editor.setAccessibilityLabel(section == .source ? "Typst source" : "Shared styles source")

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.documentView = editor
        scroll.verticalRulerView = SourceRuler(scrollView: scroll, editor: editor)
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        editor.delegate = context.coordinator
        storage.delegate = context.coordinator
        manager.delegate = manager
        editor.coordinator = context.coordinator
        context.coordinator.setUp(editor)

        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update(with: self)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.dismantle()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate, @preconcurrency NSTextStorageDelegate {
        private var parent: SourceEditor
        private weak var editor: CodeTextView?
        private var updating = false
        private var syntax: SyntaxResponse?
        private var syntaxTask: DispatchWorkItem?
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
        private var commandID: UUID?
        private var focusID: Int?
        private var formatting = false

        init(_ parent: SourceEditor) { self.parent = parent }

        fileprivate func setUp(_ editor: CodeTextView) {
            self.editor = editor
            applyTheme()
            update(with: parent)
        }

        func update(with parent: SourceEditor) {
            guard let editor else { return }
            let changedTheme = self.parent.theme != parent.theme
            self.parent = parent
            if editor.string != parent.text {
                updating = true
                closeCompletion()
                closeHover()
                snippet = []
                editor.sourceLayout?.folded = []
                let location = min(editor.selectedRange().location, parent.text.utf16.count)
                let undo = editor.undoManager
                undo?.disableUndoRegistration()
                editor.string = parent.text
                editor.setSelectedRange(NSRange(location: location, length: 0))
                undo?.enableUndoRegistration()
                updating = false
                syntax = nil
                scheduleSyntax()
            }
            if changedTheme || editor.font == nil { applyTheme() }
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
            if let focus = parent.focusRequest, focusID != focus {
                focusID = focus
                DispatchQueue.main.async { [weak editor] in
                    if let editor { editor.window?.makeFirstResponder(editor) }
                }
            }
            if let command = parent.command, commandID != command.id {
                commandID = command.id
                DispatchQueue.main.async { [weak self] in
                    switch command.action {
                    case .find: self?.editor?.showFind()
                    case .format: self?.format()
                    }
                }
            }
        }

        func dismantle() {
            syntaxTask?.cancel()
            closeCompletion()
            closeHover()
            server?.detach(owner: owner)
            server = nil
        }

        fileprivate func applyTheme() {
            guard let editor else { return }
            let palette = parent.theme.palette(appearance: editor.effectiveAppearance)
            editor.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            editor.textColor = palette.foreground
            editor.insertionPointColor = palette.foreground
            editor.backgroundColor = palette.background
            editor.enclosingScrollView?.backgroundColor = palette.background
            editor.enclosingScrollView?.verticalRulerView?.needsDisplay = true
            editor.selectedTextAttributes = [.backgroundColor: palette.selection, .foregroundColor: palette.foreground]
            applySyntax()
        }

        func textDidChange(_ notification: Notification) {
            guard !updating, let editor else { return }
            let text = editor.string
            closeCompletion()
            closeHover()
            syntax = nil
            languageDiagnostics = []
            editor.enclosingScrollView?.verticalRulerView?.needsDisplay = true
            editor.sourceLayout?.markings = []
            editor.needsDisplay = true
            scheduleSyntax()
            parent.text = text
            synchronizeLanguage()

            let caret = editor.selectedRange()
            if !applyingCompletion, server?.ready == true, caret.length == 0, caret.location > 0 {
                let preceding = (text as NSString).substring(with: (text as NSString).rangeOfComposedCharacterSequence(at: caret.location - 1))
                if server?.completionTriggers.contains(preceding) == true || Self.isWord(preceding) {
                    let task = DispatchWorkItem { [weak self] in self?.requestCompletion(explicit: false) }
                    completionTask = task
                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250), execute: task)
                }
            }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !updating, let editor else { return }
            let range = editor.selectedRange()
            if range.length == 0,
               let fold = editor.sourceLayout?.folded.first(where: { $0.location < range.location && range.location < NSMaxRange($0) }) {
                editor.sourceLayout?.unfold(fold)
            }
            if completionSource != nil, !applyingCompletion {
                closeCompletion()
            }
        }

        func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                         range editedRange: NSRange, changeInLength delta: Int) {
            guard !updating, editedMask.contains(.editedCharacters), let manager = editor?.sourceLayout else { return }
            let oldRange = NSRange(location: editedRange.location, length: editedRange.length - delta)
            manager.folded = shifted(manager.folded, across: oldRange, delta: delta)
            if !applyingCompletion {
                for index in snippet.indices {
                    let placeholder = snippet[index]
                    if placeholder.location <= oldRange.location, NSMaxRange(oldRange) <= NSMaxRange(placeholder), index == snippetIndex {
                        snippet[index].length += delta
                    } else if placeholder.location >= NSMaxRange(oldRange) {
                        snippet[index].location += delta
                    } else if NSMaxRange(placeholder) > oldRange.location {
                        snippet = []
                        break
                    }
                }
            }
        }

        private func shifted(_ ranges: [NSRange], across edit: NSRange, delta: Int) -> [NSRange] {
            ranges.compactMap { range in
                if NSMaxRange(range) <= edit.location { return range }
                if range.location >= NSMaxRange(edit) {
                    return NSRange(location: range.location + delta, length: range.length)
                }
                return nil
            }
        }

        private func scheduleSyntax() {
            syntaxTask?.cancel()
            guard let text = editor?.string else { return }
            let task = DispatchWorkItem { [weak self] in
                let syntax = try? Engine.call("editorSyntax", ["source": text]) as SyntaxResponse
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.editor?.string == text else { return }
                    self.syntax = syntax
                    self.applySyntax()
                }
            }
            syntaxTask = task
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(50), execute: task)
        }

        private func applySyntax() {
            guard let editor, let manager = editor.sourceLayout else { return }
            editor.enclosingScrollView?.verticalRulerView?.needsDisplay = true
            let length = (editor.string as NSString).length
            let whole = NSRange(location: 0, length: length)
            manager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: whole)
            guard let syntax else { return }
            let palette = parent.theme.palette(appearance: editor.effectiveAppearance)
            for style in syntax.styles {
                guard let tag = style.tag, let range = style.range(in: length) else { continue }
                manager.addTemporaryAttribute(.foregroundColor, value: palette.color(for: tag), forCharacterRange: range)
            }
        }

        private func synchronizeLanguage() {
            guard let editor, let server else { return }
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
            guard let editor, let manager = editor.sourceLayout else { return }
            let text = editor.string as NSString
            let compiler: [EditorLSPDiagnostic] = parent.diagnostics.compactMap { diagnostic in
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
            guard manager.markings != markings else { return }
            manager.markings = markings
            editor.needsDisplay = true
            editor.enclosingScrollView?.verticalRulerView?.needsDisplay = true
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
                    editor.applyEdits([SourceEdit(range: NSRange(location: 0, length: text.utf16.count), text: formatted)],
                                      selection: NSRange(location: location, length: 0), undoName: "Format Typst")
                }
            }
        }

        fileprivate func fold() {
            guard let editor, let manager = editor.sourceLayout else { return }
            let selection = editor.selectedRange()
            let caret = selection.location
            if let existing = manager.folded.first(where: { $0.location <= caret && caret <= NSMaxRange($0) }) {
                manager.unfold(existing)
                return
            }
            let positions = syntax?.folds.compactMap { $0.range(in: editor.string.utf16.count) } ?? []
            let containing = positions.filter { $0.location - 1 <= caret && NSMaxRange($0) >= NSMaxRange(selection) - 1 }
            guard let fold = containing.min(by: { $0.length < $1.length }) else {
                NSSound.beep()
                return
            }
            manager.fold(fold)
            editor.setSelectedRange(NSRange(location: fold.location, length: 0))
        }

        fileprivate func unfoldAll() { editor?.sourceLayout?.unfoldAll() }

        fileprivate func foldRange(onLine line: NSRange) -> NSRange? {
            guard let length = editor?.textStorage?.length, let syntax else { return nil }
            return syntax.folds.lazy.compactMap { $0.range(in: length) }
                .first { $0.location >= line.location && $0.location < NSMaxRange(line) }
        }

        fileprivate func toggleFold(_ range: NSRange) {
            guard let editor, let manager = editor.sourceLayout else { return }
            if manager.folded.contains(range) { manager.unfold(range) }
            else {
                manager.fold(range)
                let selection = editor.selectedRange()
                if NSIntersectionRange(range, selection).length > 0 || NSLocationInRange(selection.location, range) {
                    editor.setSelectedRange(NSRange(location: range.location, length: 0))
                }
            }
        }

        fileprivate func navigateSnippet(backwards: Bool) -> Bool {
            guard let editor, !snippet.isEmpty else { return false }
            let index = snippetIndex + (backwards ? -1 : 1)
            guard snippet.indices.contains(index) else {
                snippet = []
                return false
            }
            snippetIndex = index
            editor.setSelectedRange(snippet[index])
            if index == snippet.count - 1, snippet[index].length == 0 { snippet = [] }
            return true
        }

        fileprivate func requestCompletion(explicit: Bool) {
            guard let editor, let server, let document = languageDocument, editor.window?.firstResponder === editor,
                  !editor.hasMarkedText() else { return }
            let selection = editor.selectedRange()
            guard selection.length == 0 else { return }
            closeCompletion()
            closeHover()
            let text = editor.string as NSString
            let caret = selection.location
            var start = caret
            while start > 0 {
                let range = text.rangeOfComposedCharacterSequence(at: start - 1)
                guard Self.isWord(text.substring(with: range)) else { break }
                start = range.location
            }
            let preceding = caret > 0 ? text.substring(with: text.rangeOfComposedCharacterSequence(at: caret - 1)) : ""
            let trigger = !explicit && server.completionTriggers.contains(preceding) ? preceding : nil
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
            guard let editor, let anchor = editor.anchor(for: selection) else { return }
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
            editor.applyEdits([completion.primary] + completion.additional,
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
            guard let editor, let manager = editor.sourceLayout, let offset = editor.character(at: point) else {
                closeHover()
                return
            }
            if lastHover == offset { return }
            closeHover()
            lastHover = offset
            let task = DispatchWorkItem { [weak self, weak editor] in
                guard let self, let editor else { return }
                let diagnostics = manager.markings.filter { NSLocationInRange(offset, $0.range) }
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
            guard popover?.isShown != true, let editor, let anchor = editor.anchor(for: range) else { return }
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
private final class CodeTextView: NSTextView {
    weak var coordinator: SourceEditor.Coordinator?
    var sourceLayout: SourceLayoutManager? { layoutManager as? SourceLayoutManager }
    private var tracking: NSTrackingArea?
    private var leaveOnTab = false
    private let brackets = ["(": ")", "[": "]", "{": "}", "\"": "\""]

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        coordinator?.applyTheme()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        tracking = area
        addTrackingArea(area)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        coordinator?.hover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        coordinator?.closeHover()
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers == .control, event.keyCode == 49 {
            coordinator?.requestCompletion(explicit: true)
            return
        }
        if modifiers == [.option, .shift], event.charactersIgnoringModifiers?.lowercased() == "f" {
            coordinator?.format()
            return
        }
        if modifiers == [.command, .option], event.charactersIgnoringModifiers?.lowercased() == "l" {
            coordinator?.fold()
            return
        }
        if modifiers.isEmpty, coordinator?.handleCompletionKey(event.keyCode) == true { return }
        if modifiers.isEmpty, event.keyCode == 53 {
            leaveOnTab = true
            coordinator?.closeHover()
            return
        }
        if event.keyCode != 49 { leaveOnTab = false }
        coordinator?.closeHover()
        super.keyDown(with: event)
    }

    override func insertTab(_ sender: Any?) {
        if leaveOnTab {
            leaveOnTab = false
            window?.selectNextKeyView(self)
            return
        }
        if coordinator?.navigateSnippet(backwards: false) == true { return }
        super.insertText("  ", replacementRange: selectedRange())
    }

    override func insertBacktab(_ sender: Any?) {
        if leaveOnTab {
            leaveOnTab = false
            window?.selectPreviousKeyView(self)
            return
        }
        if coordinator?.navigateSnippet(backwards: true) == true { return }
        super.insertBacktab(sender)
    }

    override func insertNewline(_ sender: Any?) {
        if hasMarkedText() { super.insertNewline(sender); return }
        let selection = selectedRange()
        let original = string as NSString
        let line = original.lineRange(for: NSRange(location: selection.location, length: 0))
        let prefix = original.substring(with: NSRange(location: line.location, length: selection.location - line.location))
        let whitespace = String(prefix.prefix { $0 == " " || $0 == "\t" })
        let last = prefix.last.map(String.init)
        let opening = last.flatMap { $0 == "\"" ? nil : brackets[$0] }
        var insertion = "\n" + whitespace + (opening == nil ? "" : "  ")
        let caret = selection.location + insertion.utf16.count
        if let opening, NSMaxRange(selection) < original.length,
           original.substring(with: NSRange(location: NSMaxRange(selection), length: 1)) == opening {
            insertion += "\n" + whitespace
        }
        super.insertText(insertion, replacementRange: selection)
        setSelectedRange(NSRange(location: caret, length: 0))
    }

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        guard !hasMarkedText(), selectedRanges.count == 1, let character = insertString as? String,
              character.count == 1, brackets[character] != nil || brackets.values.contains(character) else {
            super.insertText(insertString, replacementRange: replacementRange)
            return
        }
        let selection = replacementRange.location == NSNotFound ? selectedRange() : replacementRange
        let original = string as NSString
        guard NSMaxRange(selection) <= original.length else {
            super.insertText(insertString, replacementRange: replacementRange)
            return
        }
        var escape = selection.location
        while escape > 0, original.character(at: escape - 1) == 92 { escape -= 1 }
        if !(selection.location - escape).isMultiple(of: 2) {
            super.insertText(insertString, replacementRange: replacementRange)
            return
        }
        if selection.length == 0, brackets.values.contains(character), selection.location < original.length,
           original.substring(with: NSRange(location: selection.location, length: 1)) == character {
            setSelectedRange(NSRange(location: selection.location + 1, length: 0))
        } else if let close = brackets[character] {
            let selected = original.substring(with: selection)
            super.insertText(character + selected + close, replacementRange: selection)
            setSelectedRange(NSRange(location: selection.location + 1, length: selection.length))
        } else { super.insertText(insertString, replacementRange: replacementRange) }
    }

    override func deleteBackward(_ sender: Any?) {
        let range = selectedRange()
        let original = string as NSString
        if !hasMarkedText(), selectedRanges.count == 1, range.length == 0,
           range.location > 0, range.location < original.length {
            let left = original.substring(with: original.rangeOfComposedCharacterSequence(at: range.location - 1))
            let right = original.substring(with: original.rangeOfComposedCharacterSequence(at: range.location))
            if brackets[left] == right {
                super.insertText("", replacementRange: NSRange(location: range.location - 1, length: 2))
                return
            }
        }
        super.deleteBackward(sender)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        menu.addItem(.separator())
        for (title, action) in [
            ("Find and Replace…", #selector(findFromMenu)),
            ("Format Typst", #selector(formatFromMenu)),
            ("Fold or Unfold Block", #selector(foldFromMenu)),
            ("Unfold All Blocks", #selector(unfoldFromMenu))
        ] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        return menu
    }

    @objc private func findFromMenu() { showFind() }
    @objc private func formatFromMenu() { coordinator?.format() }
    @objc private func foldFromMenu() { coordinator?.fold() }
    @objc private func unfoldFromMenu() { coordinator?.unfoldAll() }

    func showFind() {
        window?.makeFirstResponder(self)
        let action = NSMenuItem()
        action.tag = NSTextFinder.Action.showFindInterface.rawValue
        performTextFinderAction(action)
    }

    func applyEdits(_ edits: [SourceEdit], selection: NSRange, undoName: String) {
        guard let first = edits.map(\.range.location).min(), let last = edits.map({ NSMaxRange($0.range) }).max() else { return }
        let range = NSRange(location: first, length: last - first)
        let replacement = NSMutableString(string: (string as NSString).substring(with: range))
        for edit in edits.sorted(by: { $0.range.location > $1.range.location }) {
            replacement.replaceCharacters(in: NSRange(location: edit.range.location - first, length: edit.range.length), with: edit.text)
        }
        let manager = undoManager
        manager?.beginUndoGrouping()
        super.insertText(replacement as String, replacementRange: range)
        setSelectedRange(selection)
        manager?.setActionName(undoName)
        manager?.endUndoGrouping()
    }

    func character(at point: NSPoint) -> Int? {
        guard let manager = layoutManager, let container = textContainer else { return nil }
        let origin = textContainerOrigin
        let position = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
        let glyph = manager.glyphIndex(for: position, in: container)
        guard glyph < manager.numberOfGlyphs else { return nil }
        let rect = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        guard rect.insetBy(dx: -1, dy: -1).contains(position) else { return nil }
        return manager.characterIndexForGlyph(at: glyph)
    }

    func anchor(for range: NSRange) -> NSRect? {
        guard let window else { return nil }
        let screen = firstRect(forCharacterRange: range, actualRange: nil)
        var local = convert(window.convertFromScreen(screen), from: nil)
        local.size.width = max(1, local.width)
        return local.intersects(visibleRect) ? local : nil
    }
}

@MainActor
private final class SourceLayoutManager: NSLayoutManager, @preconcurrency NSLayoutManagerDelegate {
    var markings: [EditorLSPDiagnostic] = []
    var folded: [NSRange] = []

    func fold(_ range: NSRange) {
        folded.append(range)
        refresh(range)
    }

    func unfold(_ range: NSRange) {
        folded.removeAll { $0 == range }
        refresh(range)
    }

    func unfoldAll() {
        let previous = folded
        folded = []
        for range in previous { refresh(range) }
    }

    private func refresh(_ range: NSRange) {
        invalidateGlyphs(forCharacterRange: range, changeInLength: 0, actualCharacterRange: nil)
        invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
        if let view = textContainers.first?.textView {
            view.needsDisplay = true
            view.enclosingScrollView?.verticalRulerView?.needsDisplay = true
        }
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes: UnsafePointer<Int>,
                       font: NSFont, forGlyphRange range: NSRange) -> Int {
        guard !folded.isEmpty else { return 0 }
        var replacement = Array(UnsafeBufferPointer(start: glyphs, count: range.length))
        var markers = Array(UnsafeBufferPointer(start: properties, count: range.length))
        var symbol: UniChar = 0x2026
        var ellipsis: CGGlyph = 0
        CTFontGetGlyphsForCharacters(font, &symbol, &ellipsis, 1)
        for position in markers.indices {
            let character = characterIndexes[position]
            if let fold = folded.first(where: { NSLocationInRange(character, $0) }) {
                if character == fold.location {
                    replacement[position] = ellipsis
                    markers[position] = []
                } else { markers[position] = .null }
            }
        }
        setGlyphs(replacement, properties: markers, characterIndexes: characterIndexes, font: font, forGlyphRange: range)
        return range.length
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction,
                       forControlCharacterAt index: Int) -> NSLayoutManager.ControlCharacterAction {
        folded.contains { NSLocationInRange(index, $0) } ? .zeroAdvancement : action
    }

    override func drawGlyphs(forGlyphRange shown: NSRange, at origin: NSPoint) {
        super.drawGlyphs(forGlyphRange: shown, at: origin)
        guard let container = textContainers.first else { return }
        for diagnostic in markings {
            let glyphs = glyphRange(forCharacterRange: diagnostic.range, actualCharacterRange: nil)
            let visible = NSIntersectionRange(glyphs, shown)
            if visible.length == 0 || folded.contains(where: {
                NSLocationInRange(diagnostic.range.location, $0) && NSMaxRange(diagnostic.range) <= NSMaxRange($0)
            }) { continue }
            (diagnostic.warning ? NSColor.systemOrange : NSColor.systemRed).setStroke()
            enumerateEnclosingRects(forGlyphRange: visible, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { rect, _ in
                let x = rect.minX + origin.x
                let y = rect.maxY + origin.y - 1
                let width = max(4, rect.width)
                let path = NSBezierPath()
                path.move(to: NSPoint(x: x, y: y))
                for step in 1...max(1, Int(width / 2)) {
                    path.line(to: NSPoint(x: x + CGFloat(step * 2), y: y + (step.isMultiple(of: 2) ? 0 : -1.5)))
                }
                path.lineWidth = 1
                path.stroke()
            }
        }
    }
}

@MainActor
private final class SourceRuler: NSRulerView {
    private weak var editor: CodeTextView?
    private var numberedText: String?
    private var starts = [0]
    private var visibleFolds: [(NSRect, NSRange)] = []

    init(scrollView: NSScrollView, editor: CodeTextView) {
        self.editor = editor
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = editor
        ruleThickness = 45
    }

    required init(coder: NSCoder) { fatalError("SourceRuler is instantiated in code.") }

    override var isFlipped: Bool { true }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let editor, let layout = editor.sourceLayout, let container = editor.textContainer else { return }
        let source = editor.string as NSString
        if numberedText != editor.string {
            numberedText = editor.string
            starts = [0]
            var offset = 0
            while offset < source.length {
                let line = source.lineRange(for: NSRange(location: offset, length: 0))
                offset = NSMaxRange(line)
                if offset < source.length || [10, 13, 0x2028, 0x2029].contains(source.character(at: offset - 1)) {
                    starts.append(offset)
                }
            }
        }

        visibleFolds = []
        editor.backgroundColor.setFill()
        bounds.fill()
        editor.textColor?.withAlphaComponent(0.13).setStroke()
        let edge = NSBezierPath()
        edge.move(to: NSPoint(x: bounds.maxX - 0.5, y: bounds.minY))
        edge.line(to: NSPoint(x: bounds.maxX - 0.5, y: bounds.maxY))
        edge.stroke()
        let origin = editor.textContainerOrigin
        let visible = editor.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        let labels: [NSAttributedString.Key: Any] = [
            .foregroundColor: editor.textColor?.withAlphaComponent(0.56) ?? NSColor.secondaryLabelColor,
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        ]

        func drawLine(_ index: Int, top: NSPoint, height: CGFloat) {
            let y = convert(NSPoint(x: origin.x + top.x, y: origin.y + top.y), from: editor).y
            let string = NSAttributedString(string: String(index + 1), attributes: labels)
            let size = string.size()
            string.draw(at: NSPoint(x: 27 - size.width, y: y + (height - size.height) / 2))
            guard source.length > 0, starts[index] < source.length else { return }
            let line = NSRange(location: starts[index], length: (index + 1 < starts.count ? starts[index + 1] : source.length) - starts[index])
            if let fold = editor.coordinator?.foldRange(onLine: line) {
                let box = NSRect(x: 29, y: y, width: 15, height: height)
                visibleFolds.append((box, fold))
                let folded = layout.folded.contains(fold)
                let name = folded ? "chevron.right" : "chevron.down"
                let symbol = NSImage(systemSymbolName: name, accessibilityDescription: folded ? "Unfold" : "Fold")
                symbol?.draw(in: NSRect(x: 32, y: y + (height - 8) / 2, width: 8, height: 8),
                             from: .zero, operation: .sourceOver, fraction: 0.65, respectFlipped: true, hints: nil)
            } else if let diagnostic = layout.markings.first(where: { NSIntersectionRange(line, $0.range).length > 0 }) {
                let box = NSRect(x: 34, y: y + (height - 4) / 2, width: 4, height: 4)
                (diagnostic.warning ? NSColor.systemOrange : NSColor.systemRed).setFill()
                NSBezierPath(ovalIn: box).fill()
            }
        }

        layout.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, range, _ in
            let offset = layout.characterIndexForGlyph(at: range.location)
            let line = self.lineNumber(at: offset)
            if self.starts[line] == offset { drawLine(line, top: fragment.origin, height: fragment.height) }
        }
        if starts.last == source.length, layout.extraLineFragmentTextContainer === container {
            let fragment = layout.extraLineFragmentRect
            drawLine(starts.count - 1, top: fragment.origin, height: fragment.height)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let fold = visibleFolds.first(where: { $0.0.contains(point) })?.1 {
            editor?.coordinator?.toggleFold(fold)
        }
    }

    private func lineNumber(at offset: Int) -> Int {
        var low = 0
        var high = starts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= offset { low = mid }
            else { high = mid - 1 }
        }
        return low
    }
}
