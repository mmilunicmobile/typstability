import CoreGraphics
import Foundation
import PDFKit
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

struct TypstDiagnostic: Decodable, Equatable {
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

struct PreviewArtwork {
    enum Contents {
        case bitmap(CGImage)
        case vector(PDFDocument, byteCount: Int)
    }

    let id = UUID()
    let contents: Contents
    let size: CGSize

    var byteCount: Int {
        switch contents {
        case .bitmap(let image): image.bytesPerRow * image.height
        case .vector(_, let byteCount): byteCount
        }
    }
}

struct Preview {
    let request: CompileRequest
    let density: Double
    var artwork: PreviewArtwork?
    let diagnostics: [TypstDiagnostic]

    var hasErrors: Bool { diagnostics.contains { $0.severity == "error" } }

    func satisfies(_ job: PreviewJob) -> Bool {
        guard request == job.request else { return false }
        if hasErrors { return true }
        if case .vector? = artwork?.contents { return true }
        return density >= job.density
    }
}

enum Engine {
    private struct Response<Value: Decodable>: Decodable {
        let value: Value?
        let error: String?
    }

    private struct PreviewMetadata: Decodable {
        let diagnostics: [TypstDiagnostic]
    }

    static func render(_ job: PreviewJob) -> Preview {
        do {
            let request = job.engineRequest
            let size = CGSize(width: request.width, height: request.height)
            // Small previews benchmark faster as bitmaps. Large areas are
            // faster to keep as vectors and stay sharp at any magnification.
            let pixels = CGSize(width: size.width * job.density, height: size.height * job.density)
            if job.density > 0,
               pixels.width * pixels.height > 400_000 || max(pixels.width, pixels.height) > 4096 {
                let result: CompileResult = try call("compile", request)
                let artwork = result.pdf.flatMap { data in
                    PDFDocument(data: data).map { PreviewArtwork(contents: .vector($0, byteCount: data.count), size: size) }
                }
                return Preview(request: job.request, density: job.density, artwork: artwork, diagnostics: result.diagnostics)
            }
            let (image, diagnostics) = try rasterPreview(request, density: job.density)
            return Preview(request: job.request, density: job.density,
                           artwork: image.map { PreviewArtwork(contents: .bitmap($0), size: size) },
                           diagnostics: diagnostics)
        } catch {
            let diagnostic = TypstDiagnostic(message: error.localizedDescription, hint: nil, section: nil,
                                             start: nil, end: nil, severity: "error")
            return Preview(request: job.request, density: job.density, artwork: nil, diagnostics: [diagnostic])
        }
    }

    private static func rasterPreview(_ request: CompileRequest, density: Double) throws -> (CGImage?, [TypstDiagnostic]) {
        #if canImport(TypstabilityEngine)
        let response = try withJSON(request) { ta_preview($0, density) }
        guard let response else { throw AppFailure("The Rust engine returned no preview.") }
        var providerOwnsResponse = false
        defer { if !providerOwnsResponse { ta_preview_free(response) } }

        let buffer = response.pointee
        guard let metadata = buffer.metadata else { throw AppFailure("The Rust engine returned an invalid preview.") }
        let decoded: PreviewMetadata = try decode(metadata)
        guard let bytes = buffer.pixels else { return (nil, decoded.diagnostics) }
        let width = Int(buffer.width)
        let height = Int(buffer.height)
        guard width > 0, width <= 4096, height > 0, height <= 4096,
              buffer.length == width * height * 4,
              let provider = CGDataProvider(dataInfo: UnsafeMutableRawPointer(response), data: bytes, size: buffer.length,
                                            releaseData: { owner, _, _ in
                                                if let owner { ta_preview_free(owner.assumingMemoryBound(to: TAPreview.self)) }
                                            }) else { throw AppFailure("The Rust engine returned invalid pixels.") }
        providerOwnsResponse = true
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: colorSpace, bitmapInfo: bitmapInfo,
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw AppFailure("The preview bitmap could not be displayed.") }
        return (image, decoded.diagnostics)
        #else
        throw AppFailure("The Rust engine is unavailable.")
        #endif
    }

    static func call<Request: Encodable, Value: Decodable>(
        _ operation: String, _ request: Request
    ) throws -> Value {
        #if canImport(TypstabilityEngine)
        guard let response = try withJSON(request, { input in operation.withCString { ta_call($0, input) } }) else {
            throw AppFailure("The Rust engine returned no response.")
        }
        defer { ta_free(response) }
        return try decode(response)
        #else
        throw AppFailure("The Rust engine is unavailable.")
        #endif
    }

    private static func withJSON<Request: Encodable, Result>(
        _ request: Request, _ call: (UnsafePointer<CChar>) -> Result
    ) throws -> Result {
        var input = try JSONEncoder().encode(request)
        input.append(0)
        return input.withUnsafeBytes { call($0.bindMemory(to: CChar.self).baseAddress!) }
    }

    private static func decode<Value: Decodable>(_ response: UnsafePointer<CChar>) throws -> Value {
        let bytes = Data(bytes: response, count: strlen(response))
        let decoded = try JSONDecoder().decode(Response<Value>.self, from: bytes)
        if let value = decoded.value { return value }
        throw AppFailure(decoded.error ?? "The Rust engine returned an invalid response.")
    }
}
