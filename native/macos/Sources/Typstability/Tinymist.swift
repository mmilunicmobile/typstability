import AppKit
import Combine
import Darwin
import Foundation

enum EditorSourceSection: String {
    case source
    case prelude
}

struct EditorLanguageDocument {
    let text: String
    let activeText: String
    let start: Int
    private let lines: [NSRange]

    init(wrapped: VirtualSource, section: EditorSourceSection, activeText: String) {
        self.text = wrapped.text
        self.activeText = activeText
        self.start = section == .source ? wrapped.sourceStart : wrapped.preludeStart

        var lines: [NSRange] = []
        var lineStart = 0
        var end = 0
        var carriageReturn = false
        for (offset, unit) in wrapped.text.utf16.enumerated() {
            if unit == 10 && carriageReturn {
                lineStart = offset + 1
            } else if unit == 10 || unit == 13 {
                lines.append(NSRange(location: lineStart, length: offset - lineStart))
                lineStart = offset + 1
            }
            carriageReturn = unit == 13
            end = offset + 1
        }
        lines.append(NSRange(location: lineStart, length: end - lineStart))
        self.lines = lines
    }

    func position(at offset: Int) -> [String: Int] {
        let absolute = start + offset
        var low = 0
        var high = lines.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lines[mid].location <= absolute { low = mid }
            else { high = mid - 1 }
        }
        let line = lines[low]
        return ["line": low, "character": min(absolute - line.location, line.length)]
    }

    func visibleRange(_ wireRange: Any?, allowClippingEnd: Bool = false) -> NSRange? {
        guard let range = wireRange as? [String: Any],
              let from = offset(of: range["start"]),
              let to = offset(of: range["end"]),
              from <= to else { return nil }
        let end = start + (activeText as NSString).length
        guard from >= start, from <= end, to <= end || allowClippingEnd,
              let from = localBoundary(from - start),
              let to = localBoundary(min(to, end) - start) else { return nil }
        return NSRange(location: from, length: to - from)
    }

    private func offset(of position: Any?) -> Int? {
        guard let position = position as? [String: Int],
              let line = position["line"], lines.indices.contains(line),
              let character = position["character"], character >= 0, character <= lines[line].length
        else { return nil }
        return lines[line].location + character
    }

    private func localBoundary(_ offset: Int) -> Int? {
        let string = activeText as NSString
        // UTF-16 positions can sit inside a composed grapheme, but an edit must
        // never split a surrogate pair.
        if offset < string.length, (0xDC00...0xDFFF).contains(string.character(at: offset)) { return nil }
        return offset
    }
}

struct EditorLSPDiagnostic: Equatable {
    let range: NSRange
    let message: String
    let warning: Bool
}

@MainActor
final class TinymistSession: ObservableObject {
    @Published private(set) var status = "Tinymist disconnected"
    @Published private(set) var running = false
    private(set) var ready = false
    private(set) var completionTriggers: [String] = []

    private var connection: TinymistConnection?
    private var document: EditorLanguageDocument?
    private var owner: UUID?
    private var onDiagnostics: (([EditorLSPDiagnostic]) -> Void)?
    private var uri: String?
    private var version = 0

