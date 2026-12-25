# Design

## Idea

**One picture, folded.** The app keeps the same photos in two places, so its mark is a print with a crease down the middle: the left half is a cyanotype, the right half is the photo in its own colours. The left half always means Immich, the right half always means Google Photos.

The mood is a print room: blue ink, mount board, a wax pencil for mistakes and yellow tape for things somebody still has to stick down.

## Signature: the crease

Things that hold both sides dip in the centre, as a folded card does when it stands on a table.

| Where | How |
| --- | --- |
| Pair covers (`Diptych`) | One photo across the fold, blue on the left, natural on the right |
| Main button (`FoldButton`) | Two tones meet at a crease that deepens when pressed |
| Delivery state (`StateGlyph`) | A tiny folded card, each half showing its own side |
| Logo, empty states, phone navigation | The same silhouette |

Use it only where both sides are involved. Everything else is flat with nearly square corners, so the fold stays special.

## Colour

| Token | Light | Dark | Use |
| --- | --- | --- | --- |
| `board` | `#DEE6EA` | `#071726` | Page background |
| `sheet` | `#F9FBFB` | `#0E2740` | Panels, fields |
| `ink` | `#0A2540` | `#E1ECF3` | Text, outlines |
| `inkSoft` | `#43607A` | `#9AB4C7` | Secondary text |
| `rule` | `#B5C4CE` | `#28486A` | Dividers |
| `blue` | `#0F4C81` | `#8DC6EE` | Actions, delivered |
| `rail` | `#0B3558` | `#0A1F34` | Navigation |
| `wax` | `#B5341A` | `#FF9478` | Errors only |
| `tape` | `#F3CF5E` | `#E9C45C` | Waiting for the owner, nothing else |

Text colours reach at least 4.5:1 on `board` and `sheet`; `test/theme_test.dart` checks this.

## Type

- **Sofia Sans Extra Condensed**, ExtraBold: titles and album names. Tall and narrow, like lettering on a print box.
- **Commissioner**, Regular and SemiBold: everything else.
- **Noto Emoji**: album names often contain emoji, and the single-colour cut matches the ink.

All are bundled (SIL Open Font License). They cover Latin, Greek and Cyrillic. Android's own fonts fill in for other scripts.

Sentence case everywhere. No all-caps labels.

## Shape, space, motion

- Corners 2 px, strokes 1.5 px, no shadows. Depth comes only from the fold's shading.
- Spacing steps: 4, 8, 12, 16, 24, 32, 48.
- Icons are drawn in `lib/ui/icons.dart` on a 24 px grid with square ends and mitred corners. Do not mix in another set.
- Motion lasts 120–280 ms and explains a change: the crease deepens, a page slides 12 px. With reduced motion turned on, all durations are zero.

## Code

The theme lives in `app/lib/theme/`. Feature code reads `context.palette`, `context.type`, `Space`, `Shape` and `Motion`; it contains no literal colours, font sizes or radii (`test/theme_test.dart` checks this too). Shared widgets are in `app/lib/ui/`.

`just app::screenshots` renders the main screens, light and dark, at phone and large-screen widths.
