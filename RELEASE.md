# Releasing Keystone

## Passkeys

Only an organization’s Account Holder can [request browser passkey access from Apple](https://developer.apple.com/contact/request/macos-browsers-passkeys/). If Membership details says Individual, contact Apple Developer Support about conversion first (registered company and D-U-N-S number required).

After approval, in Certificates, Identifiers & Profiles enable the browser public-key credential capability on the explicit Mac App ID `com.insacc.keystone`. Generate a **Developer ID** distribution profile for that ID and select the Developer ID Application certificate used to sign Keystone. Download it to `App/Release/Keystone.provisionprofile` or set `KEYSTONE_PASSKEY_PROFILE` to its path. Keep the profile local. Never add the managed entitlement to the base entitlements or helpers.

Packaging validates the App ID, entitlement, distribution type, expiration and signing certificate before embedding the profile. Without a profile the app retains its original entitlements and passkeys stay off. For a scratch app with a copy of the built Info.plist, run `scripts/passkeys.sh <app> <identity> <output>`: without a profile compare the output with `App/Release/Keystone.entitlements`; with another app’s profile expect a wrong App ID and no embedded profile.

Before publishing the first enabled release:

1. Run `NOTARIZE=0 scripts/package.sh` and launch the packaged app with `KEYSTONE_DATA_DIR` set to an empty directory. Confirm it launches.
2. Sign in to Google with a local passkey, then again using the phone QR code.
3. Create and use a passkey on a test site. Cancel once and confirm the site offers another sign-in method.
4. Deny macOS permission on a fresh authorization prompt. Retry and check the alert points to Passkeys Access for Web Browsers in System Settings › Privacy & Security.

For maintainers: publishing needs this project's signing identity, notarization
key and Sparkle key. Contributors never need it; forks see "Shipping your own
build" in [CONTRIBUTING.md](CONTRIBUTING.md).

Follow this for every deployment. `make release` (scripts/release.sh) builds,
notarizes and publishes to [insacc/keystone-releases](https://github.com/insacc/keystone-releases);
installed copies pick the update up through Sparkle.

## Versions and tags

- Every release gets a new version: `MARKETING_VERSION` in `project.yml`
  (`CFBundleShortVersionString`). Bump the patch number by default
  (0.0.2 → 0.0.3); bump minor or major only when asked.
- The build number (`CFBundleVersion`) is the release timestamp, `yyyyMMddHHmm`,
  set by `scripts/package.sh`. Sparkle compares it, so it only goes up.
- Each release is tagged `v<version>-<build>`, e.g. `v0.0.2-202612201030`: the
  GitHub release in keystone-releases and the source commit here carry the same tag.
  `git checkout v0.0.2-202612201030` gives the exact source of that build.

`release.sh` refuses to publish if the tree has uncommitted changes, if HEAD is
not on `origin/main`, or if the version already has a tag (not bumped).

## Steps

1. Start from the latest main, in a worktree (never the main checkout):

   ```sh
   git fetch origin
   git switch -c release/<version> origin/main
   ```

2. Bump `MARKETING_VERSION` in `project.yml` (the `Keystone` target, one place).

3. Run the gate. It must be green; fix main first if it is not (parallel
   merges have broken the build more than once):

   ```sh
   scripts/check.sh
   ```

4. Commit `Release <version>` and push it to main:

   ```sh
   git commit -am "Release <version>"
   git push origin HEAD:main
   ```

5. Publish. It packages, notarizes the app and the DMG, signs the update,
   creates the GitHub release, then tags and pushes the source commit:

   ```sh
   make release
   ```

6. Check:
   - the appcast points at the new DMG:
     `curl -sL https://github.com/insacc/keystone-releases/releases/latest/download/appcast.xml`
   - `git ls-remote --tags origin v<version>-*` shows the tag;
   - the DMG (`dist/Keystone-<version>-<build>.dmg`) launches. Use a scratch
     profile: `KEYSTONE_DATA_DIR=<empty folder> <app>/Contents/MacOS/Keystone`.

## Needs

- App Store Connect API key env vars (`ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_PATH`)
  for notarization, and the Developer ID identity in the login keychain.
- Sparkle's EdDSA key in the login keychain, account `keystone`.
- `gh` signed in with access to insacc/keystone-releases.
- `KEYSTONE_FEEDBACK_PROJECT` set for Release in `project.yml`.

## When it fails

- `eject the mounted Keystone Installer volume first`: an installer DMG is still
  open. Make sure nothing runs from it, then `hdiutil detach "/Volumes/Keystone Installer"`.
- AdblockFFI fails with `can't find crate` for a proc-macro (e.g. `thiserror_impl`):
  run with `CARGO_PROFILE_RELEASE_STRIP=none make release`.
- It stops after creating the GitHub release but before the tag: tag by hand with
  the release's tag, `git tag -a <tag> -m "Keystone <version> (<build>)" && git push origin <tag>`.

## Past releases

Releases before this process were all 0.0.1. Tags were added afterwards for the
ones whose source commit is known (v0.0.1-202612161038 onward); the three
earlier 0.0.1 builds have none.
