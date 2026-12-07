import Foundation

public struct HistoryStore: Sendable {
    public static let maxJobs = 200
    public let fileURL: URL

    public init(fileURL: URL = AppPaths.historyFile()) {
        self.fileURL = fileURL
    }

    /// Loads persisted jobs, dropping entries with tampered/unsupported URLs and filtering
    /// destination paths outside `downloadDir` (when provided).
    public func load(downloadDir: String? = nil) -> [Job] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode([Job].self, from: data) else { return [] }

        let canonDir: URL? = downloadDir.map {
            URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath()
        }
        let dirPrefix: String? = canonDir.map {
            $0.path.hasSuffix("/") ? $0.path : $0.path + "/"
        }

        var jobs: [Job] = []
        jobs.reserveCapacity(min(decoded.count, Self.maxJobs))

        for var job in decoded {
            // Re-validate persisted URLs through LinkParser so a tampered history.json cannot inject arbitrary URLs.
            guard let canonical = LinkParser.canonicalizeSingle(job.url, expectedPlatform: job.platform) else {
                continue
            }

            if let canonDir, let dirPrefix {
                job.destinations = job.destinations.filter { dest in
                    let parent = URL(fileURLWithPath: dest)
                        .deletingLastPathComponent()
                        .standardizedFileURL
                        .resolvingSymlinksInPath()
                    return parent.path == canonDir.path || parent.path.hasPrefix(dirPrefix)
                }
            }

            // Reconcile any job that was mid-download when the app previously exited/crashed.
            if job.status == .downloading {
                job.speed = nil
                job.converting = false
                if hasPartialFiles(for: job, canonDir: canonDir, dirPrefix: dirPrefix) {
                    job.status = .paused
                } else {
                    job.status = .stopped
                    job.progress = 0
                }
            }

            // Preserve canonical URL even if a legacy history entry used a mirror/query variant.
            if job.url != canonical.url {
                job = Job(
                    id: job.id,
                    url: canonical.url,
                    platform: canonical.platform,
                    format: job.format,
                    status: job.status,
                    title: job.title,
                    progress: job.progress,
                    speed: job.speed,
                    converting: job.converting,
                    file: job.file,
                    error: job.error,
                    destinations: job.destinations,
                    createdAt: job.createdAt
                )
            }

            jobs.append(job)
            if jobs.count >= Self.maxJobs {
                break
            }
        }
        return jobs
    }

    public func save(_ jobs: [Job]) {
        let capped = Array(jobs.prefix(Self.maxJobs))
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(capped)
            try AppPaths.writePrivateFile(data, to: fileURL)
        } catch {
            fputs("[clipdrop] failed to persist history: \(error.localizedDescription)\n", stderr)
        }
    }

    private func hasPartialFiles(for job: Job, canonDir: URL?, dirPrefix: String?) -> Bool {
        let fm = FileManager.default
        for dest in job.destinations {
            let url = URL(fileURLWithPath: dest)
            let parent = url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
            if let canonDir, let dirPrefix {
                guard parent.path == canonDir.path || parent.path.hasPrefix(dirPrefix) else { continue }
            }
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
