import AppKit
import Foundation

struct DocumentPoint: Codable, Equatable {
    var x: Double
    var y: Double

    init(_ point: CGPoint) { x = point.x; y = point.y }
    var cgPoint: CGPoint { CGPoint(x: x, y: y) }
}

struct Box: Codable, Equatable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    init(_ rect: CGRect) {
        x = rect.minX
        y = rect.minY
        width = rect.width
        height = rect.height
    }

    var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

struct Element: Codable, Equatable, Identifiable {
    enum Kind: String, Codable { case typst, image, stroke }

    var id = UUID().uuidString
    var kind: Kind
    var x: Double?
    var y: Double?
    var width: Double?
    var height: Double?
    var source: String?
    var topInset: Double?
    var pageFill: String?
    var dataUrl: String?
    var mime: String?
    var crop: Box?
    var points: [DocumentPoint]?
    var radius: Double?
    var color: String?

    var frame: CGRect {
        get { CGRect(x: x ?? 0, y: y ?? 0, width: width ?? 0, height: height ?? 0) }
        set {
            x = newValue.minX
            y = newValue.minY
            width = newValue.width
            height = newValue.height
        }
    }

    var imageData: Data? {
        guard let dataUrl, let comma = dataUrl.firstIndex(of: ",") else { return nil }
        return Data(base64Encoded: String(dataUrl[dataUrl.index(after: comma)...]))
    }

    func compileRequest(prelude: String) -> CompileRequest {
        CompileRequest(id: id, source: source ?? "", prelude: prelude,
                       width: width ?? 612, height: height ?? 792,
                       topInset: topInset, pageFill: pageFill)
    }
}

struct Page: Codable, Equatable, Identifiable {
    var id = UUID().uuidString
    var sourceIndex: Int?
    var width: Double = 612
    var height: Double = 792
    var elements: [Element] = []

    enum CodingKeys: String, CodingKey { case id, sourceIndex, width, height, elements }

    func encode(to encoder: Encoder) throws {
        var out = encoder.container(keyedBy: CodingKeys.self)
        try out.encode(id, forKey: .id)
        try out.encode(sourceIndex, forKey: .sourceIndex)
        try out.encode(width, forKey: .width)
        try out.encode(height, forKey: .height)
        try out.encode(elements, forKey: .elements)
    }
}

struct EditorDocument: Codable, Equatable {
    var name = "Untitled"
    var prelude = ""
    var defaultTopInset: Double?
    var originalPdf: Data?
    var pages = [Page()]
    var updatedAt = timestamp()

    enum CodingKeys: String, CodingKey { case name, prelude, defaultTopInset, originalPdf, pages, updatedAt }

    func encode(to encoder: Encoder) throws {
        var out = encoder.container(keyedBy: CodingKeys.self)
        try out.encode(name, forKey: .name)
        try out.encode(prelude, forKey: .prelude)
        try out.encodeIfPresent(defaultTopInset, forKey: .defaultTopInset)
        try out.encode(originalPdf, forKey: .originalPdf)
        try out.encode(pages, forKey: .pages)
        try out.encode(updatedAt, forKey: .updatedAt)
    }
}

func timestamp() -> Double { (Date().timeIntervalSince1970 * 1000).rounded(.down) }

struct PortableProject: Codable {
    var format = "typstability"
    var version = 1
    var document: EditorDocument
}

struct LocalProject: Codable, Identifiable {
    var id = UUID().uuidString
    var createdAt = timestamp()
    var document: EditorDocument
}

struct ProjectSummary: Identifiable {
    let id: String
    let name: String
    let pageCount: Int
    let updated: Date

    init(_ project: LocalProject) {
        id = project.id
        name = project.document.name
        pageCount = project.document.pages.count
        updated = Date(timeIntervalSince1970: project.document.updatedAt / 1000)
    }
}

struct Selection: Codable, Equatable {
    let pageId: String
    let elementId: String
}

enum CanvasTool: String, CaseIterable, Identifiable {
    case select, text, draw, erase
    var id: Self { self }
    var title: String { rawValue.capitalized }
    var icon: String {
        switch self {
        case .select: "cursorarrow"
        case .text: "textformat"
        case .draw: "pencil.tip"
        case .erase: "eraser"
        }
    }
}

struct Library {
    let folder: URL

    init() {
        if let override = ProcessInfo.processInfo.environment["TYPSTABILITY_LIBRARY"] {
            folder = URL(fileURLWithPath: override, isDirectory: true)
        } else {
            folder = URL.applicationSupportDirectory
                .appending(path: "Typstability/Projects", directoryHint: .isDirectory)
        }
    }

    func read(_ id: String) throws -> LocalProject {
        try JSONDecoder().decode(LocalProject.self, from: Data(contentsOf: file(id)))
    }

    func write(_ project: LocalProject) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(project).write(to: file(project.id), options: .atomic)
    }

    func remove(_ id: String) throws { try FileManager.default.removeItem(at: file(id)) }

    func summaries() throws -> (projects: [ProjectSummary], skipped: Int) {
        guard FileManager.default.fileExists(atPath: folder.path) else { return ([], 0) }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        let projects = files.compactMap { file in
            (try? read(file.deletingPathExtension().lastPathComponent)).map(ProjectSummary.init)
        }
        return (projects.sorted { $0.updated > $1.updated },
                files.count - projects.count)
    }

    private func file(_ id: String) -> URL { folder.appending(path: id).appendingPathExtension("json") }
}

extension NSColor {
    convenience init(rgbHex: String) {
        let value = UInt32(rgbHex.dropFirst(), radix: 16) ?? 0
        self.init(srgbRed: CGFloat((value >> 16) & 255) / 255,
                  green: CGFloat((value >> 8) & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
    }

    var rgbHex: String {
        let rgb = usingColorSpace(.sRGB) ?? .black
        return String(format: "#%02X%02X%02X", Int((rgb.redComponent * 255).rounded()),
                      Int((rgb.greenComponent * 255).rounded()), Int((rgb.blueComponent * 255).rounded()))
    }
}
