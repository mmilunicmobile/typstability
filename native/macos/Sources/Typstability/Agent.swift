import AppKit
import CoreFoundation
import Darwin
import Foundation

final class AgentServer {
    let path: String
    private let folder: String
    private let listener: DispatchSourceRead
    private let clients = DispatchQueue(label: "Typstability.agent.clients", qos: .utility)

    init(handler: @escaping (String, [String: Any]) throws -> Any) throws {
        var template = Array("/tmp/typstability-agent.XXXXXXXX".utf8CString)
        guard let folder = template.withUnsafeMutableBufferPointer({ buffer in
            mkdtemp(buffer.baseAddress).map { String(cString: $0) }
        }) else { throw socketError("Create agent directory") }
        self.folder = folder
        path = folder + "/session.sock"
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        do {
            guard fd >= 0 else { throw socketError("Create agent socket") }
            let bound = try withAddress(path) { Darwin.bind(fd, $0, $1) }
            guard bound == 0, chmod(path, S_IRUSR | S_IWUSR) == 0,
                  Darwin.listen(fd, 8) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
                throw socketError("Start agent socket")
            }
        } catch {
            if fd >= 0 { Darwin.close(fd) }
            try? FileManager.default.removeItem(atPath: folder)
            throw error
        }
        listener = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global(qos: .utility))
        listener.setCancelHandler { Darwin.close(fd) }
        listener.setEventHandler { [weak self] in
            guard let self else { return }
            while true {
                let client = Darwin.accept(fd, nil, nil)
                guard client >= 0 else { break }
                self.clients.async {
                    defer { Darwin.close(client) }
                    configure(client)
                    do {
                        let bytes = try readFrame(client)
                        let response = MCP.respond(to: bytes) { tool, arguments in
                            try DispatchQueue.main.sync { try handler(tool, arguments) }
                        }
                        if let response { try writeFrame(response, to: client) }
                    } catch { return }
                }
            }
        }
        listener.resume()
    }

    func stop() {
        listener.cancel()
        try? FileManager.default.removeItem(atPath: folder)
    }

    deinit { stop() }
}

private func socketError(_ action: String) -> Error {
    AppFailure("\(action): \(String(cString: strerror(errno)))")
}

private func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) throws -> T {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = path.utf8CString
    guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
        throw AppFailure("The agent socket path is too long.")
    }
    withUnsafeMutableBytes(of: &address.sun_path) { target in
        bytes.withUnsafeBytes { target.copyBytes(from: $0) }
    }
    let length = MemoryLayout<sockaddr_un>.offset(of: \.sun_path)! + bytes.count
    address.sun_len = UInt8(length)
    return withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(length)) }
    }
}

private func configure(_ fd: Int32) {
    var noSignal: Int32 = 1
    var timeout = timeval(tv_sec: 5, tv_usec: 0)
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout.size(ofValue: noSignal)))
    _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
    _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
}

private func readFrame(_ fd: Int32) throws -> Data {
    let limit = 16 * 1024 * 1024
    var frame = Data()
    var buffer = [UInt8](repeating: 0, count: 8192)
    while frame.count < limit {
        let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        if count < 0, errno == EINTR { continue }
        guard count > 0 else { throw AppFailure("The agent connection closed before sending a complete message.") }
        if let newline = buffer[..<count].firstIndex(of: 10) {
            frame.append(contentsOf: buffer[..<newline])
            return frame
        }
        frame.append(contentsOf: buffer[..<count])
    }
    throw AppFailure("The agent message is too large.")
}

private func writeFrame(_ frame: Data, to fd: Int32) throws {
    var bytes = frame
    bytes.append(10)
    try bytes.withUnsafeBytes { buffer in
        var start = 0
        while start < buffer.count {
            let count = Darwin.write(fd, buffer.baseAddress?.advanced(by: start), buffer.count - start)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw socketError("Write to agent") }
            start += count
        }
    }
}

enum MCP {
    static func run(socket path: String) {
        while let line = readLine() {
            let request = Data(line.utf8)
            guard let call = (try? JSONSerialization.jsonObject(with: request)) as? [String: Any] else {
                if let error = respond(to: request, call: { _, _ in NSNull() }) { emit(error) }
                continue
            }
            guard let method = call["method"] as? String, call["id"] != nil else { continue }
            if ["initialize", "ping"].contains(method) {
                if let response = respond(to: request, call: { _, _ in NSNull() }) { emit(response) }
                continue
            }
            do { emit(try forward(request, path: path)) }
            catch {
                if let response = encoded(["jsonrpc": "2.0", "id": call["id"] ?? NSNull(),
                                           "error": ["code": -32000, "message": error.localizedDescription]]) {
                    emit(response)
                }
            }
        }
    }

