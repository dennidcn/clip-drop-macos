<p align="center">
  <img src="assets/icon.png" width="96" height="96" alt="ClipDrop app icon" />
</p>

<h1 align="center">ClipDrop for macOS</h1>

<p align="center">
  Paste or drop a link, get the file. A native Swift macOS menu bar app for saving posts from <strong>X / Twitter</strong>, <strong>Instagram</strong>, <strong>TikTok</strong>, and <strong>YouTube</strong> as video (<strong>MP4</strong>) or audio (<strong>MP3</strong>).
</p>

<p align="center">
  Inspired by <a href="https://github.com/dennidcn/ClipDrop">ClipDrop for Windows</a>, reimagined from the ground up as a native macOS menu bar utility.
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/hero-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="assets/hero-light.png" />
    <img src="assets/hero-light.png" width="620" alt="ClipDrop menu bar popover showing an active download and recent MP4 and MP3 files" />
  </picture>
</p>

## Features

- **Lives in your menu bar:** Quiet monochrome icon with a live circular progress ring while downloading and a brief checkmark on completion.
- **Instant paste or drag-and-drop:**
  - Select **Video (MP4)** or **Audio (MP3)** in the popover (or via right-click on the menu bar icon).
  - Press **⌘V** anywhere in the popover, drag links into the popover, or drop a link directly onto the **menu bar icon**.
  - Save the same post as both MP4 and MP3, or re-download at different qualities (MP4 filenames include resolution like `_1080p` / `_2160p`).
- **macOS-native workflow:**
  - Drag completed files directly out of the popover into Finder, Messages, Slack, AirDrop, or Mail.
  - Press **Space** (or click the eye button) for native **Quick Look** previews.
  - Persistent download history across restarts, Launch at Login (`SMAppService`), configurable global shortcut, and native background notifications.
- **Video quality choice:** **1080p (Compatible H.264)** by default, or **Best (up to 4K)** in Settings. MP3s are saved at V0 quality with embedded title/artist metadata and JPEG cover art.
- **Zero-setup runtime tools:** Checks Homebrew / `PATH` first, otherwise automatically downloads SHA-256 verified macOS builds of **yt-dlp**, **ffmpeg / ffprobe**, and **Deno** into `~/Library/Application Support/ClipDrop/bin`.
- **Hardened & contained:** Enforces `--ignore-config`, per-platform `--use-extractors` allowlists, JSON-escaped metadata parsing, canonical path containment checks, and POSIX process groups so pausing, stopping, or quitting cleanly stops `yt-dlp` and any child `ffmpeg`/`Deno` processes.

## Settings

Configure Launch at Login, a global shortcut, save location, default format, video quality, browser cookies, and automatic updates in native macOS Settings (**⌘,**):

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/settings-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="assets/settings-light.png" />
    <img src="assets/settings-light.png" width="620" alt="ClipDrop Settings window showing general options, download location, video quality, and browser sign-in" />
  </picture>
</p>

## Install

Requires **macOS 14 (Sonoma)** or later (Universal binary for Apple Silicon & Intel).

1. Download `ClipDrop-<version>-universal.dmg` from the [latest release](https://github.com/dennidcn/clip-drop-macos/releases/latest).
2. Drag **ClipDrop** into **Applications** and open it.

> **"ClipDrop cannot be opened because the developer cannot be verified"?**
> Public builds are ad-hoc signed without Apple notarization. Open **System Settings → Privacy & Security** and click **Open Anyway** (or right-click **ClipDrop.app** in Applications and choose **Open** on macOS Sonoma; via Terminal you can remove just the quarantine flag with `xattr -d com.apple.quarantine /Applications/ClipDrop.app`). Future updates delivered via Sparkle are cryptographically verified against ClipDrop's EdDSA release key.

## Supported links

| Site        | Examples |
|-------------|----------|
| X / Twitter | `x.com/<user>/status/<id>`, `twitter.com/...`, `mobile.twitter.com/...`, `fxtwitter` / `vxtwitter` / `fixupx` |
| Instagram   | `/reel/<code>`, `/reels/<code>`, `/p/<code>`, `/tv/<code>` |
| TikTok      | `tiktok.com/@<user>/video/<id>`, `vm.tiktok.com/<code>`, `vt.tiktok.com/<code>`, `tiktok.com/t/<code>` |
| YouTube     | `youtube.com/watch?v=<id>`, `youtu.be/<id>`, `/shorts/<id>`, `/live/<id>`, `m.youtube.com`, `music.youtube.com` |

Playlists, channels, and live streams are intentionally skipped.

## Browser sign-in notes (macOS)

Some Instagram posts require an active browser login. ClipDrop always attempts downloads without cookies first and only falls back to browser cookies if a post requires sign-in. In **Settings → Browser Sign-in**, choose a browser:

- **Firefox (recommended):** Works out of the box with no extra macOS permissions or Keychain prompts.
- **Chrome / Brave / Edge:** macOS will prompt once to allow Keychain access so `yt-dlp` can decrypt browser cookies.
- **Safari:** Requires granting ClipDrop **Full Disk Access** in **System Settings → Privacy & Security → Full Disk Access**. Because open-source builds are ad-hoc signed, avoid granting Full Disk Access unless you specifically need Safari cookies—prefer **Firefox** instead.

Leave this on **None** unless you need it.

## Building from source

Only macOS **Xcode Command Line Tools** (Swift 5.10+ / Swift 6) are required — full Xcode is optional.

```sh
swift test          # Run unit tests
make bundle         # Build native dist/ClipDrop.app
make run            # Build and launch dist/ClipDrop.app
make dmg            # Build Universal (arm64 + x86_64) .app and .dmg
```

### Releasing with Sparkle 2 updates

The release public key (`SUPublicEDKey`) is stored in `Resources/Info.plist.template` (matching the private key in your macOS Keychain generated via `.build/artifacts/sparkle/Sparkle/bin/generate_keys`).

To build and publish a universal release (DMG + EdDSA-signed `appcast.xml`):
```sh
scripts/release.sh --version 0.1.0 --build 1 --publish
```

## License

[MIT](LICENSE). ClipDrop fetches [yt-dlp](https://github.com/yt-dlp/yt-dlp), [ffmpeg](https://ffmpeg.org) (via [martin-riedl.de](https://ffmpeg.martin-riedl.de)), and [Deno](https://deno.com) at runtime rather than bundling them; each retains its own license.
