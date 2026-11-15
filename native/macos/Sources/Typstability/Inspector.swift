import AppKit
import SwiftUI

struct Inspector: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var languageServer: TinymistSession
    @AppStorage("editorTheme") private var theme = EditorTheme.githubAuto
    @AppStorage("tinymistPath") private var tinymistPath = ""
    @State private var sourceCommand: SourceEditorCommand?
    @State private var commandTarget: String?
    @State private var showLanguageSettings = false

    var body: some View {
        Group {
            if workspace.showingStyles {
                styles
            } else if let element = workspace.selected {
                switch element.kind {
                case .typst: textBox(element).id(element.id)
                case .image: ImageCrop(workspace: workspace, element: element).id(element.id)
                case .stroke: empty
                }
            } else {
                empty
            }
        }
        .background(.background)
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 0) {
            header("Inspector")
            Divider()
            ContentUnavailableView("Select an object", systemImage: "sidebar.right",
                                   description: Text("Select a text box or image on the page to edit it."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func textBox(_ element: Element) -> some View {
        let request = element.compileRequest(prelude: workspace.document?.prelude ?? "")
        let diagnostics = diagnostics(workspace.previews[request.id], for: request)
        return VStack(alignment: .leading, spacing: 0) {
            header("Text Box", detail: dimensions(request.width, request.height))
            Form {
                TextField("Top Inset", value: Binding(get: { element.topInset ?? 4 }, set: { value in
                    if value.isFinite { workspace.updateSelected(group: "inset-\(element.id)") { $0.topInset = max(0, min(200, value)) } }
                }), format: .number)
                TextField("Fill (Typst)", text: Binding(get: { element.pageFill ?? "" }, set: { value in
                    workspace.updateSelected(group: "fill-\(element.id)") { $0.pageFill = value }
                }), prompt: Text("Inherit shared fill"))
                .disableAutocorrection(true)
                .help("Enter a Typst color expression or none for transparency.")
                Button("Edit Document Styles") { workspace.showingStyles = true }
            }
            .padding([.horizontal, .bottom], 12)
            sourceBar("Typst Source", target: request.id, canDelete: true)
            SourceEditor(text: Binding(get: {
                workspace.selected?.id == element.id ? workspace.selected?.source ?? "" : element.source ?? ""
            }, set: { value in
                guard workspace.selected?.id == element.id else { return }
                workspace.updateSelected(group: "source-\(element.id)") { $0.source = value }
            }), request: request, diagnostics: diagnostics, theme: theme, languageServer: languageServer,
                         focusRequest: workspace.editorFocusVersion == 0 ? nil : workspace.editorFocusVersion,
                         command: commandTarget == request.id ? sourceCommand : nil)
            DiagnosticList(diagnostics: diagnostics)
        }
    }

    private var styles: some View {
        let request = workspace.stylesRequest
        let diagnostics = diagnostics(workspace.stylesPreview, for: request)
        return VStack(alignment: .leading, spacing: 0) {
            header("Document Styles")
            Form {
                TextField("Shared Font Size", value: Binding(get: {
                    sharedSize(in: workspace.document?.prelude ?? "") ?? 12
                }, set: { size in
                    guard size.isFinite, (1...200).contains(size) else { return }
                    workspace.edit(group: "font-size") { document in
                        let prefix = document.prelude.replacingOccurrences(of: sizePattern, with: "", options: .regularExpression)
                            .trimmingCharacters(in: .newlines)
                        document.prelude = prefix + (prefix.isEmpty ? "" : "\n") + "#set text(size: \(size)pt)"
                    }
                }), format: .number)
                TextField("Top Padding for New Boxes", value: Binding(get: { workspace.document?.defaultTopInset ?? 4 }, set: { value in
                    if value.isFinite { workspace.edit(group: "default-inset") { $0.defaultTopInset = max(0, min(200, value)) } }
                }), format: .number)
                Button("Apply Padding to Existing Boxes") { workspace.applyDefaultInset() }
            }
            .padding([.horizontal, .bottom], 12)
            sourceBar("Shared Styles Source", target: request.id)
            SourceEditor(text: Binding(get: { workspace.document?.prelude ?? "" }, set: { value in
                workspace.edit(group: "prelude") { $0.prelude = value }
            }), request: request, section: .prelude, diagnostics: diagnostics, theme: theme,
                         languageServer: languageServer, command: commandTarget == request.id ? sourceCommand : nil)
                .id(request.id)
            DiagnosticList(diagnostics: diagnostics)
        }
    }

    private var sizePattern: String { #"(?:^|\n)#set text\(size: ([0-9]+(?:\.[0-9]+)?)pt\)\s*$"# }

    private func diagnostics(_ preview: Preview?, for request: CompileRequest) -> [TypstDiagnostic] {
        guard let preview, preview.request == request else { return [] }
        return preview.diagnostics
    }

    private func sharedSize(in source: String) -> Double? {
        guard let pattern = try? NSRegularExpression(pattern: sizePattern),
              let match = pattern.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)),
              let value = Range(match.range(at: 1), in: source) else { return nil }
        return Double(source[value])
    }

    private func header(_ title: String, detail: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.headline)
            if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            Spacer()
            Button {
                if workspace.showingStyles { workspace.showingStyles = false } else { workspace.showInspector = false }
            } label: { Image(systemName: "xmark").font(.caption.weight(.semibold)) }
            .buttonStyle(.borderless)
            .help("Close Inspector")
        }
        .padding(12)
    }

    private func sourceBar(_ title: String, target: String, canDelete: Bool = false) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                Text(title).font(.caption.weight(.semibold))
                Spacer(minLength: 4)
                Button {
                    commandTarget = target
                    sourceCommand = SourceEditorCommand(action: .find)
                } label: { Image(systemName: "magnifyingglass") }
                .help("Find and Replace")
                Button {
                    commandTarget = target
                    sourceCommand = SourceEditorCommand(action: .format)
                } label: { Image(systemName: "text.alignleft") }
                .help("Format Typst (⇧⌥F)")
                Button {
                    showLanguageSettings.toggle()
                } label: { Image(systemName: languageServer.running ? "bolt.circle.fill" : "bolt.circle") }
                .help(languageServer.status)
                .popover(isPresented: $showLanguageSettings) { intelligence }
                if canDelete {
                    Button(role: .destructive) { workspace.deleteSelected() } label: { Image(systemName: "trash") }
                    .help("Delete Text Box")
                }
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            Divider()
        }
    }

    private var intelligence: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Typst Intelligence").font(.headline)
            Text(languageServer.status).foregroundStyle(.secondary)
            HStack {
                if languageServer.running {
                    Button("Disconnect") { languageServer.disconnect() }
                } else {
                    Button("Connect") { languageServer.connect(executablePath: tinymistPath.isEmpty ? nil : tinymistPath) }
                        .buttonStyle(.borderedProminent)
                    Button("Choose Tinymist…") {
                        let picker = NSOpenPanel()
                        picker.begin { response in
                            if response == .OK, let url = picker.url {
                                tinymistPath = url.path
                                languageServer.connect(executablePath: url.path)
                            }
                        }
                    }
                }
            }
        }
        .padding()
        .frame(minWidth: 250, maxWidth: 350, alignment: .leading)
    }
}

