import AppKit
import SwiftUI

@main
struct Launcher {
    @MainActor
    static func main() {
        let arguments = CommandLine.arguments
        if arguments.count == 3 && arguments[1] == "--mcp" {
            MCP.run(socket: arguments[2])
        } else {
            TypstabilityApp.main()
        }
    }
}

enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: Self { self }
    var title: String { rawValue.capitalized }
    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var workspace: Workspace? {
        didSet {
            if !files.isEmpty {
                let url = files.removeFirst()
                workspace?.importFile(url)
            }
        }
    }
    private var files: [URL] = []

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let first = urls.first else { return }
        if let workspace { workspace.importFile(first) }
        else { files = [first] }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if workspace?.flush() == false {
            let alert = NSAlert()
            alert.messageText = "The current project could not be saved"
            alert.informativeText = "Keep Typstability open to retry saving or export an editable project."
            alert.addButton(withTitle: "Keep Open")
            alert.addButton(withTitle: "Quit Without Saving")
            if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        }
        workspace?.stopAgent()
        return .terminateNow
    }
}

struct TypstabilityApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var workspace = Workspace()
    @AppStorage("appAppearance") private var appearance = AppAppearance.system
    @AppStorage("automaticTypstCompletion") private var automaticTypstCompletion = false

    var body: some Scene {
        Window("Typstability", id: "main") {
            RootView(workspace: workspace)
                .preferredColorScheme(appearance.scheme)
                .frame(minWidth: 690, minHeight: 500)
                .onAppear { delegate.workspace = workspace }
        }
        .defaultSize(width: 1250, height: 850)
        .commands { WorkspaceCommands(workspace: workspace) }

        Settings {
            Form {
                Picker("Appearance", selection: $appearance) {
                    ForEach(AppAppearance.allCases) { Text($0.title).tag($0) }
                }
                EditorThemePicker()
                Toggle("Show Typst Completions While Typing", isOn: $automaticTypstCompletion)
            }
            .padding(20)
            .frame(width: 340)
            .preferredColorScheme(appearance.scheme)
        }
    }
}

struct EditorThemePicker: View {
    @AppStorage("editorTheme") private var theme = EditorTheme.githubAuto
    var body: some View {
        Picker("Editor Theme", selection: $theme) {
            ForEach(EditorTheme.allCases) { Text($0.title).tag($0) }
        }
    }
}

private struct WorkspaceCommands: Commands {
    @ObservedObject var workspace: Workspace

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Blank Project") { workspace.newDocument() }
                .keyboardShortcut("n")
                .disabled(workspace.busy)
            Button("Open PDF or Project…") { workspace.chooseImport() }
                .keyboardShortcut("o")
                .disabled(workspace.busy)
            Button("Return to Projects") { workspace.closeProject() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(workspace.project == nil || workspace.busy)
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save") { workspace.save() }
                .keyboardShortcut("s")
                .disabled(workspace.project == nil)
            Button("Export PDF…") { workspace.export(pdf: true) }
                .keyboardShortcut("e")
                .disabled(workspace.project == nil || workspace.busy)
            Button("Export Editable Project…") { workspace.export(pdf: false) }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(workspace.project == nil || workspace.busy)
        }
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") { workspace.undo() }
                .keyboardShortcut("z")
                .disabled(!workspace.canUndo)
            Button("Redo") { workspace.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!workspace.canRedo)
        }
        CommandGroup(after: .pasteboard) {
            Button("Paste Image") { _ = workspace.pasteImage() }
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .disabled(workspace.busy)
        }
        CommandMenu("Document") {
            Button("Insert Blank Page") { workspace.insertPage() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(workspace.project == nil)
            Button("Insert Image…") { workspace.chooseImages() }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(workspace.project == nil || workspace.busy)
            Button("Document Styles") {
                workspace.showingStyles = true
                workspace.showInspector = true
            }
            .disabled(workspace.project == nil)
            Divider()
            Toggle("Show Alignment Grid", isOn: $workspace.showGrid)
            Toggle("Snap to Grid and Objects", isOn: $workspace.snap)
        }
        CommandGroup(after: .toolbar) {
            Toggle("Show Pages", isOn: $workspace.showPages)
                .disabled(workspace.project == nil)
            Toggle("Show Inspector", isOn: $workspace.showInspector)
                .disabled(workspace.project == nil)
            Divider()
            Button("Zoom In") { workspace.zoom = min(5, workspace.zoom * 1.25) }
                .keyboardShortcut("+")
                .disabled(workspace.project == nil)
            Button("Zoom Out") { workspace.zoom = max(0.1, workspace.zoom / 1.25) }
                .keyboardShortcut("-")
                .disabled(workspace.project == nil)
            Button("Actual Size") { workspace.zoom = 1 }
                .keyboardShortcut("0")
                .disabled(workspace.project == nil)
        }
    }
}

private struct RootView: View {
    @ObservedObject var workspace: Workspace
    @StateObject private var tinymist = TinymistSession()

