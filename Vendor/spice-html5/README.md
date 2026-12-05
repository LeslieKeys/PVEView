# Embedded spice-html5 source

This directory contains the upstream spice-html5 JavaScript client, with PVEView-specific changes in `src/main.js`, `src/display.js`, `src/filexfer.js`, `src/resize.js`, and `src/spicemsg.js`.

The application resource copy lives under `Sources/PVEView/Resources/WebClient/`. When changing the vendored client, synchronize files with:

```sh
cp -R Vendor/spice-html5/src/. Sources/PVEView/Resources/WebClient/src/
cp Vendor/spice-html5/spice.css Sources/PVEView/Resources/WebClient/
```

The WebClient `index.html` is PVEView-specific. Keep the upstream LGPL license and copyright notices with both source copies.
