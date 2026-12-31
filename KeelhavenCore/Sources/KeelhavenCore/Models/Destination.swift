import Foundation

/// Where a plan's restic repository lives. One repository per plan.
public enum Destination: Codable, Hashable, Sendable {
    /// Local folder, including mounted external drives.
    case local(path: String)
    case s3(S3Config)
    case sftp(SFTPConfig)
    case rest(RESTConfig)

    /// The restic repository location string, passed via RESTIC_REPOSITORY.
    public var repositoryLocation: String {
        switch self {
        case .local(let path):
            return path
        case .s3(let config):
            return config.repositoryLocation
        case .sftp(let config):
            return config.repositoryLocation
        case .rest(let config):
            return config.repositoryLocation
        }
    }

    /// Global restic options this destination needs on every command, ahead
    /// of the subcommand. Only an SFTP destination with a chosen key has
    /// any (`SFTPConfig.resticOptions`).
    public var resticOptions: [String] {
        if case .sftp(let config) = self {
            return config.resticOptions
        }
        return []
    }

    /// Short human-readable label for UI display.
    public var displayName: String {
        switch self {
        case .local(let path):
            return path
        case .s3(let config):
            return "s3://\(config.bucket)"
        case .sftp(let config):
            return "\(config.user)@\(config.host)"
        case .rest(let config):
            return config.displayName
        }
    }
}

extension Destination {
    /// The folders among `sources` that this repository is stored in: the
    /// repository's own folder, or any folder above it.
    ///
    /// A plan must not back one of these up. Every run would store the
    /// repository inside itself, and it would grow by about its own size each
    /// time. Only a local repository can be inside a folder on this Mac.
    public func sourcesContainingRepository(_ sources: [String]) -> [String] {
        guard case .local(let path) = self, !path.isEmpty else { return [] }
        let repository = Self.pathComponents(of: path)
        return sources.filter { source in
            !source.isEmpty && repository.starts(with: Self.pathComponents(of: source))
        }
    }

    /// Whole folder names, so `/Users/me/Doc` is not above `/Users/me/Documents`.
    private static func pathComponents(of path: String) -> [String] {
        URL(fileURLWithPath: (path as NSString).standardizingPath).pathComponents
    }
}

/// S3-compatible object storage. The secret access key is never stored here —
/// it lives in the Keychain and is injected via AWS_SECRET_ACCESS_KEY at run time.
public struct S3Config: Codable, Hashable, Sendable {
    /// Endpoint host, with or without scheme, e.g. "s3.amazonaws.com" or "https://minio.example.com:9000".
    public var endpoint: String
    public var bucket: String
    /// Optional key prefix inside the bucket; empty means repository at bucket root.
    public var pathPrefix: String
    public var accessKeyID: String

    public init(endpoint: String, bucket: String, pathPrefix: String, accessKeyID: String) {
        self.endpoint = endpoint
        self.bucket = bucket
        self.pathPrefix = pathPrefix
        self.accessKeyID = accessKeyID
    }

    /// True when the endpoint points at Backblaze B2's S3-compatible API.
    ///
    /// B2 needs one thing no other S3 provider does: deleting an object
    /// through the S3 API only *hides* it there, so every version restic
    /// removes keeps costing money until a bucket lifecycle rule clears it —
    /// something `forget --prune` can never do from this side (issue #47).
    /// The wizard uses this to say so while the endpoint is being typed.
    ///
    /// Matched on the host suffix rather than by `contains`, so a bucket or
    /// a self-hosted endpoint that merely mentions the name — say
    /// `minio.backblazeb2.com.example.net` — is not mistaken for B2. Any
    /// scheme, port, path or trailing dot is stripped first.
    public var isBackblazeB2: Bool {
        var host = endpoint.lowercased()
        if let schemeRange = host.range(of: "://") {
            host = String(host[schemeRange.upperBound...])
        }
        host = String(host.prefix { $0 != "/" })
        // Strip credentials and port: "user@host:9000" -> "host".
        if let at = host.lastIndex(of: "@") {
            host = String(host[host.index(after: at)...])
        }
        host = String(host.prefix { $0 != ":" })
        while host.hasSuffix(".") {
            host.removeLast()
        }
        return host == "backblazeb2.com" || host.hasSuffix(".backblazeb2.com")
    }

    public var repositoryLocation: String {
        var endpointWithScheme = endpoint
        if !endpointWithScheme.contains("://") {
            endpointWithScheme = "https://" + endpointWithScheme
        }
        var location = "s3:\(endpointWithScheme)/\(bucket)"
        let prefix = pathPrefix.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !prefix.isEmpty {
            location += "/\(prefix)"
        }
        return location
    }
}

/// SFTP/NAS destination. Authenticates the way `ssh` on its own would — the
/// agent, `~/.ssh/config` and the default key names — unless `identityFile`
/// names a key.
public struct SFTPConfig: Codable, Hashable, Sendable {
    public var user: String
    public var host: String
    public var port: Int
    /// Path on the remote host. Absolute paths must start with "/".
    public var path: String
    /// The private key to log in with, absolute. Nil (or empty) leaves the
    /// choice to ssh, which tries only the agent, `IdentityFile` lines in
    /// `~/.ssh/config` and the default names (`id_ed25519`, `id_rsa`, …) —
    /// never every key in `~/.ssh`. Optional in the file, so plans saved
    /// before it existed decode unchanged.
    public var identityFile: String?

