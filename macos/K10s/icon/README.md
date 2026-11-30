# App icon

`k10s-mark.svg` is the logo, `k10s-icon.svg` the app icon (ADR 0008). After editing `k10s-icon.svg`, run `node macos/K10s/icon/render.mjs` (needs Playwright with Chromium) and commit the regenerated `AppIcon.iconset/`; `build-app.sh` turns it into `AppIcon.icns`.
