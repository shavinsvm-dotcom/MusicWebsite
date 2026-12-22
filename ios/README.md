# Lilt for iOS

A native SwiftUI music app. No website or web view.

The Xcode project, target, scheme, bundle identifier, app group, URL scheme and
widget kinds remain MOTIF/motif internally so existing installs and shared data
keep working. Lilt is the display name.

## Cloud API

Cloud sync, cloud playback, audio identification and smart playlists use the
small Cloudflare Worker in [`../api`](../api/). It signs requests to
Tigris object storage and exposes only JSON endpoints. The browser music app
that used to live in this repository has been removed; the API serves no pages.

## What it does

- Imports audio files from the iPhone’s Files app.
- Searches the public iTunes catalog and plays 30-second Apple Music previews.
- Keeps a local library, favorites, and playlists in the app’s Documents folder.
- Plays in the background with lock-screen controls.
- Uses a native mini player and now-playing screen.

## Requirements

- A Mac with Xcode for direct device installs
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`
- A free Apple ID for personal-device signing

## Generate the Xcode project

From this folder:

```bash
brew install xcodegen   # once
xcodegen generate
open MOTIF.xcodeproj
```

In Xcode:

1. Select the **MOTIF** target → **Signing & Capabilities**.
2. Choose your Apple ID under **Team**.
3. Change the bundle identifier from `com.example.motif` to something unique.
4. Select your iPhone and press **Run**.

Free Apple ID builds expire after 7 days. Re-run from Xcode to renew.

## Cloud Mac: build an unsigned IPA

```bash
chmod +x build-unsigned-ipa.sh
./build-unsigned-ipa.sh
```

This writes `MOTIF.ipa` and `MOTIF.ipa.sha256`. The script signs the widget
extension first, then the app, with an ad-hoc signature that records the
shared App Group. The signing tool you use next can then see that the app
and its widget want one shared group.

Check the download first:

```bash
shasum -a 256 -c MOTIF.ipa.sha256
```

## Install options and widgets

The Lilt widgets read now-playing and recently played data from a shared App
Group. What works depends on how you sign the IPA:

- **SideStore or AltStore with a free Apple ID:** widgets work. These tools
  register the App Group for your account, rename it with your team id, and
  list it in `ALTAppGroups`. Lilt and its widget find that renamed group at
  run time.
- **Sideloadly with a free Apple ID:** the app works, but widgets do not.
  Sideloadly does not grant App Groups on a free Apple ID.
- **A paid Apple Developer account:** widgets work with any signer that keeps
  the App Group entitlement. Enable App Groups for the app and the widget
  extension and include `group.com.example.motif`.

Settings → Widgets shows the group in use and whether the widgets can read
it.

## No Mac at all: GitHub Actions

The repository includes [`.github/workflows/ios-unsigned.yml`](../.github/workflows/ios-unsigned.yml).
On a public GitHub repository, the standard macOS runner is free.

1. Push the repository to GitHub.
2. Open **Actions → Build unsigned iOS IPA → Run workflow**.
3. Download the `MOTIF-unsigned-ipa` artifact.
4. Unzip it, check `MOTIF.ipa` against `MOTIF.ipa.sha256`, and install
   `MOTIF.ipa` with SideStore or AltStore if you want widgets, or with
   Sideloadly for the app only. See **Install options and widgets** above.

After installation, trust the developer profile on the iPhone:

**Settings → General → VPN & Device Management**

If iOS asks, enable **Settings → Privacy & Security → Developer Mode**, restart,
and confirm.

The free certificate expires after **7 days**; reinstall to renew it.

## Data

The library is stored in the app’s Documents directory. Imported audio is copied
into `Documents/Imported`. Uninstalling the app removes that local data.

The catalog search uses the public iTunes Search API. It requires a network
connection; playback of saved local files does not.
