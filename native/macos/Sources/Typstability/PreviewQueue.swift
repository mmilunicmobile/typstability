import Foundation

struct PreviewJob: Equatable {
    enum Destination: Equatable { case box, styles, resize(UUID) }

    let projectId: String
    let request: CompileRequest
    let density: Double
    let destination: Destination

    var engineRequest: CompileRequest {
        let key = destination == .styles ? "\(projectId)/styles" : "\(projectId)/box/\(request.id)"
        return CompileRequest(id: key, source: request.source, prelude: request.prelude, width: request.width,
                              height: request.height, topInset: request.topInset, pageFill: request.pageFill)
    }
}

/// Holds only the newest ordered work from the main thread. Interactive work can
/// move ahead of thumbnails as soon as the one running render completes.
final class PreviewQueue {
    private let worker = DispatchQueue(label: "Typstability.preview", qos: .userInitiated)
    private let render: (PreviewJob) -> Preview
    private var pending: ArraySlice<PreviewJob> = []
    private var running: PreviewJob?
    private var scheduled = false
    var onResult: ((PreviewJob, Preview) -> Void)?

    init(render: @escaping (PreviewJob) -> Preview) {
        self.render = render
    }

    func submit(_ jobs: [PreviewJob]) {
        pending = ArraySlice(jobs.filter { $0 != running })
        advance()
    }

    private func advance() {
        guard running == nil, !scheduled, !pending.isEmpty else { return }
        scheduled = true
        // Same event-loop edits coalesce without a typing debounce. A queued
        // thumbnail can be replaced before it starts if the user begins typing.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scheduled = false
            guard let job = self.pending.popFirst() else { return }
            self.running = job
            self.worker.async { [weak self, render = self.render] in
                let preview = render(job)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.running = nil
                    self.onResult?(job, preview)
                    self.advance()
                }
            }
        }
    }
}

struct PreviewViewport: Equatable {
    struct VisiblePage: Equatable {
        let id: String
        let rect: CGRect
    }

    let pages: [VisiblePage]
    let density: Double
}
