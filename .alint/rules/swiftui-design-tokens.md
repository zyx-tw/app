---
id: swiftui-design-tokens
engine: grep
files: ["{Remote,Trip,Account,Share,iOS,Widgets}/**/*.swift"]
pattern: 'spacing: [1-9]|\.padding\((\.[a-zA-Z]+, )?-?[1-9]|cornerRadius: [0-9]|concentric\(minimum: [0-9]|glassEffect\(\.regular.*in: \.(circle|rect)'
source: Loki, 2026-11-29 (the remote's "+" and send buttons looked different)
---

The phone's screens take spaces, corners, cards and round buttons from `Design/Design.swift`,
so every service looks the same. Use a `Space` token for a gap or a padding, a `Corner` token for a corner, `glassCard()` for a
floating card, and `RoundButton` or `roundButton(filled:)` for a round icon button.
Add a token there when a new size is needed.

## Bad

`.clipShape(.rect(cornerRadius: 14))`

## Good

`.clipShape(.rect(cornerRadius: Corner.picture))`
