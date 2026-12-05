# License and third-party notices

PVEView's original source code is licensed under LGPL-2.1-or-later. The license text is in `LICENSE`. The combined distribution uses LGPL version 3 to accommodate the embedded spice-html5 client. Its LGPL and GPL version 3 license texts are included below in the referenced source directories.

The build also bundles `LICENSE` and this notice document in the application bundle's `Contents/Resources/`.

## spice-html5

The embedded SPICE protocol client is based on [spice-html5](https://gitlab.freedesktop.org/spice/spice-html5), distributed under LGPL-3.0-or-later. PVEView includes local changes for macOS pasteboard integration, input/display sizing, and guest operation. The upstream license texts are retained at:

- `Vendor/spice-html5/COPYING`
- `Vendor/spice-html5/COPYING.LESSER`
- `Sources/PVEView/Resources/WebClient/COPYING`
- `Sources/PVEView/Resources/WebClient/COPYING.LESSER`

Upstream source: https://gitlab.freedesktop.org/spice/spice-html5

## SwiftNIO and dependencies

The application uses SwiftNIO, SwiftNIO SSL, Swift Collections, Swift Atomics, and Swift System. Their source and license metadata are maintained by their respective authors. `Package.resolved` records the exact versions and source revisions used by a build.

- swift-nio: https://github.com/apple/swift-nio
- swift-nio-ssl: https://github.com/apple/swift-nio-ssl
- swift-collections: https://github.com/apple/swift-collections
- swift-atomics: https://github.com/apple/swift-atomics
- swift-system: https://github.com/apple/swift-system

See each upstream repository for its current license and notice files. Release application bundles copy dependency `LICENSE*` and `NOTICE*` files to `Contents/Resources/ThirdPartyLicenses/` when provided by the dependency checkout.

## DMG layout tooling

The optional installer image layout helper uses Python packages `ds-store` 1.3.1 and `mac-alias` 2.2.2. They are installed into the ignored `.build/dmg-tools` environment at packaging time and are not linked into or included in PVEView. Their respective metadata is available at https://pypi.org/project/ds-store/ and https://pypi.org/project/mac-alias/.
