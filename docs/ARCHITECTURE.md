# Keelhaven Architecture

## Module boundaries

```
┌─────────────────────────────────────────────────┐
│ Keelhaven (SwiftUI app target)                  │
│  MenuBar/   Wizard/   Services/   Support/      │
│  AppState: single @MainActor @Observable root   │
└───────────────────────┬─────────────────────────┘
                        │ depends on
┌───────────────────────▼─────────────────────────┐
│ KeelhavenCore (SwiftPM package, UI-free)        │
│  Models/       BackupPlan, Destination, Schedule│
│  Restic/       ResticRunner, messages, errors   │
│  Persistence/  PlanStore, RunHistoryStore       │
│  Keychain/     KeychainStoring + impls          │
│  Scheduling/   SchedulePolicy (pure functions)  │
└───────────────────────┬─────────────────────────┘
                        │ spawns
                ┌───────▼───────┐
                │ restic binary │  (user-installed, ≥0.19)
                └───────────────┘
```

Everything that can be tested without a UI lives in `KeelhavenCore`. The app
target holds only SwiftUI views and thin service wrappers around system
frameworks (UserNotifications, ServiceManagement, AppKit panels).

## Data flow: a scheduled backup

1. `SchedulerService` fires every 60s → `AppState.runDuePlans()`.
2. `SchedulePolicy.isDue(plan)` — pure date math; a missed window (Mac asleep)
   makes the plan due immediately. Also checked at launch and on
   `NSWorkspace.didWakeNotification`. A failure that may pass on its own (an
   unplugged drive, a server out of reach, a lock) is retried after 5 minutes,
   then 15, then hourly (`RetryPolicy`), and at once when a drive the plan
   uses is mounted; only the first failure in a row notifies. A plan that has never run anchors on
   `createdAt`: due at once if it was created with "Start the first backup
   now", otherwise at the first scheduled time after creation. That flag is
   persisted on the plan rather than acted on once at creation, because this
   function is the only thing consulted on every tick and at every launch.
3. `AppState` reads secrets from the Keychain (`KeychainAccount` names are
   keyed by plan UUID), builds `RepoCredentials`.
4. `ResticRunner.backupStream(...)` spawns `restic backup --json` with a
   minimal clean environment. Stdout JSON-lines are decoded into
   `BackupProgressEvent`s and streamed back.
5. `AppState` updates `runStates[plan.id]` (menu bar redraws), then writes a
   `BackupRunRecord` via `PlanStore`/`RunHistoryStore` and posts a
   notification.

Backups are serialized: one at a time, app-wide.