    func connect(executablePath: String? = nil) {
        if running { return }
        guard let executable = Self.findExecutable(executablePath) else {
            status = "Tinymist was not found. Choose the executable in Typst intelligence."
            return
        }
        do {
            let connection = try TinymistConnection(executable: executable)
            self.connection = connection
            running = true
            status = "Connecting to Tinymist…"
            connection.onExit = { [weak self, weak connection] in
                guard let self, self.connection === connection else { return }
                self.disconnect(status: "Tinymist exited. Reconnect to try again.")
            }
            connection.onMessage = { [weak self] method, params in self?.receive(method, params) }
            let workspace = connection.workspace.absoluteString
            let fontPaths = Bundle.main.resourceURL?.appendingPathComponent("fonts", isDirectory: true).path
            connection.request("initialize", [
                "processId": ProcessInfo.processInfo.processIdentifier,
                "clientInfo": ["name": "Typstability", "version": "0.1.0"],
                "rootUri": workspace,
                "workspaceFolders": [["uri": workspace, "name": "Typstability"]],
                "capabilities": [
                    "general": ["positionEncodings": ["utf-16"]],
                    "workspace": ["configuration": true],
                    "textDocument": [
                        "synchronization": ["dynamicRegistration": false, "didSave": false],
                        "completion": ["completionItem": [
                            "snippetSupport": true, "insertReplaceSupport": true, "documentationFormat": ["plaintext"]
                        ] as [String: Any]],
                        "hover": ["contentFormat": ["plaintext"]],
                        "publishDiagnostics": ["versionSupport": true]
                    ] as [String: Any]
                ],
                "initializationOptions": [
                    "exportPdf": "never", "formatterMode": "disable", "semanticTokens": "disable",
                    "fontPaths": fontPaths.map { [$0] } ?? []
                ] as [String: Any]
            ]) { [weak self, weak connection] value in
                guard let self, let connection, self.connection === connection else { return }
                guard let response = value as? [String: Any],
                      let capabilities = response["capabilities"] as? [String: Any] else {
                    self.disconnect(status: "Tinymist did not initialize.")
                    return
                }
                guard (capabilities["positionEncoding"] as? String ?? "utf-16") == "utf-16" else {
                    self.disconnect(status: "Tinymist must support UTF-16 positions.")
                    return
                }
                let completion = capabilities["completionProvider"] as? [String: Any]
                self.completionTriggers = completion?["triggerCharacters"] as? [String] ?? []
                connection.notify("initialized", [:])
                self.ready = true
                self.status = "Tinymist connected"
                self.openDocument()
            }
        } catch {
            status = "Could not start Tinymist. \(error.localizedDescription)"
        }
    }

    func disconnect() {
        disconnect(status: "Tinymist disconnected")
    }

    func synchronize(owner: UUID, document: EditorLanguageDocument, onDiagnostics: @escaping ([EditorLSPDiagnostic]) -> Void) {
        if self.owner != owner {
            closeDocument()
            self.owner = owner
            self.document = document
            self.onDiagnostics = onDiagnostics
            openDocument()
            return
        }
        self.onDiagnostics = onDiagnostics
        if self.document?.text == document.text { return }
        self.document = document
        onDiagnostics([])
        if let uri {
            version += 1
            connection?.notify("textDocument/didChange", [
                "textDocument": ["uri": uri, "version": version] as [String: Any],
                "contentChanges": [["text": document.text]]
            ])
        } else { openDocument() }
    }

    func detach(owner: UUID) {
        guard self.owner == owner else { return }
        closeDocument()
        self.owner = nil
        document = nil
        onDiagnostics = nil
    }

    @discardableResult
    func complete(owner: UUID, offset: Int, trigger: String?, receive: @escaping (Any?) -> Void) -> Int? {
        guard self.owner == owner, let document, let uri else { return nil }
        let version = self.version
        let context: [String: Any] = if let trigger {
            ["triggerKind": 2, "triggerCharacter": trigger]
        } else { ["triggerKind": 1] }
        return connection?.request("textDocument/completion", [
            "textDocument": ["uri": uri],
            "position": document.position(at: offset),
            "context": context
        ]) { [weak self] result in
            guard self?.uri == uri, self?.version == version else { return }
            receive(result)
        }
    }

    @discardableResult
    func hover(owner: UUID, offset: Int, receive: @escaping (Any?) -> Void) -> Int? {
        guard self.owner == owner, let document, let uri else { return nil }
        let version = self.version
        return connection?.request("textDocument/hover", [
            "textDocument": ["uri": uri],
            "position": document.position(at: offset)
        ]) { [weak self] result in
            guard self?.uri == uri, self?.version == version else { return }
            receive(result)
        }
    }

