---
id: chat-per-platform-metrics
engine: grep
files: ["Chat/*.swift"]
pattern: '#if os\(|userInterfaceIdiom|\b(width|height|maxWidth|maxHeight|minWidth|minHeight): [0-9]|ChatEnd\(height: [0-9]'
source: Loki, 2026-12-10 (the iPhone's bottom gap, bubble width and field height leaked onto the Mac)
---

The shared chat views (`Chat/`) draw the same on the iPhone, the iPad and the Mac, so a size that differs by platform
lives in one place: `ChatMetrics` in `Chat/Platform/ChatMetrics.swift`, which lists the value for each platform.
A shared view reads `ChatMetrics`; it never checks the platform itself and never holds a width, a height or a large
gap of its own that differs by platform.

## Bad

`Color.clear.frame(height: Space.section)` in `Chat/ChatBubble.swift`

## Good

`Color.clear.frame(height: ChatMetrics.end)`, with the iPhone, iPad and Mac values in `ChatMetrics`
