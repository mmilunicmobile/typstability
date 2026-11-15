import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @ObservedObject var workspace: Workspace
    @State private var renameProject: ProjectSummary?
    @State private var proposedName = ""
    @State private var deleteProject: ProjectSummary?
    @State private var receivingDrop = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 10) {
                Text("Projects")
                    .font(.largeTitle.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if workspace.busy {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Working")
                }
                actions
            }
            if workspace.projects.isEmpty {
                emptyState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(workspace.projects) { project in
                    projectRow(project)
                }
                .listStyle(.inset)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(28)
        .frame(maxWidth: 840, maxHeight: .infinity)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay {
            if receivingDrop && !workspace.busy {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .padding(7)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $receivingDrop, perform: acceptDrop)
        .alert("Rename Project", isPresented: renamePresented, presenting: renameProject) { project in
            TextField("Name", text: $proposedName)
            Button("Cancel", role: .cancel) { renameProject = nil }
            Button("Rename") {
                workspace.rename(project.id, to: proposedName)
                renameProject = nil
            }
            .keyboardShortcut(.defaultAction)
        }
        .alert("Delete Project?", isPresented: deletePresented, presenting: deleteProject) { project in
            Button("Cancel", role: .cancel) { deleteProject = nil }
            Button("Delete", role: .destructive) {
                workspace.delete(project.id)
                deleteProject = nil
            }
        } message: { project in
            Text("“\(project.name)” will be removed from this Mac's project library.")
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            Menu {
                Button("Open PDF…", systemImage: "doc.richtext") { workspace.chooseImport([.pdf]) }
                Button("Import Editable Project…", systemImage: "folder") { workspace.chooseImport([.typstability]) }
                Divider()
                Button("Choose Images…", systemImage: "photo.on.rectangle") { workspace.chooseImages() }
                Button("Paste Image", systemImage: "clipboard") {
                    if !workspace.pasteImage() {
                        workspace.failure = "Copy an image or image file before pasting."
                    }
                }
            } label: {
                Label("Import", systemImage: "square.and.arrow.down")
            }
            .fixedSize()
            Button {
                workspace.newDocument()
            } label: {
                Label("New Project", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
        }
        .disabled(workspace.busy)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "doc.on.doc")
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("No Projects Yet")
                .font(.title2.weight(.semibold))
            Text("Create a project, or drop a PDF, editable project, or image here.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
    }

    private func projectRow(_ project: ProjectSummary) -> some View {
        HStack(spacing: 12) {
            Button {
                workspace.open(project.id)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "doc.richtext")
                        .font(.system(size: 23))
                        .foregroundStyle(.secondary)
                        .frame(width: 27)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(project.name)
                            .font(.headline)
                            .lineLimit(1)
                        Text(project.pageCount == 1 ? "1 page" : "\(project.pageCount) pages")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(project.updated, format: .dateTime.month(.abbreviated).day().year())
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the project")
            .disabled(workspace.busy)
            Menu {
                projectActions(project)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 15))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Actions for \(project.name)")
            .disabled(workspace.busy)
        }
        .padding(.vertical, 6)
        .contextMenu { projectActions(project) }
    }

    @ViewBuilder
    private func projectActions(_ project: ProjectSummary) -> some View {
        Group {
            Button("Open", systemImage: "arrow.up.right.square") { workspace.open(project.id) }
            Button("Rename…", systemImage: "pencil") {
                proposedName = project.name
                renameProject = project
            }
            Button("Duplicate", systemImage: "plus.square.on.square") { workspace.duplicate(project.id) }
            Divider()
            Button("Delete…", systemImage: "trash", role: .destructive) { deleteProject = project }
        }
        .disabled(workspace.busy)
    }

    private var renamePresented: Binding<Bool> {
        Binding(get: { renameProject != nil }, set: { if !$0 { renameProject = nil } })
    }

    private var deletePresented: Binding<Bool> {
        Binding(get: { deleteProject != nil }, set: { if !$0 { deleteProject = nil } })
    }

    private func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !workspace.busy, !providers.isEmpty else { return false }
        let pending = DispatchGroup()
        var received: [Int: URL] = [:]
        for (index, provider) in providers.enumerated() {
            pending.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let file = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                DispatchQueue.main.async {
                    if let file, file.isFileURL { received[index] = file }
                    pending.leave()
                }
            }
        }
        pending.notify(queue: .main) {
            guard workspace.project == nil, !workspace.busy else { return }
            let files = received.sorted(by: { $0.key < $1.key }).map(\.value)
            guard files.count == providers.count else {
                workspace.failure = "One or more dropped files could not be opened."
                return
            }
            let formats = files.map { $0.pathExtension.lowercased() }
            if formats.allSatisfy({ ["png", "jpg", "jpeg", "webp", "gif"].contains($0) }) {
                workspace.addImages(urls: files)
            } else if let format = formats.first, ["pdf", "typstability"].contains(format), files.count == 1 {
                workspace.importFile(files[0])
            } else {
                workspace.failure = "Drop one PDF or editable project, or one or more PNG, JPEG, WebP, or GIF images."
            }
        }
        return true
    }
}
