---
id: read-with-next-chunk
engine: grep
files: ["Sources/**/*.swift", "{Chat,Remote,ZyxApp,Share,Account,Trip,TripApp}/**/*.swift"]
pattern: '\.availableData\b'
source: zyx-tw/app#281 and #283, 2026-12-14 (a failed read from kilod quit Kilo.app; kilod and kilo-tui read the same way)
---

`FileHandle.availableData` traps on a failed read (a receive timeout, a reset connection, a closed pipe): on the Mac
it raises an Objective-C exception and on Linux swift-corelibs-foundation calls `fatalError`, and Swift catches
neither, so the whole process ends. Read a socket or a pipe with `nextChunk()` from `Sources/ZyxKit/Read.swift`: it
returns empty at the end of the stream and nil when the read fails, and the caller treats both as the end.

## Bad

`let chunk = handle.availableData`

## Good

`guard let chunk = handle.nextChunk(), !chunk.isEmpty else { break }`