    private static func forward(_ request: Data, path: String) throws -> Data {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw socketError("Create agent connection") }
        defer { Darwin.close(fd) }
        configure(fd)
        let connected = try withAddress(path) { Darwin.connect(fd, $0, $1) }
        guard connected == 0 else { throw AppFailure("Agent access is unavailable. Enable it in the open project and use its current socket path.") }
        try writeFrame(request, to: fd)
        return try readFrame(fd)
    }

    private static func emit(_ response: Data) {
        FileHandle.standardOutput.write(response)
        FileHandle.standardOutput.write(Data([10]))
    }

    private static func encoded(_ object: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed])
    }

    static func respond(to data: Data, call: (String, [String: Any]) throws -> Any) -> Data? {
        guard let request = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return encoded(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        guard let id = request["id"] else { return nil }
        func result(_ value: Any) -> Data? { encoded(["jsonrpc": "2.0", "id": id, "result": value]) }
        func failure(_ code: Int, _ message: String) -> Data? {
            encoded(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
        }
        let parameters = request["params"] as? [String: Any] ?? [:]
        switch request["method"] as? String {
        case "initialize":
            let offered = parameters["protocolVersion"] as? String ?? ""
            let versions = ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"]
            return result(["protocolVersion": versions.contains(offered) ? offered : "2025-11-25",
                           "capabilities": ["tools": [:] as [String: Any]],
                           "serverInfo": ["name": "Typstability", "version": "0.1.0"]])
        case "ping":
            return result([String: Any]())
        case "tools/list":
            return result(["tools": tools])
        case "tools/call":
            guard let name = parameters["name"] as? String else { return failure(-32602, "Missing tool name.") }
            let arguments = parameters["arguments"] as? [String: Any] ?? [:]
            do {
                let value = try call(name, arguments)
                let json = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
                return result(["content": [["type": "text", "text": String(decoding: json, as: UTF8.self)]],
                               "structuredContent": value])
            } catch {
                return result(["content": [["type": "text", "text": error.localizedDescription]], "isError": true])
            }
        default:
            return failure(-32601, "Unknown MCP method.")
        }
    }

    private static let string = ["type": "string"]
    private static let numeric = ["type": "number"]
    private static let size: [String: Any] = ["type": "number", "exclusiveMinimum": 0]
    private static let box = ["x": numeric, "y": numeric, "width": size, "height": size]
    private static let text: [String: [String: Any]] = [
        "source": string, "topInset": ["type": "number", "minimum": 0, "maximum": 200], "pageFill": string
    ]
    private static let page: [String: [String: Any]] = ["pageId": string]
    private static let element: [String: [String: Any]] = ["pageId": string, "elementId": string]

    private static func operation(_ name: String, _ properties: [String: [String: Any]], _ required: [String]) -> [String: Any] {
        var properties = properties
        properties["action"] = ["const": name]
        return ["type": "object", "properties": properties, "required": ["action"] + required,
                "additionalProperties": false]
    }

    private static let tools: [[String: Any]] = {
        let geometry = box.merging(text) { old, _ in old }
        return [
            ["name": "typstability_read_session", "description": "Read the open project, selection, and current revision.",
             "inputSchema": ["type": "object", "properties": [:] as [String: Any], "additionalProperties": false]],
            ["name": "typstability_edit_session", "description": "Apply a single undoable batch to the open project. Read the session first.",
             "inputSchema": ["type": "object", "required": ["revision", "operations"], "additionalProperties": false,
                             "properties": [
                                 "revision": ["type": "integer", "minimum": 0],
                                 "operations": ["type": "array", "minItems": 1, "maxItems": 100, "items": ["oneOf": [
                                     operation("set_document", ["name": string, "prelude": string], []),
                                     operation("add_text_box", page.merging(geometry) { old, _ in old }, ["pageId", "x", "y", "width", "height"]),
                                     operation("update_element", element.merging(geometry) { old, _ in old }, ["pageId", "elementId"]),
                                     operation("delete_element", element, ["pageId", "elementId"]),
                                     operation("add_page", ["afterPageId": string, "width": size, "height": size], []),
                                     operation("delete_page", page, ["pageId"]),
                                     operation("reorder_page", ["pageId": string, "beforePageId": ["type": ["string", "null"]]], ["pageId", "beforePageId"])
                                 ]]]
                             ]]]
        ]
    }()
}

extension Workspace {
    func handleAgent(_ tool: String, arguments: [String: Any]) throws -> Any {
        guard let document else { throw AppFailure("Open a project before using agent access.") }
        switch tool {
        case "typstability_read_session":
            var pages = document.pages
            for index in pages.indices {
                for element in pages[index].elements.indices {
                    pages[index].elements[element].dataUrl = nil
                    pages[index].elements[element].crop = nil
                    if pages[index].elements[element].kind == .typst {
                        pages[index].elements[element].topInset = pages[index].elements[element].topInset ?? 4
                        pages[index].elements[element].pageFill = pages[index].elements[element].pageFill ?? ""
                    }
                }
            }
            let encodedPages = try JSONSerialization.jsonObject(with: JSONEncoder().encode(pages))
            let selected = try JSONSerialization.jsonObject(with: JSONEncoder().encode(selection), options: [.fragmentsAllowed])
            return ["revision": revision, "selection": selected, "document": [
                "name": document.name, "prelude": document.prelude, "hasOriginalPdf": document.originalPdf != nil,
                "pages": encodedPages
            ]]
        case "typstability_edit_session":
            guard try number(arguments, "revision") == Double(revision) else {
                throw AppFailure("The session changed. Read the session again before editing.")
            }
            guard let operations = arguments["operations"] as? [[String: Any]], (1...100).contains(operations.count) else {
                throw AppFailure("Provide between 1 and 100 edit operations.")
            }
            try edit { draft in
                for operation in operations { try apply(operation, to: &draft) }
            }
            return ["revision": revision, "applied": operations.count]
        default:
            throw AppFailure("Unknown Typstability tool.")
        }
    }

    private func apply(_ op: [String: Any], to document: inout EditorDocument) throws {
        func pageIndex(_ field: String) throws -> Int {
            let id = try string(op, field)
            guard let index = document.pages.firstIndex(where: { $0.id == id }) else {
                throw AppFailure("Page not found. Read the session again for current IDs.")
            }
            return index
        }
        switch try string(op, "action") {
        case "set_document":
            guard op["name"] != nil || op["prelude"] != nil else { throw AppFailure("Provide a name or prelude.") }
            if op["name"] != nil { document.name = cleanName(try string(op, "name")) }
            if op["prelude"] != nil { document.prelude = try string(op, "prelude") }
        case "add_text_box":
            let page = try pageIndex("pageId")
            var element = Element(kind: .typst, source: "", topInset: 4)
            for field in ["x", "y", "width", "height"] { _ = try number(op, field) }
            try editElement(&element, using: op)
            document.pages[page].elements.append(element)
        case "update_element", "delete_element":
            let page = try pageIndex("pageId")
            let id = try string(op, "elementId")
            guard let index = document.pages[page].elements.firstIndex(where: { $0.id == id }) else {
                throw AppFailure("Element not found.")
            }
            if op["action"] as? String == "delete_element" {
                document.pages[page].elements.remove(at: index)
            } else {
                try editElement(&document.pages[page].elements[index], using: op)
            }
        case "add_page":
            let after = op["afterPageId"] == nil ? document.pages.count - 1 : try pageIndex("afterPageId")
            let width = op["width"] == nil ? 612 : try number(op, "width", positive: true)
            let height = op["height"] == nil ? 792 : try number(op, "height", positive: true)
            document.pages.insert(Page(width: width, height: height), at: after + 1)
        case "delete_page":
            guard document.pages.count > 1 else { throw AppFailure("Keep at least one page in the document.") }
            let page = try pageIndex("pageId")
            document.pages.remove(at: page)
        case "reorder_page":
            let from = try pageIndex("pageId")
            let before = op["beforePageId"] is NSNull ? document.pages.endIndex : try pageIndex("beforePageId")
            if from != before {
                let page = document.pages.remove(at: from)
                document.pages.insert(page, at: before - (from < before ? 1 : 0))
            }
        default:
            throw AppFailure("Unknown edit operation.")
        }
    }

    private func editElement(_ element: inout Element, using op: [String: Any]) throws {
        guard element.kind != .stroke else { throw AppFailure("Pen strokes can be deleted through agent access.") }
        guard ["x", "y", "width", "height", "source", "topInset", "pageFill"].contains(where: { op[$0] != nil }) else {
            throw AppFailure("Provide at least one element property to update.")
        }
        if op["x"] != nil { element.x = try number(op, "x") }
        if op["y"] != nil { element.y = try number(op, "y") }
        if op["width"] != nil { element.width = try number(op, "width", positive: true) }
        if op["height"] != nil { element.height = try number(op, "height", positive: true) }
        if ["source", "topInset", "pageFill"].contains(where: { op[$0] != nil }) && element.kind != .typst {
            throw AppFailure("Source, top inset, and fill belong to Typst text boxes.")
        }
        if op["source"] != nil { element.source = try string(op, "source") }
        if op["pageFill"] != nil { element.pageFill = try string(op, "pageFill") }
        if op["topInset"] != nil {
            let value = try number(op, "topInset")
            guard (0...200).contains(value) else { throw AppFailure("Top inset must be between 0 and 200 pt.") }
            element.topInset = value
        }
    }

    private func number(_ op: [String: Any], _ field: String, positive: Bool = false) throws -> Double {
        guard let number = op[field] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite, !positive || number.doubleValue > 0 else {
            throw AppFailure("\(field) must be a finite \(positive ? "positive " : "")number.")
        }
        return number.doubleValue
    }

    private func string(_ op: [String: Any], _ field: String) throws -> String {
        guard let value = op[field] as? String else { throw AppFailure("\(field) must be a string.") }
        return value
    }
}
