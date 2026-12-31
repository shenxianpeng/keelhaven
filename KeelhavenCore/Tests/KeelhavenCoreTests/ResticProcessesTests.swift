import XCTest
@testable import KeelhavenCore

/// Quitting stops every restic that is running, and waits for it. Small
/// scripts stand in for restic here, so this runs anywhere;
/// `ResticRunnerIntegrationTests` does it once more with the real one.
final class ResticProcessesTests: XCTestCase {
    private var workDirectory: URL!

    private let destination = Destination.local(path: "/tmp/unused-repo")
    private let credentials = RepoCredentials(repositoryPassword: "pw", s3SecretAccessKey: nil)
    private let backup = ResticCommand.backup(sources: ["/tmp"], excludes: [], tag: nil, performance: .off, options: .off)

    private var started: URL { workDirectory.appendingPathComponent("started") }
    private var cleanedUp: URL { workDirectory.appendingPathComponent("cleaned-up") }

    override func setUpWithError() throws {
        workDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeelhavenProcesses-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: workDirectory)
    }

    private func fakeBinary(script: String) throws -> URL {
        let url = workDirectory.appendingPathComponent("fake-restic")
        try ("#!/bin/sh\n" + script + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    /// Runs until it is sent SIGINT, then says that it cleaned up and exits
    /// with restic's code for that. The real one removes its lock there.
    /// Left alone it ends after eight seconds, so that a failing test ends too.
    private func binaryThatRunsUntilInterrupted() throws -> URL {
        try fakeBinary(script: """
        trap 'echo yes > "\(cleanedUp.path)"; exit 130' INT
        echo yes > "\(started.path)"
        i=0
        while [ $i -lt 160 ]; do /bin/sleep 0.05; i=$((i+1)); done
        """)
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    private func waitUntilStarted() async throws {
        for _ in 0..<400 where !exists(started) {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(exists(started), "the stand-in for restic never started")
    }

    func testStoppingInterruptsARunningBackupAndWaitsForIt() async throws {
        let processes = ResticProcesses()
        let runner = ResticRunner(binaryURL: try binaryThatRunsUntilInterrupted(), processes: processes)
        let run = Task { () -> Error? in
            do {
                for try await _ in runner.backupStream(backup, destination: destination, credentials: credentials) {}
                return nil
            } catch {
                return error
            }
        }
        try await waitUntilStarted()
        XCTAssertTrue(processes.isAnyRunning)

        XCTAssertTrue(processes.interruptAll(), "there was a restic to stop")
        await processes.waitUntilNoneRunning(atMost: .seconds(5))

        XCTAssertFalse(processes.isAnyRunning)
        XCTAssertTrue(exists(cleanedUp), "restic was gone before it could clean up")
        let error = await run.value
        XCTAssertEqual(error as? ResticError, .commandFailed(exitCode: 130, message: ""))
    }

    /// A check or a retention pass: one command, no stream.
    func testStoppingInterruptsACommandThatDoesNotStream() async throws {
        let processes = ResticProcesses()
        let runner = ResticRunner(binaryURL: try binaryThatRunsUntilInterrupted(), processes: processes)
        let run = Task { () -> Error? in
            do {
                try await runner.runIgnoringOutput(.check(data: destination.checkSample), destination: destination, credentials: credentials)
                return nil
            } catch {
                return error
            }
        }
        try await waitUntilStarted()

        XCTAssertTrue(processes.interruptAll())
        await processes.waitUntilNoneRunning(atMost: .seconds(5))

        XCTAssertFalse(processes.isAnyRunning)
        XCTAssertTrue(exists(cleanedUp), "restic was gone before it could clean up")
        let error = await run.value
        XCTAssertEqual(error as? ResticError, .commandFailed(exitCode: 130, message: ""))
    }

    /// The check chained onto a backup that ended as Keelhaven began to quit.
    func testNothingStartsOnceStopped() async throws {
        let processes = ResticProcesses()
        XCTAssertFalse(processes.interruptAll(), "nothing was running")
        let runner = ResticRunner(binaryURL: try binaryThatRunsUntilInterrupted(), processes: processes)

        do {
            try await runner.runIgnoringOutput(.check(data: destination.checkSample), destination: destination, credentials: credentials)
            XCTFail("the command ran")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        do {
            for try await _ in runner.backupStream(backup, destination: destination, credentials: credentials) {}
            XCTFail("the backup ran")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }

        XCTAssertFalse(exists(started))
        XCTAssertFalse(processes.isAnyRunning)
    }

    /// restic finishes the uploads it has under way before it exits. Over a
    /// slow connection that can take a minute, and quitting does not.
    func testWaitingGivesUpAfterItsLimit() async throws {
        let binary = try fakeBinary(script: """
        trap '' INT
        echo yes > "\(started.path)"
        /bin/sleep 2
        """)
        let processes = ResticProcesses()
        let runner = ResticRunner(binaryURL: binary, processes: processes)
        let run = Task {
            try? await runner.runIgnoringOutput(.check(data: destination.checkSample), destination: destination, credentials: credentials)
        }
        try await waitUntilStarted()

        XCTAssertTrue(processes.interruptAll())
        let began = ContinuousClock.now
        await processes.waitUntilNoneRunning(atMost: .milliseconds(200))

        XCTAssertLessThan(ContinuousClock.now - began, .milliseconds(1500))
        XCTAssertTrue(processes.isAnyRunning)

        _ = await run.value
        XCTAssertFalse(processes.isAnyRunning)
    }
}
