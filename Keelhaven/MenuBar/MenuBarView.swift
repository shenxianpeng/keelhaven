import SwiftUI
import KeelhavenCore

struct MenuBarView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow
    @State private var startAtLogin = false
    @State private var plansHeight: CGFloat = 0

    /// About four plan rows; the fifth peeks out to hint at scrollability,
    /// and the fixed header/footer keep the panel well under even a small
    /// screen's visible height.
    private static let plansMaxHeight: CGFloat = 440

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Keelhaven")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Button {
                    openWindow(id: WindowID.about)
                    NSApp.activate(ignoringOtherApps: true)
                } label: {
                    Image(systemName: "info.circle")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("About Keelhaven")
                .accessibilityLabel("About Keelhaven")
            }

            if let startupError = appState.startupError {
                Label(startupError, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }

            if let planLoadError = appState.planLoadError {
                Label(planLoadError, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }

            if appState.resticBinaryURL == nil {
                // Deliberately the same sentence the failure path throws, read
                // straight off the error rather than restated here: the two
                // drifted apart once already, and this copy is the one users
                // meet first — it sits at the top of the panel on launch,
                // while the other only appears once something is attempted.
                Label(
                    ResticError.binaryNotFound.localizedDescription,
                    systemImage: "exclamationmark.triangle"
                )
                .font(.callout)
                .foregroundStyle(.orange)
            }

            // Only shown when something is actually wrong — a healthy panel
            // stays quiet rather than announcing "all good" every time
            // (issue #65: an always-on summary line fit that app's dashboard,
            // not this one's "quiet until needed" menu bar).
            if attentionCount > 0 {
                Label(attentionSummaryText, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            if appState.updateWaitsForRestic {
                Label("The update installs when restic is done", systemImage: "clock.arrow.circlepath")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if let version = appState.availableUpdateVersion {
                Button {
                    appState.checkForUpdates()
                } label: {
                    Label(String(localized: "New version \(version) available"), systemImage: "arrow.down.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.blue)
                }
                .buttonStyle(.plain)
            }

            Divider()

            if appState.plans.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    // Wrong when there are plans that could not be read;
                    // the message above covers that.
                    if appState.planLoadError == nil {
                        Text("Nothing is backed up yet.")
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        openWizard()
                    } label: {
                        Label("Set Up a Backup", systemImage: "plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(appState.resticBinaryURL == nil)
                }
            } else {
                // The .window-style MenuBarExtra panel sizes itself to its
                // content with no screen clamp, so an unbounded plan list
                // pushes Add/Login/Quit below the screen edge. Cap the list
                // at ~4 rows and scroll inside it; the measured height keeps
                // short lists hugging their content instead of reserving the
                // full cap.
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(appState.plans) { plan in
                            PlanStatusRow(plan: plan)
                        }
                    }
                    .background(ScrollerSuppressor())
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height
                    } action: { height in
                        plansHeight = height
                    }
                }
                .scrollIndicators(.hidden)
                .frame(height: min(plansHeight, Self.plansMaxHeight))
            }

            Divider()

            Button {
                openWizard()
            } label: {
                Label("Add Backup Plan…", systemImage: "plus")
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(appState.resticBinaryURL == nil)

            Divider()

            // App-level controls share the last section, like a system menu:
            // the toggle and Quit belong together, actions live above.
            HStack {
                Text("Start at Login")
                Spacer()
                Toggle("Start at Login", isOn: $startAtLogin)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(.green)
                    .onChange(of: startAtLogin) { _, newValue in
                        guard newValue != appState.startsAtLogin else { return }
                        appState.setStartsAtLogin(newValue)
                        startAtLogin = appState.startsAtLogin
                    }
                    .onChange(of: appState.startsAtLogin, initial: true) { _, newValue in
                        startAtLogin = newValue
                    }
            }
            .onAppear { appState.refreshStartsAtLogin() }

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                HStack {
                    Text("Quit Keelhaven")
                    Spacer()
                    Text("⌘Q")
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("q", modifiers: .command)
        }
        .padding(16)
        .frame(width: 340)
        // Always full height: offered less, a wrapping message would drop
        // lines instead, and the panel would then fit the shortened text.
        .fixedSize(horizontal: false, vertical: true)
        .background(PanelFitter())
    }

    private var attentionCount: Int {
        appState.plans.filter { plan in
            plan.health(runState: appState.runStates[plan.id] ?? .idle) == .needsAttention
        }.count
    }

    private var attentionSummaryText: String {
        attentionCount == 1
            ? String(localized: "1 backup needs attention")
            : String(localized: "\(attentionCount) backups need attention")
    }

    private func openWizard() {
        openWindow(id: WindowID.wizard)
        // LSUIElement apps don't come forward on their own.
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Keeps the MenuBarExtra panel exactly as tall as its content. In an app
/// built with an SDK older than macOS 26, SwiftUI gets this wrong both ways:
/// the first open comes up too short and cuts off the top and bottom, and
/// when a failure message or a cleanup line goes away the panel keeps the
/// taller size, with an empty band of glass above and below (#105). Releases
/// are built with such an SDK; a local build with Xcode 26 hides the problem.
/// This sits behind the whole panel, so its own height is the content's.
private struct PanelFitter: NSViewRepresentable {
    func makeNSView(context _: Context) -> NSView { FittingView() }

    func updateNSView(_ _: NSView, context _: Context) {
        // Nothing to update: the view follows its own layout.
    }

    private final class FittingView: NSView {
        private var isResizing = false

        override func layout() {
            super.layout()
            guard !isResizing, let window else { return }
            let height = ceil(bounds.height)
            var content = window.contentRect(forFrameRect: window.frame)
            guard height > 0, height != content.height else { return }
            // AppKit's origin is the bottom-left corner. Move it, so the top
            // edge stays against the menu bar.
            content.origin.y = content.maxY - height
            content.size.height = height
            isResizing = true
            window.setFrame(window.frameRect(forContentRect: content), display: true)
            isResizing = false
        }
    }
}

/// `.scrollIndicators(.hidden)` above stops SwiftUI's own indicator, but
/// macOS still flashes the underlying NSScrollView's system scroller on an
/// active scroll gesture in this MenuBarExtra popover — and it can get
/// stuck visible instead of fading (#71 follow-up). Reaching into the real
/// NSScrollView and disabling its scroller is the only fix that sticks.
private struct ScrollerSuppressor: NSViewRepresentable {
    func makeNSView(context _: Context) -> NSView {
        let probe = NSView(frame: .zero)
        DispatchQueue.main.async {
            var view: NSView? = probe
            while let current = view, !(current is NSScrollView) {
                view = current.superview
            }
            (view as? NSScrollView)?.hasVerticalScroller = false
        }
        return probe
    }

    func updateNSView(_ _: NSView, context _: Context) {
        // Nothing to update: the suppressor disables the scroller once, at
        // creation, and SwiftUI has no state to sync back afterwards.
    }
}