    var body: some View {
        Group {
            if let project = workspace.project {
                EditorWorkspace(workspace: workspace, languageServer: tinymist)
                    .id(project.id)
            } else {
                LibraryView(workspace: workspace)
            }
        }
        .navigationTitle(workspace.document?.name ?? "Typstability")
        .alert("Typstability", isPresented: Binding(get: { workspace.failure != nil }, set: {
            if !$0 { workspace.failure = nil }
        })) {
            Button("OK") { workspace.failure = nil }
        } message: { Text(workspace.failure ?? "") }
        .onChange(of: workspace.project?.id) { _, _ in tinymist.disconnect() }
    }
}

private struct EditorWorkspace: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var languageServer: TinymistSession
    @AppStorage("inspectorWidth") private var inspectorWidth = 340.0
    @State private var fitRequest = 0
    @State private var renaming = false
    @State private var name = ""
    @State private var showAgent = false
    @State private var widthAtDragStart: Double?

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { proxy in
                if workspace.showInspector && proxy.size.width < 810 {
                    VSplitView {
                        pageArea.frame(minHeight: 180)
                        Inspector(workspace: workspace, languageServer: languageServer).frame(minHeight: 190, idealHeight: 265)
                    }
                } else {
                    HStack(spacing: 0) {
                        pageArea
                        if workspace.showInspector {
                            splitter
                            Inspector(workspace: workspace, languageServer: languageServer)
                                .frame(width: min(inspectorWidth, proxy.size.width * 0.48))
                        }
                    }
                }
            }
            Divider()
            statusBar
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button { workspace.closeProject() } label: { Label("Projects", systemImage: "chevron.left") }
                    .help("Return to Projects")
                    .disabled(workspace.busy)
                Button { workspace.showPages.toggle() } label: { Label("Pages", systemImage: "sidebar.left") }
                    .help("Toggle Page Thumbnails")
            }
            ToolbarItemGroup(placement: .principal) {
                Picker("Tool", selection: $workspace.tool) {
                    ForEach(CanvasTool.allCases) { tool in
                        Label(tool.title, systemImage: tool.icon).help(tool.title).tag(tool)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 145)
                Menu {
                    Button("Image…") { workspace.chooseImages() }
                    Button("Blank Page") { workspace.insertPage() }
                } label: { Label("Insert", systemImage: "plus") }
                .help("Insert Image or Blank Page")
                Menu {
                    Toggle("Show Grid", isOn: $workspace.showGrid)
                    Toggle("Snap to Grid and Objects", isOn: $workspace.snap)
                } label: { Label("Alignment", systemImage: "grid") }
                .help("Alignment")
                Button {
                    workspace.showingStyles.toggle()
                    workspace.showInspector = true
                } label: { Label("Document Styles", systemImage: "curlybraces") }
                .help("Document Styles")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button { workspace.showInspector.toggle() } label: { Label("Inspector", systemImage: "sidebar.right") }
                    .help("Toggle Inspector")
                Menu {
                    Button("PDF Document…") { workspace.export(pdf: true) }
                    Button("Editable Project…") { workspace.export(pdf: false) }
                } label: { Label("Export", systemImage: "square.and.arrow.up") }
                .disabled(workspace.busy)
            }
        }
        .alert("Rename Project", isPresented: $renaming) {
            TextField("Project Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { if let id = workspace.project?.id { workspace.rename(id, to: name) } }
        }
    }

    private var pageArea: some View {
        HStack(spacing: 0) {
            if workspace.showPages {
                PageRail(workspace: workspace)
                    .frame(width: 122)
                Divider()
            }
            DocumentCanvas(workspace: workspace, fitRequest: fitRequest)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 300)
    }

    private var splitter: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(width: 1)
            .padding(.horizontal, 3)
            .background(.background)
            .contentShape(Rectangle())
            .onHover { hovered in if hovered { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if widthAtDragStart == nil { widthAtDragStart = inspectorWidth }
                    inspectorWidth = max(255, min(620, (widthAtDragStart ?? inspectorWidth) - value.translation.width))
                }
                .onEnded { _ in widthAtDragStart = nil })
            .onTapGesture(count: 2) { inspectorWidth = 340 }
            .accessibilityLabel("Inspector width")
            .accessibilityAdjustableAction { direction in
                if direction == .increment { inspectorWidth = min(620, inspectorWidth + 16) }
                if direction == .decrement { inspectorWidth = max(255, inspectorWidth - 16) }
            }
    }

    private var statusBar: some View {
        HStack(spacing: 10) {
            Button {
                name = workspace.document?.name ?? ""
                renaming = true
            } label: {
                Label(workspace.document?.name ?? "Untitled", systemImage: "pencil")
                    .lineLimit(1)
            }
            .help("Rename Project")
            Text(workspace.saveStatus)
                .foregroundStyle(workspace.saveStatus == "Save failed" ? Color.red : .secondary)
                .accessibilityAddTraits(.updatesFrequently)
            if workspace.busy { ProgressView().controlSize(.small).scaleEffect(0.65).accessibilityLabel("Working") }
            if workspace.tool == .draw || workspace.tool == .erase {
                Divider().frame(height: 14)
                if workspace.tool == .draw {
                    ColorPicker("Pen Color", selection: $workspace.penColor, supportsOpacity: false).labelsHidden()
                    Slider(value: $workspace.penRadius, in: 1...12, step: 0.5).frame(width: 64)
                        .accessibilityLabel("Pen Radius")
                        .help("Pen Radius")
                } else {
                    Slider(value: $workspace.eraserRadius, in: 4...32, step: 1).frame(width: 64)
                        .accessibilityLabel("Eraser Radius")
                        .help("Eraser Radius")
                }
            }
            Spacer(minLength: 4)
            Button { workspace.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(!workspace.canUndo)
                .help("Undo")
            Button { workspace.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .disabled(!workspace.canRedo)
                .help("Redo")
            Divider().frame(height: 14)
            Button { showAgent.toggle() } label: {
                Image(systemName: workspace.agentSocket == nil ? "person.crop.circle" : "person.crop.circle.badge.checkmark")
            }
            .help("Agent Access")
            .popover(isPresented: $showAgent) { agentSettings }
            Divider().frame(height: 14)
            Button { workspace.zoom = max(0.1, workspace.zoom / 1.25) } label: { Image(systemName: "minus") }
                .help("Zoom Out")
            Menu("\(Int((workspace.zoom * 100).rounded()))%") {
                Button("Fit Width") { fitRequest += 1 }
                Divider()
                ForEach([10, 25, 50, 75, 100, 125, 150, 200, 300, 500], id: \.self) { percent in
                    Button("\(percent)%") { workspace.zoom = Double(percent) / 100 }
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Zoom")
            Button { workspace.zoom = min(5, workspace.zoom * 1.25) } label: { Image(systemName: "plus") }
                .help("Zoom In")
        }
        .font(.caption)
        .buttonStyle(.borderless)
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(.bar)
    }

    private var agentSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Agent Access").font(.headline)
            Toggle("Allow local agents to read and edit this project", isOn: Binding(get: {
                workspace.agentSocket != nil
            }, set: { enabled in
                if enabled { workspace.startAgent() } else { workspace.stopAgent() }
            }))
            if let socket = workspace.agentSocket {
                let binary = Bundle.main.executableURL?.path ?? "Typstability"
                Text("Configure your client as a stdio MCP server with this command.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("\"\(binary)\" --mcp \"\(socket)\"")
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                Button("Copy Command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("\"\(binary)\" --mcp \"\(socket)\"", forType: .string)
                }
            }
        }
        .padding(14)
        .frame(width: 330, alignment: .leading)
    }
}

