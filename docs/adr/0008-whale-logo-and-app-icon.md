# ADR 0008: A pod of whales as the k10s logo and app icon

- **Status:** Accepted
- **Date:** 2026-11-30
- **Code:** `macos/K10s/icon/` (new: `k10s-mark.svg`, `k10s-icon.svg`, `render.mjs`, `AppIcon.iconset/`), `README.md`
- **Builds on:** ADR 0001 (design rules), ADR 0002 (build pipeline, `build-app.sh`)
- **Werkbank:** proposal #8, revision 2

## Context

K10s.app has no icon. `Info.plist` already names `AppIcon` (`CFBundleIconFile`, `CFBundleIconName`), and `macos/K10s/build-app.sh` runs `iconutil -c icns macos/K10s/icon/AppIcon.iconset` when that folder exists; it does not, so every build prints "building without an icon" and the Dock, Finder, About panel and Sparkle update dialogs show the generic app icon.

The owner wants a logo of a pod of whales, stylised to match the hyad theme, and attached a reference image: four whales swimming in a circle with waves and bubbles, painted with shading in blue-greens on navy. A pod of whales fits the product: k10s shows Kubernetes pods across many clusters at once. The hyad night theme (playbook, Design) asks for flat shapes, starlight `#ece7dd` on sky `#0a0e13`, 1 px neatlines, no gradients, and colour only for state ("light is an event"). Fine detail from the reference (bubbles, wave strokes, belly grooves) disappears at the 16 and 32 px icon sizes.

## Decision

1. **One mark, two files.** `macos/K10s/icon/k10s-mark.svg` is the logo alone on a transparent background, viewBox 0 0 1024 1024. `k10s-icon.svg` is the macOS app icon: the mark centred on a sky `#0a0e13` rounded-square plate of 824 × 824 px at offset 100 px with corner radius 185 px (Apple's icon grid), a 1 px-equivalent neatline `#27323f` (8 px at 1024) inside the plate edge, and no drop shadow or gradient. Both are hand-written SVG with plain paths, no filters, no embedded raster, no text.
2. **What the mark looks like** (question 21: flat hyad line art): three whales swimming clockwise in a loose circle, taking the composition of the reference (the circle, the overlapping bodies, the large-medium-small sizes of a pod with a calf) but drawn as flat starlight `#ece7dd` silhouettes. Overlaps, belly grooves (two or three per whale) and fins are cut out in the plate colour as gaps of at least 24 px at 1024, so they survive down to 32 px. No waves, bubbles, shading or outlines. The one light: the lead whale's eye is a class-A dot `#bdd1ff` with a 14 % halo, the same as the `live` StarGlyph. The whales must not carry anything on their backs and must not be a single side-on whale, to stay clearly apart from Docker's whale.
3. **Small sizes.** At 16 and 32 px the belly grooves are dropped (a `small` variant in the same SVG, as a separate group the render script switches on), leaving three silhouettes and the eye. The builder checks the 16, 32 and 128 px PNGs by eye in the pull request.
4. **Rendered once, committed.** `macos/K10s/icon/render.mjs` (Node, uses the Playwright Chromium that sessions already have; no new dependency in the repo build) renders `k10s-icon.svg` into the ten PNGs of `AppIcon.iconset/` (`icon_16x16.png` through `icon_512x512@2x.png`). The PNGs are committed, so `build-app.sh` and CI stay unchanged and pick the icon up through the existing `iconutil` step. Re-run the script after editing the SVG; the README of the folder says how in two lines.
5. **README** (question 22: app icon and README): `README.md` opens with `k10s-mark.svg` at 96 px above the title.
6. **Review.** The pull request shows the 1024 and 32 px renders inline so the owner judges the mark before merging; changes to the drawing are review comments on that PR, not a new proposal.

Size: 2 tickets (T1 SVGs and render script with the iconset; T2 README and PR renders), about 250 lines of SVG and script, no tests beyond `make app` producing `Contents/Resources/AppIcon.icns` in CI.

## Later, not in this decision

- The mark inside the app (empty new-tab state, Settings, About): worth it once the icon is settled, a small SwiftUI `LogoMark` view.
- A light-mode or tinted variant for macOS 26 icon styles (dark, clear, tinted): worth it if the system's automatic tint of the dark icon looks wrong.
- A wordmark (`k10s` set in the hyad mono beside the mark), a website or social card: when there is a site to put it on.
- An Icon Composer (`.icon`) file: when the minimum macOS moves to 26.

## Consequences

- **Build and release:** none; the existing `iconutil` step finds the folder. The app bundle grows by about 0.5 MB.
- **Security, cost, operations:** none. The render script runs only on a developer's or agent's machine; it makes no network calls.
- **Legal:** the mark is original, drawn from the owner's reference composition. It avoids Docker's whale-with-containers and the Kubernetes helm wheel.

## Open questions for the owner

None. Questions 21 (style) and 22 (where it shows) are answered.
