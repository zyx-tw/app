---
id: mac-still-repeating-effects
engine: grep
files: ["Chat/*.swift", "Sources/Desk/*.swift"]
pattern: 'options: \.repeating\)|repeatForever\('
source: Loki, 2026-12-10 (the Mac app sat at 30% CPU while idle: a working tab's state icon moved for ever in the always-open sidebar)
---

An effect that repeats for ever keeps the window drawing every frame, and on the Mac the sidebar is always open, so
one working tab kept Kilo at 8.5 to 15% CPU and 240 MB while the person only read. A repeating effect in the shared
chat views or in Desk says when it runs (`isActive:`), and on the Mac that is never while idle
(`ChatMetrics.stateIconMoves`).

## Bad

`.symbolEffect(.variableColor.iterative, options: .repeating)`

## Good

`.symbolEffect(.variableColor.iterative, options: .repeating, isActive: ChatMetrics.stateIconMoves)`
