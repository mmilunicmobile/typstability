import Foundation

@main
struct PreviewQueueTests {
    private struct TestFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func main() {
        do {
            try keepsLatestEditAheadOfBackgroundWork()
            try cancelsJobsThatHaveNotStarted()
            print("Preview queue tests passed.")
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func keepsLatestEditAheadOfBackgroundWork() throws {
        let running = job("running-thumbnail")
        let background = job("background-thumbnail")
        let superseded = job("selected-box", source: "Earlier source")
        let latest = job("selected-box", source: "Latest source")
        let releaseWorker = DispatchSemaphore(value: 0)
        var workerStarted = false
        var completed: [PreviewJob] = []
        let queue = PreviewQueue { job in
            if job == running {
                DispatchQueue.main.async { workerStarted = true }
                releaseWorker.wait()
            }
            return preview(for: job)
        }
        queue.onResult = { job, _ in completed.append(job) }
        queue.submit([running, background])
        defer { releaseWorker.signal() }
        try runUntil("The initial thumbnail never started.") { workerStarted }

        queue.submit([superseded, background])
        queue.submit([latest, background])
        releaseWorker.signal()
        try runUntil("The newest edit and queued thumbnail never completed.") { completed.count >= 3 }
        try expect(completed == [running, latest, background],
                   "The queue must replace an obsolete edit and render the newest edit before queued thumbnails.")
    }

    private static func cancelsJobsThatHaveNotStarted() throws {
        let cancelled = job("cancelled", projectId: "previous-project")
        let nextProject = job("opened", projectId: "next-project")
        let queue = PreviewQueue(render: preview(for:))
        var completed: [PreviewJob] = []
        queue.onResult = { job, _ in completed.append(job) }

        queue.submit([cancelled])
        queue.submit([])
        // Let the originally scheduled main-queue start run while pending is empty.
        var startPassed = false
        DispatchQueue.main.async { startPassed = true }
        try runUntil("The main-queue start did not run.") { startPassed }

        queue.submit([nextProject])
        try runUntil("The next project never rendered.") { completed.contains(nextProject) }
        try expect(completed == [nextProject], "Cancelling pending work must prevent it from rendering after a project change.")
    }

    private static func job(_ id: String, source: String = "", projectId: String = "project") -> PreviewJob {
        PreviewJob(projectId: projectId,
                   request: CompileRequest(id: id, source: source, prelude: "",
                                           width: 100, height: 40, topInset: nil, pageFill: nil),
                   density: 2, destination: .box)
    }

    private static func preview(for job: PreviewJob) -> Preview {
        Preview(request: job.request, density: job.density, artwork: nil, diagnostics: [])
    }

    private static func runUntil(_ message: String, _ isFinished: () -> Bool) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        while !isFinished(), ProcessInfo.processInfo.systemUptime < deadline {
            _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
        }
        try expect(isFinished(), message)
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        guard condition else { throw TestFailure(message: message) }
    }
}
