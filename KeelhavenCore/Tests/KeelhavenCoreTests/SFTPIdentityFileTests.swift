import XCTest
@testable import KeelhavenCore

/// Choosing the key an SFTP destination logs in with. restic has no setting
/// of its own for that: the key reaches ssh as extra words through
/// `-o sftp.args=…`, so most of what is tested here is that those words
/// arrive intact.
final class SFTPIdentityFileTests: XCTestCase {
    private var workDirectory: URL!

    override func setUpWithError() throws {
        workDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeelhavenSFTPKey-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let workDirectory {
            try? FileManager.default.removeItem(at: workDirectory)
        }
    }

    private func config(key: String?) -> SFTPConfig {
        SFTPConfig(user: "backup", host: "nas.local", port: 2222, path: "/backups/mac", identityFile: key)
    }

    // MARK: - The option

    func testNoKeyAddsNothing() {
        XCTAssertEqual(config(key: nil).sshArguments, [])
        XCTAssertEqual(config(key: "").sshArguments, [])
        XCTAssertEqual(Destination.sftp(config(key: nil)).resticOptions, [])
        XCTAssertEqual(Destination.local(path: "/Volumes/Backup").resticOptions, [])
    }

    func testAKeyBecomesOneQuotedOption() {
        let config = config(key: "/Users/me/.ssh/nas key")
        XCTAssertEqual(config.sshArguments, ["-i", "/Users/me/.ssh/nas key", "-o", "IdentitiesOnly=yes"])
        XCTAssertEqual(Destination.sftp(config).resticOptions, [
            "-o",
            #""sftp.args=""-i"" ""/Users/me/.ssh/nas key"" ""-o"" ""IdentitiesOnly=yes""""#,
        ])
    }

    /// A path no quoting gets through is left out rather than mangled. The
    /// editors refuse it, so only a hand-edited plan gets this far.
    func testAnUnquotableKeyIsLeftOut() {
        for key in [#"/k/say "hi""#, "/k/two\nlines", "/k/cr\r", #"/k/ends\"#] {
            XCTAssertEqual(Destination.sftp(config(key: key)).resticOptions, [], key)
        }
        XCTAssertNil(SFTPConfig.quotedOption("sftp.args", words: ["fine", #"not "fine""#]))
    }

    // MARK: - Checking a path

    func testPathProblems() throws {
        let key = workDirectory.appendingPathComponent("id_nas")
        try Data("key".utf8).write(to: key)

        XCTAssertNil(SFTPConfig.problem(withIdentityFile: ""))
        XCTAssertNil(SFTPConfig.problem(withIdentityFile: key.path))
        XCTAssertEqual(SFTPConfig.problem(withIdentityFile: "id_nas"), .notAbsolute)
        XCTAssertEqual(SFTPConfig.problem(withIdentityFile: key.path + ".pub"), .publicKey)
        XCTAssertEqual(SFTPConfig.problem(withIdentityFile: key.path + "-missing"), .missing)
        XCTAssertEqual(SFTPConfig.problem(withIdentityFile: workDirectory.path), .missing)
        XCTAssertEqual(SFTPConfig.problem(withIdentityFile: #"/k/"quoted""#), .unquotable)
    }

    // MARK: - Saved plans

    /// Plans saved before the setting existed have no key in the file, and
    /// a plan without a key is written the same way they were.
    func testOlderPlansDecodeAndNoKeyIsNotWritten() throws {
        let old = #"{"user":"backup","host":"nas.local","port":22,"path":"/b"}"#
        let decoded = try JSONDecoder().decode(SFTPConfig.self, from: Data(old.utf8))
        XCTAssertNil(decoded.identityFile)

        let encoded = String(decoding: try JSONEncoder().encode(decoded), as: UTF8.self)
        XCTAssertFalse(encoded.contains("identityFile"))

        let withKey = config(key: "/Users/me/.ssh/id_nas")
        XCTAssertEqual(try JSONDecoder().decode(SFTPConfig.self, from: JSONEncoder().encode(withKey)), withKey)
    }

    // MARK: - Against restic

    /// A script that writes its arguments one per line to `log`.
    private func recorder(named name: String, log: URL, exitCode: Int32) throws -> URL {
        let script = workDirectory.appendingPathComponent(name)
        try """
        #!/bin/sh
        for arg in "$@"; do printf '%s\\n' "$arg"; done > '\(log.path)'
        exit \(exitCode)
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    private func lines(of url: URL) throws -> [String] {
        try String(contentsOf: url, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
    }

    /// Every command the runner starts carries the option ahead of the
    /// subcommand, one-shot and streamed alike.
    func testTheRunnerPassesTheOptionToEveryCommand() async throws {
        let log = workDirectory.appendingPathComponent("args")
        let runner = ResticRunner(binaryURL: try recorder(named: "restic", log: log, exitCode: 0))
        let destination = Destination.sftp(config(key: "/Users/me/.ssh/id_nas"))
        let credentials = RepoCredentials(repositoryPassword: "x")

        try await runner.runIgnoringOutput(.check(data: destination.checkSample), destination: destination, credentials: credentials)
        XCTAssertEqual(try lines(of: log), destination.resticOptions + ["check", "--read-data-subset=1G"])

        for try await _ in runner.listStream(.ls(snapshotID: "abc"), destination: destination, credentials: credentials) {}
        XCTAssertEqual(try lines(of: log), destination.resticOptions + ["ls", "abc", "--json"])
    }

    /// The whole point: real restic, given the option, starts ssh with the
    /// key. A stand-in `ssh` early on the PATH records what it was given; the
    /// key's path has a space, a quote mark of the other kind, a `$` and a
    /// comma — each meaningful to one of the layers it passes through.
    func testResticHandsSSHTheKey() throws {
        guard let restic = IntegrationTestSupport.locateRestic() else {
            throw XCTSkip("restic is not installed; run: brew install restic")
        }
        let bin = workDirectory.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let log = workDirectory.appendingPathComponent("ssh-args")
        _ = try recorder(named: "bin/ssh", log: log, exitCode: 1)

        let key = "/Users/me/.ssh/it's $HOME, my key"
        let destination = Destination.sftp(config(key: key))

        let process = Process()
        process.executableURL = restic
        process.arguments = destination.resticOptions + ["snapshots", "--no-lock"]
        process.environment = [
            "PATH": "\(bin.path):/usr/bin:/bin",
            "HOME": workDirectory.path,
            "RESTIC_REPOSITORY": destination.repositoryLocation,
            "RESTIC_PASSWORD": "x",
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()

        // The stand-in refused, so restic gave up; what matters is what it
        // was asked to run.
        XCTAssertNotEqual(process.terminationStatus, 0)
        XCTAssertEqual(try lines(of: log), [
            "nas.local", "-p", "2222", "-l", "backup",
            "-i", key, "-o", "IdentitiesOnly=yes",
            "-s", "sftp",
        ])
    }
}
