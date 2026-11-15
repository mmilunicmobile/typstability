import Foundation
#if canImport(TypstabilityEngine)
import TypstabilityEngine
#endif

struct AppFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct CompileRequest: Encodable, Equatable {
    let id: String
    let source: String
    let prelude: String
    let width: Double
    let height: Double
    let topInset: Double?
    let pageFill: String?
}

struct TypstDiagnostic: Decodable {
    let message: String
    let hint: String?
    let section: String?
    let start: Int?
    let end: Int?
    let severity: String?
}

struct VirtualSource: Decodable {
    let text: String
    let sourceStart: Int
    let preludeStart: Int
}

struct CompileResult: Decodable {
    let pdf: Data?
    let diagnostics: [TypstDiagnostic]
}

enum Engine {
    private struct Response<Value: Decodable>: Decodable {
        let value: Value?
        let error: String?
    }

    static func call<Request: Encodable, Value: Decodable>(
        _ operation: String, _ request: Request
    ) throws -> Value {
        #if canImport(TypstabilityEngine)
        let input = try JSONEncoder().encode(request)
        guard let response = operation.withCString({ op in
            String(decoding: input, as: UTF8.self).withCString { ta_call(op, $0) }
        }) else {
            throw AppFailure("The Rust engine returned no response.")
        }
        defer { ta_free(response) }
        let bytes = Data(bytes: response, count: strlen(response))
        let decoded = try JSONDecoder().decode(Response<Value>.self, from: bytes)
        if let value = decoded.value { return value }
        throw AppFailure(decoded.error ?? "The Rust engine returned an invalid response.")
        #else
        throw AppFailure("The Rust engine is unavailable.")
        #endif
    }
}
