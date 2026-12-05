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
}