    public init(user: String, host: String, port: Int = 22, path: String, identityFile: String? = nil) {
        self.user = user
        self.host = host
        self.port = port
        self.path = path
        self.identityFile = identityFile
    }

    /// The key, when one is set.
    var chosenIdentityFile: String? {
        guard let identityFile, !identityFile.isEmpty else { return nil }
        return identityFile
    }

    /// What ssh is given on top of host, port and user: the key, and
    /// `IdentitiesOnly` so that it is the only one offered. Without that ssh
    /// offers every agent key first, and a server that allows few attempts
    /// (`MaxAuthTries`, 6 by default) can turn the connection away before
    /// the chosen key's turn comes. The agent still serves this key's
    /// passphrase if it holds it.
    public var sshArguments: [String] {
        guard let identityFile = chosenIdentityFile else { return [] }
        return ["-i", identityFile, "-o", "IdentitiesOnly=yes"]
    }

    /// The global restic options that pass `sshArguments` on: restic's own
    /// `ssh` command line takes extra words through `-o sftp.args=…`
    /// (restic 0.19.1, `internal/backend/sftp`).
    ///
    /// Empty when there is nothing to add, or when the key's path cannot be
    /// written into that option (`IdentityFileProblem.unquotable`). The
    /// editors refuse such a path, so only a hand-edited plan can get here,
    /// and ssh then simply runs without the key.
    public var resticOptions: [String] {
        guard !sshArguments.isEmpty, let value = Self.quotedOption("sftp.args", words: sshArguments) else { return [] }
        return ["-o", value]
    }

    /// `name=` followed by `words`, quoted for the two layers restic puts an
    /// `-o` value through. Both were checked against restic 0.19.1:
    ///
    /// - The value is read as CSV first, so it is wrapped in double quotes,
    ///   with each quote inside it doubled.
    /// - The words are then split the way a shell would, honouring double
    ///   quotes. There is no escape inside them: `\"` keeps the backslash and
    ///   does not end the quote. So a word may not hold a quote, may not end
    ///   in a backslash, and may not hold a line break.
    ///
    /// Nil when a word breaks one of those rules.
    static func quotedOption(_ name: String, words: [String]) -> String? {
        guard words.allSatisfy(isQuotable) else { return nil }
        let joined = words.map { "\"\($0)\"" }.joined(separator: " ")
        return "\"" + "\(name)=\(joined)".replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    static func isQuotable(_ word: String) -> Bool {
        !word.contains("\"") && !word.contains("\n") && !word.contains("\r") && !word.hasSuffix("\\")
    }

    /// Why a key path would not work, for the editors to say before saving.
    public enum IdentityFileProblem: Equatable, Sendable {
        /// Not a full path: ssh would look for it relative to wherever
        /// restic happens to start.
        case notAbsolute
        /// Nothing there.
        case missing
        /// The public half. ssh needs the private key, the file without
        /// `.pub`.
        case publicKey
        /// Holds a character that cannot be passed through to ssh (see
        /// `quotedOption`).
        case unquotable
    }

    /// Checks a key path as typed or picked. Nil for an empty path, which
    /// means "no particular key" and is always fine.
    public static func problem(withIdentityFile path: String, fileManager: FileManager = .default) -> IdentityFileProblem? {
        guard !path.isEmpty else { return nil }
        guard isQuotable(path) else { return .unquotable }
        guard path.hasPrefix("/") else { return .notAbsolute }
        guard !path.hasSuffix(".pub") else { return .publicKey }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else { return .missing }
        return nil
    }

    public var repositoryLocation: String {
        if port == 22 {
            return "sftp:\(user)@\(host):\(path)"
        }
        // restic URL form: sftp://user@host:port/relative or sftp://user@host:port//absolute,
        // so the remote path is always appended after a separating "/".
        return "sftp://\(user)@\(host):\(port)/\(path)"
    }
}

/// A restic REST server (https://github.com/restic/rest-server) reached over
/// plain HTTP or HTTPS. v1 targets the server's default mode: no
/// `--private-repos` path layout, no `--append-only`, no self-signed TLS
/// (public CA-signed HTTPS works as-is; a custom CA is not yet supported —
/// see docs/ARCHITECTURE.md).
public struct RESTConfig: Codable, Hashable, Sendable {
    /// Scheme + host + port + optional path, e.g. "http://127.0.0.1:8000/" or
    /// "https://backups.example.com/mac/". Never contains credentials —
    /// those are carried separately so they never end up in RESTIC_REPOSITORY.
    public var url: String
    /// HTTP basic-auth username for a server run with an .htpasswd file.
    /// Empty means the server has no authentication (rest-server --no-auth).
    public var username: String

    public init(url: String, username: String = "") {
        self.url = url
        self.username = username
    }

    public var repositoryLocation: String {
        "rest:\(url)"
    }

    /// True when the URL itself carries a user or password — e.g. a pasted
    /// "rest:https://user:pass@host:8000/" from restic's docs. The wizard
    /// refuses such URLs: the URL is persisted to plans.json in plain text,
    /// and restic prefers embedded credentials over
    /// RESTIC_REST_USERNAME/PASSWORD, so a password here would both touch
    /// disk and silently bypass the Keychain.
    public var urlEmbedsCredentials: Bool {
        guard let components = URLComponents(string: url) else { return false }
        return components.user != nil || components.password != nil
    }

    public var displayName: String {
        guard let components = URLComponents(string: url), let host = components.host else {
            return url
        }
        guard let port = components.port else {
            return "rest://\(host)"
        }
        return "rest://\(host):\(port)"
    }
}