A running backup can be stopped from its row. `AppState` keeps the run's
`Task` and cancels it; the stream's termination handler turns that into
SIGINT, restic finishes the file it is on, releases the lock and exits.
The run is recorded as not finished, so the schedule waits for its next
slot rather than starting the same run again on the next tick — a
destination that stops answering (issue #78) used to leave force-quit as
the only exit, and the catch-up at launch then re-entered the same run.

Quitting stops restic the same way. `ResticRunner` lists every process it
starts in `ResticProcesses`; `AppDelegate.applicationShouldTerminate` has
`AppState.prepareToQuit` send them all SIGINT and waits, ten seconds at most,
until they are gone. A restic left running would die at its next line of
output, written to a pipe nobody reads, and leave its lock in the repository.
A run ended this way is not recorded as a failure, so the backup is due again
at the next launch.

A crash, a force quit or a power cut still leaves a lock. `check` and
`forget --prune` need an exclusive one, so when a lock stops either of them,
`ResticRunner` reads the locks in the repository, and if nobody renewed any of
them for thirty minutes it runs `restic unlock` and tries once more. A younger
lock stays, and the check or clean-up is tried again after the next backup.

The thirty minutes are restic's own rule for a stale lock, and the one that
holds on every machine: a running restic renews its lock every five. `unlock`
has a second rule, which Keelhaven does not rely on: the lock names this
machine's hostname and no process here has its id. Two Macs can share a
hostname (`MacBook-Pro.local` on two networks), and then that also describes a
backup under way on the other Mac. With restic 0.19.1, `unlock` removed such a
lock and `forget --prune` went ahead beside the running backup. The Unlock
menu item still runs a plain `restic unlock`, on request.

## Key decisions and their upgrade paths

| Decision (v1) | Why | Upgrade path |
|---|---|---|
| One restic repository per plan | Independent passwords, no lock contention, trivial snapshot mapping | — |
| Secrets via child env (`RESTIC_PASSWORD`) | Never argv (world-visible), never disk | `RESTIC_PASSWORD_COMMAND` helper reading Keychain directly |
| Bundled universal restic (`Contents/MacOS/restic`, vendored + checksum-verified by `Scripts/fetch-restic.sh`, ad-hoc/app-signed at build) | End users must not need Homebrew | Homebrew locations remain as a fallback for builds made without it. The `resticBinaryPath` default overrides the path in debug builds only: any program running as the user can write it, and that restic gets the repository password and the app's Full Disk Access |
| In-app 60s timer + login item, offered in the wizard and ticked for the first plan | No launchd plist lifecycle to manage. The timer only runs while the app does, so without the login item a restart ends the schedule | `SMAppService.agent(plistName:)` launchd agent reusing `SchedulePolicy` |
| App Sandbox OFF (hardened runtime ON) | restic child needs arbitrary folder read, network, ssh | Security-scoped bookmarks + XPC — known App Store blocker, revisit post-v1 |
| JSON files in Application Support | Human-readable, atomic writes, Codable round-trip tested | — |
| A save never deletes plans a load could not read (`PlanStore`) | One unknown value, such as a schedule from a newer version, used to fail the whole list, and the next plan created replaced the file. Now each plan is read on its own, one that fails is written back unchanged, and a file that cannot be read at all is renamed to `plans-unreadable.json` before the first save | — |
| A snapshot is opened with one `restic ls` and held as a tree in memory (`SnapshotTree`) | Opening the repository is the cost, and it is constant: ~2.7 s over SFTP at 60 ms, against under a second more for four times the files (`Scripts/bench-remote-ls.sh`). Listing a folder per click would pay it every time; one listing also makes search local and instant | Per-folder listing, if snapshots ever outgrow memory — hundreds of thousands of entries is still tens of megabytes |
| The restore browser gives the table rows only for folders that are open | SwiftUI's `Table` walks every row it is handed on every change, shown or not: with a 40 000-file snapshot built out in full, opening one folder froze the window for 0.4 s. A closed folder contributes one stand-in child, enough to draw its triangle | A hand-flattened row list, if a single folder with tens of thousands of direct children needs to open smoothly |
| A selective restore passes each path to `--include` escaped (`ResticCommand.literalPattern`) | `--include` is a glob: unescaped, `photo[1].jpg` restored `photo1.jpg` instead and a folder named `[2024] Taxes` restored nothing (restic 0.19.1) | — |
| An SFTP plan can name its key (`SFTPConfig.identityFile`), passed as `-o sftp.args="-i …" "-o" "IdentitiesOnly=yes"` ahead of every command (`Destination.resticOptions`) | restic's default `ssh` command offers only the agent, `~/.ssh/config` and the default key names, so a key with any other name was unreachable without editing ssh config. `IdentitiesOnly` keeps agent keys from using up the server's `MaxAuthTries` first. The value goes through restic's CSV reading and then its shell-style word splitting, which has no escape inside quotes, so a path with a quote, a line break or a trailing backslash is refused in the editor | — |
| A differential restore (several snapshots selected → Restore Changes…) is `restic diff --metadata` between each pair of neighbours, then `restore --include-file` of what was added or changed, into one folder per snapshot with a list of the changes (`DifferentialRestore`) | restic already knows what changed and how to restore a subset; the app only joins the two. Deletions go in the list because no restore can bring them back. `--metadata` because without it a symlink pointed somewhere else is not reported at all; it also reports permission and date changes as `U`, which are restored too, except a folder's own. A step that does not finish, stopped or failed, is renamed `… (incomplete)` with a list that says so, once restic has exited, since restic writes by path and would bring the old name back. The range is narrowed to the newest selected snapshot's host and folders, since diffing two plans sharing a repository would list every file of both | A browsable diff in the window, built on the same `SnapshotChanges` |
| The changed paths go to restic as an include file, escaped for its rules (`RestoreIncludeList`), in batches of 5 000 | A list of changes outgrows a command line. Each line is trimmed and `$`-expanded before it is matched: unescaped, `Icon\r` (every custom folder icon) restored `Icon` and `$HOME.txt` restored nothing (restic 0.19.1). restic checks each entry against each pattern, so one list costs its square: 40 000 paths took 33 s as one list and 16 s as eight | Larger batches if restic's matcher stops being linear in the patterns |
| Retention only ever considers snapshots its own plan made (`forget --prune --tag keelhaven,keelhaven-plan-<id>`, both tags required) | A plan can be connected to a repository that also holds another plan's, another Mac's or the command line's snapshots, and a wider filter applies one plan's policy to all of them. Not `--host`: macOS often calls itself just "Mac", so two Macs can share a name. Snapshots from 0.9.6 and earlier carry only `keelhaven` and are never removed: matching them by host and folder could pick another Mac's | A way to adopt older snapshots, if people ask for the space back |
| A check reads back a random sample of the data, 5 GB from a drive and 1 GB over the network (`check --read-data-subset`) | `restic check` alone only looks at the structure: with a pack's contents damaged it passes, and the restore fails. Reading everything would take hours, and cost egress. A repository smaller than the sample is read in full; in a larger one damage can go unnoticed for a while. After damage is found, the next checks read those packs again (`CheckRunRecord.damagedPacks`), since a new sample could miss them and clear the warning | A sample size per plan, if people ask |
| Retention as three presets (`off`/`year`/`month`), `forget --prune` riding the backup tail weekly | A choice a person can read instead of five keep-count fields; off (never delete) is the default; output isn't parsed — the exit code decides, like `check`. Both need an exclusive lock, so a run stopped by one is due again at the next backup instead of next week, and a locked `check` is not a failed one (issue #105) | Custom keep counts can become a parameterized case alongside the presets |
| In-app updates through Sparkle: a daily check of a signed feed, a row in the panel instead of a window, an install only when the user asks, held while restic runs (`Updater`) | Each release used to mean finding the DMG, dragging it over and allowing it past Gatekeeper again (issue #111). EdDSA signatures on the DMG and the feed stand in for the Apple certificate releases don't have yet. Ad-hoc builds lose Full Disk Access with every version, so an update nobody noticed would quietly break backups; and quitting mid-run would abandon restic. Needs `disable-library-validation` while ad-hoc signed | Automatic installs, and dropping the entitlement, once releases are Developer ID signed |

## restic contract

All parsing is written against **captured fixtures** from restic 0.19.1
(`KeelhavenCore/Tests/KeelhavenCoreTests/Fixtures/`), not documentation.
Verified behavior:

- `backup --json` streams `{"message_type":"status",…}` lines then exactly one
  `summary` line. `current_files` and `seconds_remaining` are sometimes absent.
- Fatal errors write `{"message_type":"exit_error","code":N,"message":…}` to
  stderr. Observed codes: **10** = repository doesn't exist, **12** = wrong
  password (11 = locked, per restic docs). `ResticError.classify` maps these.
- **Exit code 3** is a partial failure rather than a fatal one: at least one
  source item could not be read, and restic **still writes a snapshot** of
  everything it could read (captured in `Fixtures/backup-permission-denied.jsonl`,
  with the stderr half in `…stderr.jsonl`). Which items failed appears only on
  stderr, one `{"message_type":"error",…,"item":…}` line per item *before* the
  closing `exit_error`; `ResticJSON.unreadableItems` collects them and
  `ResticError.someSourcesUnreadable` carries them to the UI. The `summary`
  event still arrives before the failure, which is why a failed run can record
  the id of the incomplete snapshot it left behind. A due check and retention
  pass still follow such a run: one file that can never be read would
  otherwise mean they never happen. Because restic counts an incomplete
  snapshot like any other, retention then spares the plan's
  `FullestSnapshot`, the newest one that has everything the later ones lack.
  `forget` cannot keep a snapshot by id, so that pass asks it for the list
  first (`--dry-run --json`) and removes the rest by id.
- Snapshot entries embed a `summary` object that lacks `total_duration` and
  `snapshot_id` — those fields are optional in `BackupSummary` so one type
  decodes both shapes.

## macOS permissions (TCC)

The likeliest first-run failure is not a restic problem at all. `~/Desktop`,
`~/Documents`, `~/Downloads`, iCloud Drive and the protected corners of
`~/Library` are guarded by TCC — and those are exactly the folders a person
picks for their first plan.

Two places handle it, and they answer *different* questions:

- **Before spawning restic**, `SourceAccess.unreadableExistingPaths` checks the
  plan's source folders so an unreadable one fails the run in a second instead
  of after minutes of work. That is an `access(2)` question: it reliably
  catches a folder whose POSIX mode or ACLs shut the process out. TCC is
  enforced nearer `open(2)`, so a folder the user has not granted access to can
  pass this check and only fail inside restic. A folder that does not exist is
  deliberately *not* reported either: an unplugged drive has a different cause
  and a different fix, and pointing someone at Full Disk Access because their
  backup disk is on a desk would be a lie.
- **After restic exits 3**, the error carries the paths restic named and the
  plan row offers a deep link to the Full Disk Access pane. This is the
  authoritative report, and the reason the pre-flight is allowed to be
  approximate.

Granting Full Disk Access does not reach a process that is already running:
macOS applies it on the next launch (System Settings offers a "Quit & Reopen"
button for exactly this). The error text therefore tells the user to quit and
reopen Keelhaven, not merely to run the backup again — a fix that has to be
applied twice is the failure mode this case exists to remove.

This is also why the app's shape is load-bearing rather than cosmetic: a shell
script cannot ask macOS for this permission, and the usual workaround — giving
it to the terminal that runs the script — opens a far larger door. A signed
app bundle is what appears in that list on its own behalf. Notarisation
(docs/RELEASING.md) is a separate, first-launch trust question rather than a
prerequisite for the grant itself.

When bumping the supported restic version, re-capture fixtures and re-run
`swift test`; the integration test (`ResticRunnerIntegrationTests`) also
exercises the real binary end-to-end when it's installed.

## Not yet built (deliberately)

A diff view in the window, deleting a single snapshot, searching across
snapshots and mounting one (restore is shipped: plan actions → Restore… lists
snapshots, and either restores one whole or opens it to pick files out — always
into a fresh subfolder — or, with several selected, restores only what changed
from each to the next, with the list of changes written beside the files),
custom retention keep counts (preset retention shipped: Edit Plan → Retention),
restic's other native backends (Azure, Google Cloud Storage, Swift, B2 — B2 and
most S3-compatible providers already work through the S3 destination),
rest-server beyond its default mode (`--private-repos`, `--append-only`,
self-signed/custom-CA TLS — public CA-signed HTTPS works), launchd scheduling,
sandboxing.

Agreed but not built yet — both proposed in #99, each waiting on its own PR;
move them out of this section once they land:

- **An rclone destination** (`rclone:remote:path`), for providers nothing
  else reaches, such as Google Drive. It uses an rclone the person installed
  and a remote they already configured: no bundled rclone, no in-app OAuth.
  The storage credentials therefore stay in rclone's own config rather than
  the Keychain, and the wizard has to say so; the backups themselves are
  still encrypted by restic on the Mac. #53 has the trade-off. Needs its own
  rclone discovery (the restic child's environment has no useful `PATH`) and
  a real-backend integration test that needs no cloud credentials.
- **Skipping a plan whose source drive is not mounted**, before restic is
  spawned. Today restic exits 1 when every source is missing, and exits 3
  with a partial snapshot when only some are. restic reports a missing path
  as plain text, not a JSON `error` line, so the plan row then says "Some
  files could not be read", names no file, and offers the Full Disk Access
  button — the wrong fix (see § macOS permissions).

A free-form "extra restic arguments" field is not on the list either — it is
ruled out rather than pending. `--quiet` or `--verbose` would break the
`--json` event stream every progress bar and summary is parsed from,
`--no-lock` would defeat the one-run-at-a-time guard, and `--insecure-tls`
would silently drop certificate checking; none of it can be tested. The
throughput knobs people actually ask for are shipped instead, as typed and
range-checked fields (Edit Plan → Advanced: `--limit-upload`,
`--read-concurrency`, `--pack-size`). Anything beyond those three should be
a named field with its own validation, not an escape hatch.