private struct PageRail: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    if let pages = workspace.document?.pages {
                        ForEach(Array(pages.enumerated()), id: \.element.id) { index, page in
                            thumbnail(page, index: index, pages: pages)
                        }
                        Color.clear.frame(height: 16)
                            .dropDestination(for: String.self) { ids, _ in
                                guard let id = ids.first, pages.contains(where: { $0.id == id }) else { return false }
                                workspace.movePage(id, before: nil)
                                return true
                            }
                    }
                }
                .padding(9)
            }
            .onChange(of: workspace.activePageId) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
        .background(.regularMaterial)
        .accessibilityLabel("Pages")
    }

    private func thumbnail(_ page: Page, index: Int, pages: [Page]) -> some View {
        let active = workspace.activePageId == page.id
        let projectId = workspace.project?.id
        return Button {
            workspace.setActivePage(page.id, jump: true)
        } label: {
            VStack(spacing: 4) {
                PageThumbnail(page: page, pdf: workspace.original, previews: workspace.previews)
                    .frame(width: 80, height: 88)
                Text("\(index + 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(active ? Color.accentColor.opacity(0.17) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(page.id)
        .accessibilityLabel("Page \(index + 1)")
        .accessibilityAddTraits(active ? .isSelected : [])
        .onAppear {
            if let projectId {
                DispatchQueue.main.async { workspace.showThumbnail(page.id, projectId: projectId, shown: true) }
            }
        }
        .onDisappear {
            if let projectId {
                DispatchQueue.main.async { workspace.showThumbnail(page.id, projectId: projectId, shown: false) }
            }
        }
        .draggable(page.id)
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first, pages.contains(where: { $0.id == id }) else { return false }
            workspace.movePage(id, before: page.id)
            return true
        }
        .contextMenu {
            Button("Move Up") { workspace.movePage(page.id, before: pages[index - 1].id) }.disabled(index == 0)
            Button("Move Down") { workspace.movePage(page.id, before: index + 2 < pages.count ? pages[index + 2].id : nil) }
                .disabled(index == pages.count - 1)
            Divider()
            Button("Delete Page", role: .destructive) { workspace.deletePage(page.id) }.disabled(pages.count <= 1)
        }
    }
}