    func cancel(_ id: Int?) {
        guard let id else { return }
        connection?.cancel(id)
    }

    private func receive(_ method: String, _ params: [String: Any]) {
        guard method == "textDocument/publishDiagnostics", let uri, let document,
              params["uri"] as? String == uri,
              (params["version"] as? Int ?? version) == version else { return }
        let diagnostics = params["diagnostics"] as? [[String: Any]] ?? []
        onDiagnostics?(diagnostics.compactMap { diagnostic in
            guard let range = document.visibleRange(diagnostic["range"], allowClippingEnd: true),
                  let message = diagnostic["message"] as? String else { return nil }
            return EditorLSPDiagnostic(range: range, message: message, warning: (diagnostic["severity"] as? Int ?? 1) > 1)
        })
    }

    private func openDocument() {
        guard let owner, let document, let connection, ready, uri == nil else { return }
        let uri = connection.workspace.appendingPathComponent(owner.uuidString + ".typ").absoluteString
        self.uri = uri
        version = 1
        connection.notify("textDocument/didOpen", ["textDocument": [
            "uri": uri, "languageId": "typst", "version": version, "text": document.text
        ] as [String: Any]])
    }

    private func closeDocument() {
        if let uri {
            connection?.notify("textDocument/didClose", ["textDocument": ["uri": uri]])
        }
        uri = nil
        version = 0
        onDiagnostics?([])
    }

    private func disconnect(status: String) {
        closeDocument()
        let old = connection
        connection = nil
        old?.shutdown()
        ready = false
        completionTriggers = []
        running = false
        self.status = status
    }

    private static func findExecutable(_ explicit: String?) -> URL? {
        let files = FileManager.default
        if let explicit, !explicit.isEmpty {
            let path = NSString(string: explicit).expandingTildeInPath
            return files.isExecutableFile(atPath: path) ? URL(fileURLWithPath: path) : nil
        }
        if let path = Bundle.main.url(forAuxiliaryExecutable: "tinymist"), files.isExecutableFile(atPath: path.path) {
            return path
        }
        let pathDirectories = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").map(String.init) ?? []
        let home = files.homeDirectoryForCurrentUser
        let directories = pathDirectories + ["/opt/homebrew/bin", "/usr/local/bin", home.appendingPathComponent(".local/bin").path, home.appendingPathComponent(".cargo/bin").path]
        for directory in directories {
            let path = URL(fileURLWithPath: directory).appendingPathComponent("tinymist")
            if files.isExecutableFile(atPath: path.path) { return path }
        }
        let extensions = home.appendingPathComponent(".vscode/extensions", isDirectory: true)
        let installed = try? files.contentsOfDirectory(at: extensions, includingPropertiesForKeys: nil)
        let tinymist = installed?.filter { $0.lastPathComponent.hasPrefix("myriad-dreamin.tinymist-") }
            .sorted { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedDescending }
        return tinymist?.map { $0.appendingPathComponent("out/tinymist") }
            .first { files.isExecutableFile(atPath: $0.path) }
    }
}

@MainActor
private final class TinymistConnection {
    let workspace: URL
    var onExit: (() -> Void)?
    var onMessage: ((String, [String: Any]) -> Void)?
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let writer = DispatchQueue(label: "Typstability.Tinymist.input")
    private var nextID = 0
    private var pending: [Int: (Any?) -> Void] = [:]
    private var buffer = Data()
    private var nextLength: Int?
    private var closing = false

    init(executable: URL) throws {
        workspace = FileManager.default.temporaryDirectory.appendingPathComponent("Typstability-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        process.executableURL = executable
        process.arguments = ["lsp"]
        process.currentDirectoryURL = workspace
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            DispatchQueue.main.async { [weak self] in
                if !data.isEmpty { self?.receive(data) }
            }
        }
        process.terminationHandler = { [weak self, workspace] _ in
            try? FileManager.default.removeItem(at: workspace)
            DispatchQueue.main.async { [weak self] in self?.onExit?() }
        }
        do { try process.run() }
        catch {
            output.fileHandleForReading.readabilityHandler = nil
            try? FileManager.default.removeItem(at: workspace)
            throw error
        }
    }

