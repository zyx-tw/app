---
id: concentric-corners
engine: grep
files: ["{Chat,Remote,ZyxApp}/**/*.swift", "Sources/Desk/*.swift"]
pattern: 'cornerRadius: [^,)]*[^a-z][+-] |Corner\.[a-zA-Z]+ [+-] [A-Za-z(]'
source: Loki, 2026-12-10 (the composer's corner ran past the send button's; checks sat off their rows)
---

A corner around a control nests with the control's own: the outer radius is the inner radius plus the room
between them, so the two shapes share a centre. Write it with `ChatMetrics.concentric(inner, inset:)`, never as a
sum by hand, so the rule has one place and `LayoutTests` can check it.

## Bad

`.glassEffect(.regular, in: .rect(cornerRadius: send / 2 + 6))`

## Good

`.glassEffect(.regular, in: .rect(cornerRadius: ChatMetrics.concentric(send / 2, inset: ChatMetrics.composerInset)))`
