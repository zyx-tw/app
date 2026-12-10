---
id: top-corner-is-a-toolbar-item
engine: grep
files: ["{Remote,Trip,Account,Share,iOS,Widgets,ZyxApp,Chat}/**/*.swift"]
pattern: 'toolbar(Visibility)?\(\.hidden, for: \.navigationBar\)|safeAreaBar\(edge: \.top\) \{ *$'
source: Loki, 2026-12-10 (the sidebar button was drawn by hand, larger than the back button on a page)
---

A button in a top corner of the phone is an item of the navigation bar (`ToolbarItem(placement: .topBarLeading)` or
`.topBarTrailing`), the control the system's back button already is: the same glass circle, size and inset on every
screen. Do not hide the navigation bar to draw a corner button by hand, and do not build one in a bar of your own.
To keep a screen bare on top, give it no title and no other items; the bar then holds only its buttons.

## Bad

`.toolbar(.hidden, for: .navigationBar)` and a `RoundButton` in `.safeAreaBar(edge: .top)`

## Good

`.toolbar { ToolbarItem(placement: .topBarLeading) { Button("分頁", systemImage: "sidebar.left") { open() } } }`
