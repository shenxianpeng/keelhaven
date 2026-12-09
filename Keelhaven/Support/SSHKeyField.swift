import AppKit
import SwiftUI
import KeelhavenCore

/// The SFTP key: a path, typed or picked, with what is wrong with it said
/// underneath. Shared by the wizard's SFTP form and Edit Plan, which is the
/// one place a plan's destination can still change, since a new key for the
/// same server is not a new repository.
///
/// Two views rather than one, so the wizard can put the row inside its
/// form, where the label lines up with User, Host and the rest, and the
/// note under it.
enum SSHKeyField {
    /// "SSH key", the path, and the buttons that fill or clear it.
    struct Row: View {
        @Binding var path: String

        var body: some View {
            LabeledContent("SSH key") {
                HStack {
                    TextField("SSH key", text: $path, prompt: Text("Default keys and ssh-agent"))
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                    Button("Choose…") {
                        if let picked = SSHKeyField.pickKey(startingAt: path) {
                            path = picked
                        }
                    }
                    if !path.isEmpty {
                        Button {
                            path = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Use the default keys")
                    }
                }
            }
        }
    }

    /// What is wrong with the path, or else what ssh will do with it.
    struct Note: View {
        let path: String

        var body: some View {
            if let problem = SSHKeyField.problem(with: path) {
                HintCallout(.error, verbatim: SSHKeyField.message(for: problem))
            } else {
                Text(path.isEmpty
                     ? "Without a key, ssh tries your ssh-agent, the IdentityFile lines in ~/.ssh/config and the default names such as id_ed25519 — not every key in ~/.ssh."
                     : "Only this key is offered to the server. If it has a passphrase, add it to ssh-agent or the Keychain first: Keelhaven cannot answer a prompt.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The path as it will be saved: trimmed, with `~` spelled out, because
    /// ssh runs without a shell to expand it.
    static func resolved(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "" : (trimmed as NSString).expandingTildeInPath
    }

    /// What a plan stores: the resolved path, or nil for "no particular key".
    static func stored(_ path: String) -> String? {
        let resolved = resolved(path)
        return resolved.isEmpty ? nil : resolved
    }

    static func problem(with path: String) -> SFTPConfig.IdentityFileProblem? {
        SFTPConfig.problem(withIdentityFile: resolved(path))
    }

    fileprivate static func message(for problem: SFTPConfig.IdentityFileProblem) -> String {
        switch problem {
        case .notAbsolute:
            return String(localized: "Enter the key's full path, starting with / or ~.")
        case .missing:
            return String(localized: "There is no key file at this path.")
        case .publicKey:
            return String(localized: "That's the public key. Choose the private key: the same name without .pub.")
        case .unquotable:
            return String(localized: "Keelhaven can't pass a path with quotes, line breaks or a trailing backslash to ssh. Rename or move the key.")
        }
    }

    /// An open panel that starts in `~/.ssh` and shows it, since Finder
    /// hides dot folders and every key lives in one.
    fileprivate static func pickKey(startingAt current: String) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.prompt = String(localized: "Use Key")
        panel.message = String(localized: "Choose the private key to log in with — the file without .pub.")
        let resolvedCurrent = resolved(current)
        panel.directoryURL = resolvedCurrent.isEmpty
            ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh", isDirectory: true)
            : URL(fileURLWithPath: resolvedCurrent).deletingLastPathComponent()
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.urls.first else { return nil }
        return url.path
    }
}
