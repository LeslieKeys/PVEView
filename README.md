<div align="center">

# PVEView

### A native SPICE remote desktop client for Proxmox VE

[![Platform](https://img.shields.io/badge/platform-macOS%2013%2B-black?style=flat-square&logo=apple)](https://www.apple.com/macos/)
[![Swift](https://img.shields.io/badge/Swift-6.4%2B-orange?style=flat-square&logo=swift&logoColor=white)](https://swift.org/)
[![License](https://img.shields.io/badge/license-LGPL--2.1%2B-blue?style=flat-square)](LICENSE)
[![Architecture](https://img.shields.io/badge/architecture-Apple%20Silicon%20%7C%20Intel-lightgrey?style=flat-square)](#installation)

[English](README.md) · [简体中文](README_CN.md) · [Releases](https://github.com/LeslieKeys/PVEView/releases) · [Report an issue](https://github.com/LeslieKeys/PVEView/issues)

</div>

---

## ✨ Overview

PVEView opens SPICE `.vv` connection files downloaded from Proxmox VE and connects to the remote desktop in a native macOS window. The app includes the SPICE HTML5 client and a local WebSocket-to-PVE TLS bridge, so no Homebrew packages, browser setup, or separate `virt-viewer` installation is needed.

Open a `.vv` file from Finder, the browser download list, or the app. Once the remote display initializes, PVEView removes that connection file because it contains a short-lived access ticket.

## 🚀 Features

- **Direct `.vv` connections & auto-cleanup** — Open, drag and drop, or set PVEView as the default `.vv` handler. Automatically deletes the `.vv` connection file once the SPICE session authenticates (falling back to Trash and displaying a retry banner if macOS blocks removal).
- **Automatic SPICE Folder Sharing (WebDAV)** — Built-in native RFC 4918 WebDAV server bridged over the SPICE WebDAV channel (`org.spice-space.webdav.0`). Automatically shares your chosen macOS folder (default `~/Public`) with Windows (`spice-webdavd` / Proxmox SPICE Guest Tools) and Linux guests, with live toggle and folder picker in the window toolbar and menu bar.
- **Native clipboard synchronization** — Share plain text in both directions between the macOS pasteboard and the guest clipboard through the SPICE Agent channel. The initial host clipboard is sent when the Agent becomes ready; later host changes and guest updates are synchronized while connected.
- **Verified TLS connection** — Validate the PVE proxy's server certificate using the CA and host identity in the connection file.
- **Desktop integration** — Keyboard and mouse input, audio playback, Retina-aware display, and guest resolution adjustment.
- **Guest file transfer** — Send selected files to a supported guest through the SPICE Agent.
- **DMG installers** — Separate native Apple silicon (`arm64`) and Intel (`x86_64`) builds with a drag-to-Applications installer.

Clipboard, file transfer, and dynamic resolution need a compatible SPICE Agent in the guest. Folder sharing requires enabling **Folder sharing** under Proxmox VE VM **Options → SPICE Enhancements** and running `spice-webdavd` inside the guest (included in Proxmox/SPICE Guest Tools for Windows).

## 📦 Installation

Download the matching disk image from [GitHub Releases](https://github.com/LeslieKeys/PVEView/releases):

| Mac | Installer |
| --- | --- |
| Apple silicon (M1/M2/M3/M4) | `PVEView-1.0.5-macOS-arm64.dmg` |
| Intel | `PVEView-1.0.5-macOS-x86_64.dmg` |

Open the DMG and drag **PVEView** to **Applications**. Launch the app and choose **设为 .vv 默认应用** to associate connection files with PVEView. Then open a current `.vv` file from Proxmox or the browser's download list.

> DMGs built without an Apple Developer ID are ad-hoc signed and not notarized. macOS may show a first-launch security warning.

## ✅ Requirements

- macOS 13 or later.
- A current SPICE `.vv` connection file downloaded from Proxmox VE. Connection tickets expire; download a new file when needed.
- A compatible SPICE Agent in the guest for clipboard synchronization, selected-file transfer, and dynamic display resizing. Windows guests can use current Proxmox/SPICE Guest Tools.

## 🔐 Privacy and security

PVEView reads the credentials and TLS parameters from the `.vv` file selected by the user. Its temporary WebSocket listener binds only to the local loopback interface; upstream traffic is sent through the configured PVE proxy with TLS certificate verification. The `.vv` file is deleted after the remote display has initialized.

Clipboard contents are exchanged between the host pasteboard and the connected guest only while the SPICE session is active. PVEView does not provide a clipboard history or upload clipboard data to a PVEView service. Avoid sharing `.vv` files, which contain short-lived connection credentials.

## 🛠️ Build from source

Install Xcode Command Line Tools and Swift 6.4 or newer, then build and launch:

```sh
git clone https://github.com/LeslieKeys/PVEView.git
cd PVEView
swift build
./scripts/build-app.sh
open dist/PVEView.app
```

Build both architecture-specific DMGs and verify their checksums:

```sh
./scripts/build-release.sh
shasum -a 256 -c dist/SHA256SUMS.txt
```

The release script creates `dist/PVEView-1.0.5-macOS-arm64.dmg`, `dist/PVEView-1.0.5-macOS-x86_64.dmg`, and `dist/SHA256SUMS.txt`. Override the release version with `PVEVIEW_VERSION=1.0.6 ./scripts/build-release.sh`. The script builds pinned Swift dependencies, and creates a local Python `venv` with `ds-store` and `mac-alias` for Finder window layout.

For Developer ID signing and notarization, set `DEVELOPER_ID_APPLICATION` to a Developer ID Application identity and `NOTARY_PROFILE` to a `notarytool` Keychain profile.

## 🤝 Contributing

Issues and pull requests are welcome. Before reporting a connection issue, include the macOS version, Mac architecture, guest operating system, and any non-sensitive error text. **Do not attach `.vv` files, connection tickets, private certificates, or screenshots containing credentials.**

## 📄 License

PVEView's original source code is licensed under [LGPL-2.1-or-later](LICENSE). The bundled spice-html5 client is licensed under LGPL-3.0-or-later; its source and license texts are included in the repository and application. See [third-party notices](THIRD_PARTY_NOTICES.md) for dependency and bundled-tool information.
