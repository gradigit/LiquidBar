# Release

This is the release checklist for maintainers. It is intentionally separate
from the local test-app path so official artifacts do not inherit the
`LiquidBar Test` identity.

## Readiness Gate

Before tagging a release candidate:

```sh
git status --short --branch
swift test -c debug
```

For UI, windowing, permissions, or rendering changes, also run the automated UI
suite when the local automation environment is healthy:

```sh
./scripts/run_all_tests.sh
```

If the Xcode UI harness is blocked by local permissions, hardware, or
environment-specific flake, do not treat that alone as product correctness
evidence. Capture a live visual QA pass against the real app instead, using
screenshots or video plus a short checklist covering taskbar rendering,
thumbnail previews, Cmd-Tab switching, preferences, menu bar behavior, and
permission prompts. Keep raw screenshots/videos as release artifacts only when
they are intentionally public-safe.

For performance-sensitive changes, capture a baseline/candidate pair with
`docs/PERFORMANCE.md` and keep only the durable summary in release notes or a
tracked research note. Do not commit raw logs or local benchmark artifacts.

## Build The App Bundle

Build a release-mode app bundle:

```sh
LIQUIDBAR_CODESIGN_IDENTITY=release LIQUIDBAR_CREATE_DMG=1 \
./scripts/build_release_app.sh
```

This writes:

```text
build/release/LiquidBar.app
build/release/LiquidBar-<version>.dmg
build/release/LiquidBar-<version>.zip
```

Attach both to the GitHub release. People download the DMG; the built-in updater
downloads the ZIP, so a release without it can only be installed by hand.

`release` signs with LiquidBar's own self-signed certificate. macOS ties privacy
permissions to it, so **every public build must use it**: an ad-hoc build
(`LIQUIDBAR_CODESIGN_IDENTITY=-`) or another certificate makes users grant every
permission again, and the updater refuses it. The key is in
`~/Library/Keychains/liquidbar-release.keychain-db`, created once with
`scripts/create_release_identity.sh`; its password is in the login keychain as
"LiquidBar release signing". The same password opens the backup,
`~/Library/Application Support/LiquidBar Signing/liquidbar-release.p12`. Keep a
copy of both off this Mac.

Without `LIQUIDBAR_CODESIGN_IDENTITY`, the script uses the first local Apple
Development identity, then falls back to ad-hoc signing. Neither is for public
builds. A Developer ID Application identity would also remove the Gatekeeper
warning, at the cost of one more round of permission prompts and a new
certificate in `UpdateInstaller.releaseRequirement`:

```sh
LIQUIDBAR_RELEASE_VERSION=2.0.0 \
LIQUIDBAR_CODESIGN_IDENTITY="Developer ID Application: Example, Inc. (TEAMID)" \
./scripts/build_release_app.sh
```

## Signing And Notarization

Developer ID signing and notarization are preferred for public distribution, but
they are not required for an initial source-first or unsigned/ad-hoc release.
When they are unavailable, skip notarization and include the unsigned/ad-hoc
caveat in release notes.

One-time setup for a maintainer with an Apple Developer Program membership:

1. Create a **Developer ID Application** certificate (Xcode → Settings →
   Accounts → Manage Certificates → + → Developer ID Application). It lands in
   the login keychain.
2. Create an app-specific password for the Apple ID at appleid.apple.com, then
   store notarization credentials in the keychain. The command prompts for the
   password, so it never appears in shell history:

   ```sh
   xcrun notarytool store-credentials liquidbar-notary \
     --apple-id "<apple-id>" --team-id "<TEAMID>"
   ```

Then one command builds, signs the app, its LiquidScope helper and the DMG,
notarizes the DMG, staples the ticket and checks it with Gatekeeper:

```sh
LIQUIDBAR_RELEASE_VERSION=2.0.0 \
LIQUIDBAR_CODESIGN_IDENTITY="Developer ID Application: Example, Inc. (TEAMID)" \
LIQUIDBAR_NOTARY_PROFILE=liquidbar-notary \
LIQUIDBAR_CREATE_DMG=1 LIQUIDBAR_CREATE_ZIP=0 \
./scripts/build_release_app.sh
```

The certificate's name (a person's legal name or a company's) is shown to
anyone who inspects the signature.

Inspect the signed bundle:

```sh
codesign -dvvv --entitlements - build/release/LiquidBar.app
codesign --verify --strict --verbose=2 build/release/LiquidBar.app
spctl -a -vv --type execute build/release/LiquidBar.app
```

Submit the DMG for notarization with the project Apple Developer account:

```sh
xcrun notarytool submit build/release/LiquidBar-2.0.0.dmg \
  --keychain-profile "<notary-profile>" \
  --wait
```

After notarization succeeds:

```sh
xcrun stapler staple build/release/LiquidBar.app
xcrun stapler staple build/release/LiquidBar-2.0.0.dmg
spctl -a -vv --type execute build/release/LiquidBar.app
hdiutil verify build/release/LiquidBar-2.0.0.dmg
```

When notarization is complete, attach the notarized archive to the GitHub
release and replace any unsigned/ad-hoc artifact.

## Release Notes

Release notes should include:

- supported macOS and Swift versions
- new user-facing features and default hotkeys
- permission explanations for Accessibility, Screen Recording, and Input
  Monitoring
- known limitations or experimental features
- the validation commands that passed
- how the binary is signed and whether it is notarized

Do not publish `LiquidBar Test.app` as an official release artifact.
