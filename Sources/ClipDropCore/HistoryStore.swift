import Foundation

public struct HistoryStore: Sendable {
    public static let maxJobs = 200
    public let fileURL: URL

    public init(fileURL: URL = AppPaths.historyFile()) {
        self.fileURL = fileURL
    }

    public func load() -> [Job] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var jobs = try? decoder.decode([Job].self, from: data) else { return [] }

        // Reconcile any job that was mid-download when the app previously exited/crashed.
        for i in jobs.indices {
            if jobs[i].status == .downloading {
                jobs[i].speed = nil
                jobs[i].converting = false
                if hasPartialFiles(for: jobs[i]) {
                    jobs[i].status = .paused
                } else {
                    jobs[i].status = .stopped
                    jobs[i].progress = 0
                }
            }
        }
        if jobs.count > Self.maxJobs {
            jobs = Array(jobs.prefix(Self.maxJobs))
        }
        return jobs
    }

    public func save(_ jobs: [Job]) {
        let capped = Array(jobs.prefix(Self.maxJobs))
        do {
            let dir = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(capped)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            fputs("[clipdrop] failed to persist history: \(error.localizedDescription)\n", stderr)
        }
    }

    private func hasPartialFiles(for job: Job) -> Bool {
        let fm = FileManager.default
        for dest in job.destinations {
            let url = URL(fileURLWithPath: dest)
            let parent = url.deletingLastPathComponent()
            let stem = url.deletingPathExtension().lastPathComponent
            guard !stem.isEmpty,
                  let contents = try? fm.contentsOfDirectory(atPath: parent.path)
            else { continue }
            for name in contents {
                if name.hasPrefix(stem + ".") && (name.hasSuffix(".part") || name.hasSuffix(".ytdl")) {
                    return true
                }
            }
        }
        return false
    }
}
