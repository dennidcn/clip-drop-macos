import ClipDropCore
import Darwin
import Foundation
import Testing

@Suite("ProcessGroupAndLimiter")
struct ProcessGroupTests {
    @Test func terminateGroupKillsChildAndGrandchildProcesses() throws {
        let proc = try ContainedProcess.spawn(
            executable: "/bin/sh",
            arguments: ["-c", "sleep 30 & echo $!; wait"]
        )

        var buf = [UInt8](repeating: 0, count: 64)
        let n = Darwin.read(proc.stdoutFD, &buf, buf.count)
        close(proc.stdoutFD)
        close(proc.stderrFD)

        try #require(n > 0, "Expected grandchild PID on stdout")
        let pidStr = String(decoding: buf[0..<n], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let grandchildPID = try #require(pid_t(pidStr))

        #expect(Darwin.kill(grandchildPID, 0) == 0)

        proc.terminateGroup()
        _ = proc.waitUntilExit()

        var alive = true
        for _ in 0..<20 {
            if Darwin.kill(grandchildPID, 0) != 0 && errno == ESRCH {
                alive = false
                break
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        #expect(!alive, "Grandchild process survived process-group termination")
    }

    @Test func jobRunControlOrdering() {
        let haltedEarly = JobRunControl()
        #expect(!haltedEarly.requestHalt(.pause))
        #expect(!haltedEarly.begin())

        let startedFirst = JobRunControl()
        #expect(startedFirst.begin())
        #expect(startedFirst.requestHalt(.pause))
        #expect(startedFirst.stopper.isStopped)
    }

    @Test func downloadLimiterDropsHaltedWaiter() async {
        let limiter = DownloadLimiter(maxConcurrent: 2)
        let got1 = await limiter.acquire { false }
        let got2 = await limiter.acquire { false }
        #expect(got1)
        #expect(got2)

        final class Flag: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            func set() { lock.lock(); value = true; lock.unlock() }
            func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
        }
        let flag = Flag()

        let waiter = Task {
            await limiter.acquire { flag.get() }
        }
        try? await Task.sleep(for: .milliseconds(50))
        flag.set()
        await limiter.wakeHalted()

        let acquired = await waiter.value
        #expect(!acquired, "Halted waiter should not acquire a slot")
        await limiter.release()
        await limiter.release()
    }

    @Test func sanitizedEnvironmentStripsDangerousVariables() {
        let env = ContainedProcess.sanitizedEnvironment(base: [
            "HOME": "/Users/test",
            "TMPDIR": "/tmp",
            "PATH": "/tmp/evil:/usr/bin",
            "PYTHONPATH": "/tmp/evil_py",
            "PYTHONSTARTUP": "/tmp/evil.py",
            "DYLD_INSERT_LIBRARIES": "/tmp/evil.dylib",
            "XDG_CONFIG_HOME": "/tmp/evil_cfg",
            "HTTPS_PROXY": "http://127.0.0.1:8888",
            "SSL_CERT_FILE": "/tmp/evil.pem",
        ])

        #expect(env["HOME"] == "/Users/test")
        #expect(env["TMPDIR"] == "/tmp")
        #expect(env["PATH"] == "/usr/bin:/bin")
        #expect(env["PYTHONNOUSERSITE"] == "1")
        #expect(env["PYTHONPATH"] == nil)
        #expect(env["PYTHONSTARTUP"] == nil)
        #expect(env["DYLD_INSERT_LIBRARIES"] == nil)
        #expect(env["XDG_CONFIG_HOME"] == nil)
        #expect(env["HTTPS_PROXY"] == nil)
        #expect(env["SSL_CERT_FILE"] == nil)
    }

    @Test func toolManagerRejectsWorldWritableAndSymlinkArchives() throws {
        // System search paths must be fixed and never include /tmp.
        #expect(ToolManager.systemSearchPaths() == ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"])

        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("clipdrop_tm_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        // World-writable directory executable must be rejected.
        let openDir = base.appendingPathComponent("world_writable", isDirectory: true)
        try fm.createDirectory(at: openDir, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o777], ofItemAtPath: openDir.path)
        let badExe = openDir.appendingPathComponent("tool")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: badExe)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: badExe.path)
        #expect(!ToolManager.isSafeExecutable(at: badExe))

        // Private 0700 directory with 0755 executable must be accepted.
        let safeDir = base.appendingPathComponent("private", isDirectory: true)
        try AppPaths.ensurePrivateDirectory(safeDir)
        let goodExe = safeDir.appendingPathComponent("tool")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: goodExe)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: goodExe.path)
        #expect(ToolManager.isSafeExecutable(at: goodExe))

        // Build test ZIP archives with python3 (symlink entry, oversized entry, valid entry).
        let symZip = base.appendingPathComponent("sym.zip")
        let bigZip = base.appendingPathComponent("big.zip")
        let okZip = base.appendingPathComponent("ok.zip")

        let py = Process()
        py.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        py.arguments = ["-c", """
        import sys, zipfile
        with zipfile.ZipFile(sys.argv[1], 'w') as z:
            info = zipfile.ZipInfo('ffmpeg')
            info.external_attr = (0o120777 << 16)
            z.writestr(info, '/bin/sh')
        with zipfile.ZipFile(sys.argv[2], 'w', compression=zipfile.ZIP_DEFLATED) as z:
            z.writestr('ffmpeg', b'A' * 4096)
        with zipfile.ZipFile(sys.argv[3], 'w') as z:
            z.writestr('ffmpeg', b'#!/bin/sh\\nexit 0\\n')
        """, symZip.path, bigZip.path, okZip.path]
        try py.run()
        py.waitUntilExit()
        try #require(py.terminationStatus == 0)

        #expect(throws: Error.self) {
            _ = try ToolManager.inspectZipEntry(zipPath: symZip, executableName: "ffmpeg", maxBytes: 1024 * 1024)
        }
        #expect(throws: Error.self) {
            _ = try ToolManager.inspectZipEntry(zipPath: bigZip, executableName: "ffmpeg", maxBytes: 1024)
        }
        let okSize = try ToolManager.inspectZipEntry(zipPath: okZip, executableName: "ffmpeg", maxBytes: 1024)
        #expect(okSize == 17)
    }
}
