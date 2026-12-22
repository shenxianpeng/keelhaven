# Releasing

`.github/workflows/release.yml` builds a universal `Keelhaven-<version>.dmg`
and attaches it to a GitHub Release. It triggers on pushing a `vX.Y.Z` tag,
or manually via Actions → Release → Run workflow: with **publish** ticked it
cuts the whole release itself, without it just uploads the DMG as a build
artifact — useful for a dry run.

**No Apple Developer membership is required.** With no signing secrets
configured (the current state), the app is ad-hoc signed and not notarized:
the DMG works on both architectures, but macOS asks the user to allow the
app once on first launch. That walkthrough ships in three places so nobody
has to hunt for it — the release body (written by the workflow), the site
FAQ, and this file. If the [optional secrets below](#optional-upgrade-developer-id--notarization)
are ever added, the same tag push produces a signed, notarized, stapled DMG
with zero workflow changes.

This is separate from `build-app.yml`, which produces ad-hoc-signed
per-architecture zips for `Scripts/install-latest.sh` (personal installs
only, not public distribution — see the README). That workflow is manual and
deliberately does *not* fire on `vX.Y.Z` tags: this one already covers tags,
and two macOS builds per tag would pay the 10× premium twice.

## Cutting a release

Whichever path you take, `MARKETING_VERSION` in `project.yml` must match the
new version on `main` — the one-button path commits that bump for you, the
other two need it landed first. Every release path overrides it from the tag
at build time, so the released DMG is always right — but source builds
(contributors, `make install`) report whatever `project.yml` says, and a
stale value makes them nag themselves to "update" to the version they
already have.

The version's [release notes](#release-notes) must be on `main` too. Without
them every path stops before it builds anything.

### One button, from GitHub (recommended)

Actions → Release → **Run workflow**: enter the version, tick **publish**.
The run bumps `project.yml` on `main` if needed, builds the universal DMG,
creates the `v<version>` tag and the GitHub Release, and bumps the
[Homebrew tap](#homebrew-tap) when its secret is set. Guard rails: publish
runs only from `main`, refuse an existing tag, refuse a malformed version,
refuse missing release notes. Left unticked, a manual run stays the
artifact-only dry run; it shows the notes on the run's summary page and only
warns if there are none.

### From this Mac (no Actions minutes needed)

```bash
make release VERSION=0.2.0
```

`Scripts/release-local.sh` is the manual twin of `release.yml` for when the
Actions quota is exhausted — the same situation `Scripts/deploy-site.sh`
covers for the website. It runs the core tests (the only gate left when PR
CI can't run), builds the universal ad-hoc-signed DMG, tags `v0.2.0` and
pushes the tag, publishes the GitHub Release with the
[release notes](#release-notes), bumps the
[Homebrew tap](#homebrew-tap), then runs `deploy-site.sh` — which mirrors
the DMG plus `latest.json` to `https://keelhaven.app/downloads/` as part of
the site deploy.

While the quota is out, the tag push and the release event each leave a
not-started failed run behind. Harmless, but they can be silenced until
quota returns:

```bash
gh workflow disable release.yml && gh workflow disable website.yml
# later: gh workflow enable release.yml && gh workflow enable website.yml
```

### Via a tag push

```bash
git tag v0.2.0
git push origin v0.2.0
```

If the run stops because the tagged commit has no release notes, delete the
tag (`git push --delete origin v0.2.0`), merge the notes and tag again.

Watch the run under Actions → Release. On success (same for the one-button
path):

1. A GitHub Release for the tag appears with `Keelhaven-0.2.0.dmg` attached
   and the [release notes](#release-notes) in the body.
2. The run then dispatches `website.yml`, which mirrors the DMG to
   `https://keelhaven.app/downloads/`, writes `latest.json` next to it and
   copies the release's `appcast.xml` to the site root.
3. That lights up the rest on its own: `latest.json` points the site's
   download button at the new DMG, and `appcast.xml` makes installed apps
   offer the update ([In-app updates](#in-app-updates-sparkle)).
4. With the `HOMEBREW_TAP_TOKEN` secret configured, the workflow also bumps
   the [Homebrew tap](#homebrew-tap); without it that step is skipped.

Every path ends in the same place, and they can be mixed freely: both the
workflow and `deploy-site.sh` mirror whatever the *newest published release*
is, so a later Actions deploy won't clobber a locally cut release or vice
versa.

## Release notes

Every GitHub Release has the same parts in the same order. Only the first two
are written for each release, in `docs/release-notes/v<version>.md`; nothing
is edited on the release page afterwards.

| Part | Where it comes from |
|---|---|
| **When you update** (optional) | `docs/release-notes/v<version>.md` |
| **Highlights** | the same file |
| **Install** | `Scripts/first-launch-note.md`, left out once builds are notarized |
| **What's Changed** | GitHub's own list of merged pull requests |

Before a release, copy `docs/release-notes/TEMPLATE.md` to
`docs/release-notes/v<version>.md` and merge it to `main`, in the same pull
request as the website copy for that release if there is any.
[`v0.9.9.md`](release-notes/v0.9.9.md) is an example.

- **When you update** is what the reader has to do or know around the update.
  The template carries the one reminder that every ad-hoc signed release
  needs. At most 300 characters; leave the section out when there is nothing
  to say.
- **Highlights** are 1 to 4 changes that someone using the app will notice:
  `- **What changed.** What it means.`, one sentence each, at most 140
  characters. Numbers, limits and smaller changes stay in the pull requests,
  which GitHub's list links to.
- Keep each paragraph and each highlight on one line. A release page shows
  every line break in the source.

`make release-notes VERSION=0.9.9` checks the format and prints the result.
`Scripts/release-notes.sh` does the work for both release paths.

## In-app updates (Sparkle)

Installed apps check `https://keelhaven.app/appcast.xml` once a day
(`Keelhaven/Services/Updater.swift`). Both release paths write that feed
with `Scripts/make-appcast.sh` and attach it to the GitHub Release; both
site deploys copy it to the site root, byte for byte.

**Trust rests on one EdDSA key, not on Apple.** `make-appcast.sh` signs the
DMG and then the feed itself with it, and the app refuses any update or feed
that the public half in `project.yml` (`SUPublicEDKey`) does not verify. A
Developer ID app can move to a new key through a signed update; an ad-hoc
one cannot. **Lose the private key and every installed copy stops getting
updates**: they would have to download a build with a new key by hand.
Keep a copy outside this Mac.

Set it up once, on the Mac you release from:

```bash
make build    # resolves Sparkle, whose tools ship in the package
build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys
```

That stores the private key in the login keychain (where
`release-local.sh` reads it) and prints the public key for `SUPublicEDKey`.
Then hand the same key to the workflow, and keep a copy:

```bash
build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys -x sparkle-private-key
gh secret set SPARKLE_ED_PRIVATE_KEY < sparkle-private-key
# store the file's contents in a password manager, then:
rm sparkle-private-key
```

A publishing run without `SPARKLE_ED_PRIVATE_KEY` fails rather than release
something no app would accept; a dry run just skips the feed.

Every install is asked for, and waits until restic has finished. Releases
are ad-hoc signed, so macOS treats each version as a new app: it takes Full
Disk Access away, and a silent update would leave backups missing files with
nobody the wiser. Ad-hoc signing is also why `project.yml` gives the app
`com.apple.security.cs.disable-library-validation`: the hardened runtime
loads only libraries signed by the app's own team, an ad-hoc build has no
team, and dyld refused `Sparkle.framework` at launch. Developer ID builds
leave the entitlement out on both release paths (`CODE_SIGN_ENTITLEMENTS=`):
signed by our team, the app and Sparkle match. Automatic installs become
worth considering once releases are signed.

The build number is the commit count on both release paths, since Sparkle
compares build numbers (`sparkle:version` against `CFBundleVersion`), not
versions.

## What users see (unsigned builds)

First launch of each downloaded version trips Gatekeeper, because the build
is ad-hoc signed and macOS can't verify it online:

- **macOS 15 (Sequoia):** double-click once, dismiss the warning, then
  System Settings › Privacy & Security → **Open Anyway**. (Sequoia removed
  the right-click shortcut.)
- **macOS 14 (Sonoma):** right-click the app → **Open** → **Open**.
- **Terminal:** `xattr -d com.apple.quarantine /Applications/Keelhaven.app`.

This repeats on every update installed by hand, since each newly downloaded
DMG carries a fresh quarantine flag (in-app updates skip it: the app
downloads them itself, so they carry none) — the one real cost of skipping the
$99/year membership. If that friction ever outweighs the fee, add the
secrets below; nothing else has to change.

## Homebrew tap

[`shenxianpeng/homebrew-tap`](https://github.com/shenxianpeng/homebrew-tap) carries
the cask behind `brew install --cask shenxianpeng/tap/keelhaven`, pointing at the
newest release DMG by version and sha256. `Scripts/update-homebrew-tap.sh`
rewrites those two lines and pushes; it is idempotent, so both release paths
call it freely:

- **`release-local.sh`** runs it with your normal git credentials — nothing
  to configure.
- **`release.yml`** needs a `HOMEBREW_TAP_TOKEN` repo secret: a fine-grained
  PAT with **contents: read and write** on `shenxianpeng/homebrew-tap` only.
  Until the secret exists the workflow skips the step, and the tap catches up
  on the next `release-local.sh` run — or manually:
  `./Scripts/update-homebrew-tap.sh 0.2.0 Keelhaven-0.2.0.dmg`.

Homebrew applies its own quarantine flag on install, so the cask does not
change the first-launch story above — its `caveats` block repeats the
walkthrough. When the repo clears Homebrew's notability bar (roughly 75
stars), the cask can additionally be submitted to the official
`homebrew/homebrew-cask` (dropping the tap prefix from the install command);
the tap keeps working regardless.

## Optional upgrade: Developer ID + notarization

An active [Apple Developer Program](https://developer.apple.com/programs/)
membership ($99/year) buys warning-free first launches: no "Apple could not
verify Keelhaven.app is free of malware", and Full Disk Access that survives
updates. Set up the two credentials below once; both release paths pick them
up on their own.

What a signed release does, on either path:

1. Builds with the Developer ID identity and `--timestamp`, without the
   ad-hoc-only `disable-library-validation` entitlement. `project.yml`'s
   post-build scripts sign the bundled `restic` and Sparkle's helpers
   (`Installer.xpc`, `Downloader.xpc`, `Autoupdate`, `Updater.app`, then the
   framework) with the same identity and the hardened runtime; Apple refuses
   any nested executable that lacks either.
2. `Scripts/notarize.sh` zips the app, submits it, waits for Apple's verdict
   (printing Apple's log if it is not `Accepted`) and staples the ticket.
3. `Scripts/make-dmg.sh` packages it and signs the DMG itself.
4. `Scripts/notarize.sh` again, for the DMG: Gatekeeper checks the disk
   image when it is opened, and it is also the file Sparkle downloads.
5. `Scripts/check-gatekeeper.sh` asks `spctl` what a downloader's Mac will
   ask, and checks every executable carries the app's team. A release that
   would still warn stops here.
6. `Scripts/make-appcast.sh` signs the DMG for Sparkle, after stapling,
   which rewrites the bytes that signature covers.

The release body then leaves out the first-launch note.

### 1. Developer ID Application certificate

Only the Account Holder can create one.

1. Xcode → Settings → Accounts → your team → **Manage Certificates** → **+**
   → **Developer ID Application**. (Or via developer.apple.com → Certificates,
   with a CSR from Keychain Access.)
2. In Keychain Access, find the new certificate under **login**, expand it,
   select **both** the certificate and its private key, right-click →
   **Export 2 items…** → save as a `.p12`, set an export password. Keep the
   `.p12` somewhere safe and offline; it is the only copy of the private key
   outside this Mac.
3. Base64-encode it for GitHub Secrets:
   ```bash
   base64 -i DeveloperIDApplication.p12 | pbcopy
   ```
4. Add repo secrets (Settings → Secrets and variables → Actions):
   - `DEVELOPER_ID_CERT_P12_BASE64` — the base64 output above
   - `DEVELOPER_ID_CERT_PASSWORD` — the export password you set
   - `CI_KEYCHAIN_PASSWORD` — any random string; it only protects a
     throwaway keychain that exists for the length of one job
   - `APPLE_TEAM_ID` — your 10-character Team ID, shown on
     developer.apple.com → Membership details

`release-local.sh` needs nothing more: it finds the identity in the login
keychain and reads the Team ID from its name.

### 2. App Store Connect API key (for notarization)

`notarytool` needs credentials distinct from the signing certificate. An API
key is preferred over an Apple ID + app-specific password: it doesn't expire,
doesn't need 2FA, and can be scoped tightly.

1. [appstoreconnect.apple.com](https://appstoreconnect.apple.com) → Users
   and Access → Integrations → **Team Keys** → **+**. Role: **Developer** is
   enough for notarization.
2. Download the `.p8` **immediately** — App Store Connect only lets you
   download it once.
3. Add repo secrets:
   - `AC_API_KEY_ID` — the Key ID shown next to it
   - `AC_API_ISSUER_ID` — the Issuer ID at the top of the Keys page
   - `AC_API_KEY_P8_BASE64` — `base64 -i AuthKey_XXXXXXXXXX.p8 | pbcopy`
4. For `release-local.sh`, save the same key once as a keychain profile:
   ```bash
   xcrun notarytool store-credentials keelhaven-notary \
     --key AuthKey_XXXXXXXXXX.p8 --key-id XXXXXXXXXX --issuer <Issuer ID>
   ```
   Another name works too, passed as `NOTARY_PROFILE`.

The workflow keys off which secrets exist: `DEVELOPER_ID_CERT_P12_BASE64`
enables Developer ID signing, `AC_API_KEY_ID` enables notarization. Set
both groups together: the workflow stops at once if only one is there, since
a signed but unnotarized app still shows the warning and Apple refuses to
notarize an ad-hoc one. `release-local.sh` likewise stops if it finds the
identity but not the profile; `KEELHAVEN_ADHOC=1` forces an ad-hoc release.

### After the first notarized release

The first-launch walkthrough in the site FAQ (en + zh), the README and
`Scripts/first-launch-note.md` describes unsigned builds; reword it to say
releases from that version on open without a prompt, and that Full Disk
Access survives updates. Take the **When you update** reminder out of
`docs/release-notes/TEMPLATE.md` as well, once an update from one notarized
version to the next no longer asks again.

## Troubleshooting

- **"Import signing certificate" fails** — one of the four cert-related
  secrets above is missing or the `.p12` password doesn't match. (Without
  any of those secrets the step is skipped entirely; it can only fail once
  you've started adding them.)
- **`notarytool submit` fails with "invalid"** — run
  `xcrun notarytool log <submission-id> --key ... --key-id ... --issuer ...`
  (the workflow log prints the submission ID) to see which binary inside the
  bundle failed Apple's checks — almost always a missing hardened-runtime
  entitlement or a nested executable signed without `--timestamp`.
  `Scripts/notarize.sh` prints that log itself when Apple says no.
- **`check-gatekeeper.sh` names a file "signed by team ''"** — a nested
  executable kept another signature. Sign it in a `project.yml` post-build
  script, like restic and Sparkle's helpers.
- **Testing locally without secrets**: `make dmg` still works — it packages
  whatever's in `build/Build/Products/Release/`, which is ad-hoc-signed just
  like an unsigned CI release build. Good enough for checking the DMG
  mechanics (volume name, Applications symlink, layout) end to end.