private struct DiagnosticList: View {
    let diagnostics: [TypstDiagnostic]
    @State private var expanded = false

    var body: some View {
        if !diagnostics.isEmpty {
            Divider()
            DisclosureGroup(isExpanded: $expanded) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(Array(diagnostics.enumerated()), id: \.offset) { _, diagnostic in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(diagnostic.message).textSelection(.enabled)
                                if let hint = diagnostic.hint { Text(hint).foregroundStyle(.secondary).textSelection(.enabled) }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 5)
                }
                .frame(maxHeight: 150)
            } label: {
                Label("\(diagnostics.count) \(diagnostics.count == 1 ? "Diagnostic" : "Diagnostics")",
                      systemImage: "exclamationmark.triangle")
            }
            .font(.caption)
            .padding(8)
        }
    }
}

private struct ImageCrop: View {
    @ObservedObject var workspace: Workspace
    let element: Element
    @State private var draft: Box
    @State private var original: NSImage?

    private static let full = Box(CGRect(x: 0, y: 0, width: 1, height: 1))
    private var applied: Box { element.crop ?? Self.full }

    init(workspace: Workspace, element: Element) {
        self.workspace = workspace
        self.element = element
        _draft = State(initialValue: element.crop ?? Self.full)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Image Crop").font(.headline)
                Spacer()
                Button { workspace.showInspector = false } label: { Image(systemName: "xmark") }
                    .help("Close Inspector")
            }
            .buttonStyle(.borderless)
            .padding(12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let original {
                        let ratio = original.size.width / max(1, original.size.height)
                        GeometryReader { proxy in
                            cropPreview(original, size: proxy.size)
                        }
                        .aspectRatio(ratio, contentMode: .fit)
                        .frame(maxHeight: 240)
                        .frame(maxWidth: .infinity)
                    }
                    Text("Drag over the image or set the crop edges.").font(.caption).foregroundStyle(.secondary)
                    Form {
                        edge("Left", horizontal: true, leading: true)
                        edge("Top", horizontal: false, leading: true)
                        edge("Right", horizontal: true, leading: false)
                        edge("Bottom", horizontal: false, leading: false)
                    }
                    HStack {
                        Button("Apply Crop") {
                            workspace.updateSelected { $0.crop = draft == Self.full ? nil : draft }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(draft == applied)
                        Button("Cancel") { draft = applied }.disabled(draft == applied)
                        Button("Reset Crop") { workspace.updateSelected { $0.crop = nil } }.disabled(element.crop == nil)
                    }
                }
                .padding(12)
            }
            Divider()
            HStack {
                Text(dimensions(element.frame.width, element.frame.height))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(role: .destructive) { workspace.deleteSelected() } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .help("Delete Image")
            }
            .padding(12)
        }
        .onAppear { original = element.imageData.flatMap(NSImage.init(data:)) }
        .onChange(of: element.crop) { _, _ in draft = applied }
    }

    private func cropPreview(_ image: NSImage, size: CGSize) -> some View {
        let ratio = min(size.width / image.size.width, size.height / image.size.height)
        let width = ratio * image.size.width, height = ratio * image.size.height
        return ZStack(alignment: .topLeading) {
            Image(nsImage: image).resizable().frame(width: width, height: height)
            Path { path in
                path.addRect(CGRect(x: 0, y: 0, width: width, height: height))
                path.addRect(CGRect(x: draft.x * width, y: draft.y * height,
                                    width: draft.width * width, height: draft.height * height))
            }
            .fill(.black.opacity(0.38), style: FillStyle(eoFill: true))
            Rectangle()
                .strokeBorder(.white, lineWidth: 1)
                .frame(width: draft.width * width, height: draft.height * height)
                .offset(x: draft.x * width, y: draft.y * height)
        }
        .frame(width: width, height: height)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 1).onChanged { value in
            guard width > 0, height > 0 else { return }
            let from = CGPoint(x: max(0, min(1, value.startLocation.x / width)), y: max(0, min(1, value.startLocation.y / height)))
            let to = CGPoint(x: max(0, min(1, value.location.x / width)), y: max(0, min(1, value.location.y / height)))
            guard abs(from.x - to.x) >= 0.01, abs(from.y - to.y) >= 0.01 else { return }
            draft = Box(CGRect(x: min(from.x, to.x), y: min(from.y, to.y),
                               width: abs(from.x - to.x), height: abs(from.y - to.y)))
        })
        .accessibilityLabel("Original image and crop selection")
        .frame(width: size.width, height: size.height)
    }

    private func edge(_ title: String, horizontal: Bool, leading: Bool) -> some View {
        let position = horizontal ? draft.x : draft.y
        let length = horizontal ? draft.width : draft.height
        return TextField(title, value: Binding(get: {
            leading ? position : max(0, 1 - (position + length))
        }, set: { value in
            guard value.isFinite else { return }
            let opposite = leading ? 1 - position - length : position
            let bounded = min(max(0, 0.99 - opposite), max(0, value))
            let nextPosition = leading ? bounded : position
            let nextLength = 1 - opposite - bounded
            if horizontal { draft.x = nextPosition; draft.width = nextLength }
            else { draft.y = nextPosition; draft.height = nextLength }
        }), format: .percent.precision(.fractionLength(0...2)))
    }
}

private func dimensions(_ width: Double, _ height: Double) -> String {
    let precision = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0))
    return "\(width.formatted(precision)) × \(height.formatted(precision)) pt"
}
