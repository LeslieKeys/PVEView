# PVEView

PVEView is a native macOS SPICE client for Proxmox VE. It opens Proxmox `.vv` connection files directly, with an embedded SPICE client and a local WebSocket-to-PVE TLS bridge. No Homebrew packages or separate `virt-viewer` installation are required.

> **Status:** Community project. DMGs built without a Developer ID are ad-hoc signed and are not notarized. macOS may warn when opening them. See [Build from source](#build-from-source) to compile it yourself.

## Features

- Open PVE SPICE `.vv` files from Finder, the browser download list, drag and drop, or the app's Open menu.
- Validate the PVE SPICE TLS certificate using the CA and host identity provided in the `.vv` file.
- Remote keyboard and mouse input, audio playback, Retina-aware display sizing, and guest resolution resize requests.
- Text clipboard synchronization and SPICE Agent file transfer when supported by the guest.
- Universal-source builds and separate Apple silicon (`arm64`) and Intel (`x86_64`) installer images.

Clipboard, file transfer, and dynamic guest resolution require a compatible SPICE Agent in the guest. Folder selection sends its files individually; it does not mount a shared folder, and directory structure is flattened.

## Requirements

- macOS 13 or later.
- A Proxmox VE SPICE `.vv` file with a current connection ticket. PVE tickets expire quickly; download a fresh file when connecting.
- Windows guests need current Proxmox/SPICE Guest Tools for clipboard, file transfer, and display resize support.

## Install

When a release is available, download the matching DMG from [GitHub Releases](https://github.com/LeslieKeys/PVEView/releases):

- `PVEView-<version>-macOS-arm64.dmg` for Apple silicon Macs.
- `PVEView-<version>-macOS-x86_64.dmg` for Intel Macs.

Open the DMG and drag **PVEView** onto **Applications**. Launch it once and choose **设为 .vv 默认应用** (Set as default .vv application) if you want `.vv` files to open with PVEView. Then open the downloaded `.vv` from the browser's download list to launch the connection.

## Build from source

Install Xcode Command Line Tools and Swift 6.4 or newer (required by the pinned dependencies), then:

```sh
git clone https://github.com/LeslieKeys/PVEView.git
cd PVEView
swift build
./scripts/build-app.sh
open dist/PVEView.app
```

Build and verify separate architecture-specific DMGs (requires Python 3 with `venv`):

```sh
./scripts/build-release.sh
```

The release script creates `dist/PVEView-1.0-macOS-arm64.dmg`, `dist/PVEView-1.0-macOS-x86_64.dmg`, and `dist/SHA256SUMS.txt`. Set `PVEVIEW_VERSION` to override the version. Builds use only versions pinned in `Package.resolved`.

For Developer ID signing and notarization, set `DEVELOPER_ID_APPLICATION` to a Developer ID Application signing identity. Store notarization credentials in Keychain and set `NOTARY_PROFILE` to the `notarytool` profile name. Ad-hoc signed images are produced when no Developer ID identity is configured.

## Security and privacy

PVEView reads connection details from the selected `.vv` file and binds its temporary WebSocket bridge to the loopback interface. TLS validation uses the CA and server identity in that file. A `.vv` file contains a short-lived secret ticket: do not publish or share it. PVEView removes the opened `.vv` file after the remote display is initialized.

## License

PVEView's original source code is distributed under the GNU Lesser General Public License, version 2.1 or (at your option) any later version (LGPL-2.1-or-later). See [`LICENSE`](LICENSE). The embedded spice-html5 client remains LGPL-3.0-or-later; the combined distribution uses LGPL version 3. SwiftNIO and its dependencies retain their respective upstream licenses. See [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) and the license files in the source tree and release bundle.

## Contributing

Issues and pull requests are welcome. Please do not attach `.vv` files, connection tickets, certificates containing private material, or screenshots that reveal credentials. Include macOS version, Mac architecture, guest OS, and non-sensitive diagnostic messages when reporting a connection issue.
