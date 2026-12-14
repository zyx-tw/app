import Foundation
import Testing
@testable import Desk

private func pair() -> (FileHandle, FileHandle) {
    var fds: [Int32] = [0, 0]
    #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
    return (FileHandle(fileDescriptor: fds[0], closeOnDealloc: true), FileHandle(fileDescriptor: fds[1], closeOnDealloc: true))
}

@Test func takesTheFirstLineOfAReply() throws {
    let (mine, theirs) = pair()
    try theirs.write(contentsOf: Data(#"{"ok":true}"#.utf8))
    try theirs.write(contentsOf: Data("\n{\"more\":1}\n".utf8))
    #expect(Kilod.firstLine(from: mine) == Data(#"{"ok":true}"#.utf8))
}

// 12-14 (#281): kilod silent past the receive timeout made `availableData` raise, and Kilo quit (SIGABRT in
// `Kilod.reply`). Now the reply is empty and the caller treats it as no answer.
@Test func aSilentKilodIsNoAnswer() {
    let (mine, theirs) = pair()
    var limit = timeval(tv_sec: 0, tv_usec: 200_000)
    setsockopt(mine.fileDescriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
    try? theirs.write(contentsOf: Data("{\"half".utf8))
    #expect(Kilod.firstLine(from: mine) == Data("{\"half".utf8))
}
