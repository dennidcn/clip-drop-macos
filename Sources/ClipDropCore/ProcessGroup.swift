import Darwin
import Foundation

/// Thread-safe registry of active download process groups so app exit can terminate every
/// running `yt-dlp` and its child processes (`ffmpeg`, `deno`) immediately.
public final class ProcessGroupRegistry: @unchecked Sendable {
    public static let shared = ProcessGroupRegistry()

    private let lock = NSLock()
    private var activePGIDs: Set<pid_t> = []

    private init() {}

    public func register(_ pgid: pid_t) {
        guard pgid > 0 else { return }
        lock.lock()
        activePGIDs.insert(pgid)
        lock.unlock()
    }

    public func unregister(_ pgid: pid_t) {
        lock.lock()
        activePGIDs.remove(pgid)
        lock.unlock()
    }

    /// Sends SIGTERM then SIGKILL to every tracked process group.
    public func killAll() {
        lock.lock()
        let pgids = Array(activePGIDs)
        lock.unlock()

        for pgid in pgids {
            Darwin.kill(-pgid, SIGTERM)
        }
        if !pgids.isEmpty {
            usleep(150_000)
            for pgid in pgids {
                Darwin.kill(-pgid, SIGKILL)
            }
        }
    }
}

/// Handle to a child process spawned in its own POSIX process group (`pgid == pid`).
public final class ContainedProcess: @unchecked Sendable {
    public let pid: pid_t
    public let stdoutFD: Int32
    public let stderrFD: Int32

    private let lock = NSLock()
    private var terminated = false
    private var waited = false

    private init(pid: pid_t, stdoutFD: Int32, stderrFD: Int32) {
        self.pid = pid
        self.stdoutFD = stdoutFD
        self.stderrFD = stderrFD
        ProcessGroupRegistry.shared.register(pid)
    }

    /// Spawns `executable` with `arguments` in a new process group (`POSIX_SPAWN_SETPGROUP`),
    /// returning piped stdout and stderr file descriptors.
    public static func spawn(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil
    ) throws -> ContainedProcess {
        var stdoutPipe: [Int32] = [0, 0]
        var stderrPipe: [Int32] = [0, 0]

        guard pipe(&stdoutPipe) == 0 else {
            throw ClipDropError.downloadFailed("Failed to create stdout pipe (errno \(errno)).")
        }
        guard pipe(&stderrPipe) == 0 else {
            close(stdoutPipe[0])
            close(stdoutPipe[1])
            throw ClipDropError.downloadFailed("Failed to create stderr pipe (errno \(errno)).")
        }

        // Prevent parent read ends from leaking into child or other concurrent children.
        _ = fcntl(stdoutPipe[0], F_SETFD, FD_CLOEXEC)
        _ = fcntl(stderrPipe[0], F_SETFD, FD_CLOEXEC)

        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addclose(&fileActions, stdoutPipe[0])
        posix_spawn_file_actions_addclose(&fileActions, stderrPipe[0])
        posix_spawn_file_actions_adddup2(&fileActions, stdoutPipe[1], STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, stderrPipe[1], STDERR_FILENO)
        posix_spawn_file_actions_addclose(&fileActions, stdoutPipe[1])
        posix_spawn_file_actions_addclose(&fileActions, stderrPipe[1])

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }

        // Put child in its own process group (pgid = pid) and close extra inherited FDs.
        let flags = Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)
        posix_spawnattr_setflags(&attr, flags)
        posix_spawnattr_setpgroup(&attr, 0)

        let argvStrings = [executable] + arguments
        var argv: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) }
        argv.append(nil)
        defer {
            for ptr in argv where ptr != nil { free(ptr) }
        }

        var envDict = ProcessInfo.processInfo.environment
        envDict["PYTHONIOENCODING"] = "utf-8"
        envDict["PYTHONUTF8"] = "1"
        if let environment {
            for (k, v) in environment {
                envDict[k] = v
            }
        }
        var envp: [UnsafeMutablePointer<CChar>?] = envDict.map { strdup("\($0.key)=\($0.value)") }
        envp.append(nil)
        defer {
            for ptr in envp where ptr != nil { free(ptr) }
        }

        var childPID: pid_t = 0
        let spawnStatus = posix_spawn(&childPID, executable, &fileActions, &attr, &argv, &envp)

        // Parent closes write ends immediately so read loops see EOF when child exits.
        close(stdoutPipe[1])
        close(stderrPipe[1])

        guard spawnStatus == 0 else {
            close(stdoutPipe[0])
            close(stderrPipe[0])
            let msg = String(cString: strerror(spawnStatus))
            throw ClipDropError.downloadFailed("Failed to start \(URL(fileURLWithPath: executable).lastPathComponent): \(msg)")
        }

        return ContainedProcess(pid: childPID, stdoutFD: stdoutPipe[0], stderrFD: stderrPipe[0])
    }

    /// Terminates the entire process group (yt-dlp and any child ffmpeg/Deno processes).
    public func terminateGroup() {
        lock.lock()
        let alreadyWaited = waited
        terminated = true
        lock.unlock()

        guard !alreadyWaited else { return }
        // Negative PID signals the entire process group.
        Darwin.kill(-pid, SIGTERM)

        // Escalate to SIGKILL shortly after if the process group hasn't exited.
        let targetPGID = pid
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let done = self.waited
            self.lock.unlock()
            if !done {
                Darwin.kill(-targetPGID, SIGKILL)
            }
        }
    }

    /// Blocks until the child process exits, then cleans up any lingering processes in its group.
    /// Returns the exit code (0 on success, or negative signal number if signaled).
    public func waitUntilExit() -> Int32 {
        var status: Int32 = 0
        while true {
            let result = waitpid(pid, &status, 0)
            if result == -1 && errno == EINTR {
                continue
            }
            break
        }

        lock.lock()
        waited = true
        lock.unlock()

        // Ensure no background child spawned by yt-dlp lingers in the process group.
        Darwin.kill(-pid, SIGKILL)
        ProcessGroupRegistry.shared.unregister(pid)

        // WIFEXITED: (status & 0x7f) == 0 -> exit code is (status >> 8) & 0xff
        let signalBits = status & 0x7f
        if signalBits == 0 {
            return (status >> 8) & 0xff
        }
        return -signalBits
    }
}