    deinit {
        if process.isRunning { process.terminate() }
    }

    func notify(_ method: String, _ params: [String: Any]) {
        send(["method": method, "params": params])
    }

    @discardableResult
    func request(_ method: String, _ params: [String: Any]?, receive: @escaping (Any?) -> Void) -> Int {
        nextID += 1
        let id = nextID
        pending[id] = receive
        var message: [String: Any] = ["id": id, "method": method]
        message["params"] = params
        send(message)
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(10)) { [weak self] in
            guard let self, let callback = self.pending.removeValue(forKey: id) else { return }
            self.notify("$/cancelRequest", ["id": id])
            callback(nil)
        }
        return id
    }

    func cancel(_ id: Int) {
        guard pending.removeValue(forKey: id) != nil else { return }
        notify("$/cancelRequest", ["id": id])
    }

    func shutdown() {
        guard !closing else { return }
        closing = true
        onExit = nil
        onMessage = nil
        pending.removeAll()
        if !process.isRunning { return }
        // Retain the transport long enough to finish the LSP shutdown sequence.
        request("shutdown", nil) { [self] _ in notify("exit", [:]) }
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(2)) { [self] in
            pending.removeAll()
            if process.isRunning {
                process.terminate()
                DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(1)) { [process] in
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
            }
        }
    }

    private func send(_ message: [String: Any]) {
        var payload = message
        payload["jsonrpc"] = "2.0"
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return }
        var framed = Data("Content-Length: \(body.count)\r\n\r\n".utf8)
        framed.append(body)
        let frame = framed
        writer.async { [handle = input.fileHandleForWriting] in try? handle.write(contentsOf: frame) }
    }

    private func receive(_ data: Data) {
        buffer.append(data)
        let separator = Data([13, 10, 13, 10])
        while true {
            if nextLength == nil {
                guard let headerRange = buffer.range(of: separator) else {
                    if buffer.count > 8192 { process.terminate() }
                    return
                }
                let header = String(decoding: buffer[..<headerRange.lowerBound], as: UTF8.self)
                let length = header.components(separatedBy: "\r\n").first {
                    $0.lowercased().hasPrefix("content-length:")
                }?.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                guard let length, let count = Int(length), count > 0, count <= 32 * 1024 * 1024 else {
                    process.terminate()
                    return
                }
                nextLength = count
                buffer.removeSubrange(..<headerRange.upperBound)
            }
            guard let count = nextLength, buffer.count >= count else { return }
            let packet = buffer.prefix(count)
            buffer.removeFirst(count)
            nextLength = nil
            if let message = try? JSONSerialization.jsonObject(with: packet) as? [String: Any] {
                dispatch(message)
            }
        }
    }

    private func dispatch(_ message: [String: Any]) {
        if let method = message["method"] as? String {
            let params = message["params"] as? [String: Any] ?? [:]
            guard let id = message["id"] else { onMessage?(method, params); return }
            switch method {
            case "workspace/configuration":
                let items = params["items"] as? [[String: Any]] ?? []
                send(["id": id, "result": items.map { _ in ["exportPdf": "never"] }])
            case "workspace/workspaceFolders":
                send(["id": id, "result": [["uri": workspace.absoluteString, "name": "Typstability"]]])
            case "client/registerCapability", "client/unregisterCapability", "window/workDoneProgress/create", "window/showMessageRequest":
                send(["id": id, "result": NSNull()])
            case "workspace/applyEdit":
                send(["id": id, "result": ["applied": false, "failureReason": "Only completion edits in the active source are supported."]])
            default:
                send(["id": id, "error": ["code": -32601, "message": "Unsupported request \(method)"]])
            }
        } else if let id = message["id"] as? Int {
            pending.removeValue(forKey: id)?(message["result"])
        }
    }
}
