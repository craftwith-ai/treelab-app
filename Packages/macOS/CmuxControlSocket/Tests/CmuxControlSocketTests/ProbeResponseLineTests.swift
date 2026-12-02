import Darwin
import Foundation
import Testing

@testable import CmuxControlSocket

/// The Computer Use health check reads a long daemon reply every two seconds;
/// searching the whole reply again at each 4 KiB block made that read cost the
/// square of the reply's length (lot-03 repos-processeur).
@Suite struct ProbeResponseLineTests {
    private static let block = ArraySlice([UInt8](repeating: 0x61, count: 4_096))

    @Test func eachReceivedByteIsSearchedOnce() {
        var line = ProbeResponseLine()
        for _ in 0..<64 {
            #expect(line.append(Self.block) == nil)
        }
        let last = ArraySlice(Array("}\n{\"next\":1}".utf8))

        let firstLine = line.append(last)

        var expected = Data(repeating: 0x61, count: 64 * 4_096)
        expected.append(contentsOf: "}".utf8)
        #expect(firstLine == expected)
        #expect(line.searchedByteCount == 64 * 4_096 + 2)
    }

    @Test func newlineInTheFirstBlockEndsTheLine() {
        var line = ProbeResponseLine()

        #expect(line.append(ArraySlice(Array("PONG\nextra\n".utf8))) == Data("PONG".utf8))
        #expect(line.searchedByteCount == 5)
    }

    @Test func newlineOpeningABlockEndsTheLineBeforeIt() {
        var line = ProbeResponseLine()
        #expect(line.append(ArraySlice(Array("abc".utf8))) == nil)

        #expect(line.append(ArraySlice(Array("\ndef".utf8))) == Data("abc".utf8))
        #expect(line.searchedByteCount == 4)
    }

    @Test func emptyFirstLineIsEmpty() {
        var line = ProbeResponseLine()

        #expect(line.append(ArraySlice(Array("\nlater".utf8))) == Data())
    }

    @Test func replyWithoutNewlineKeepsEveryByte() {
        var line = ProbeResponseLine()
        #expect(line.append(ArraySlice(Array("par".utf8))) == nil)
        #expect(line.append(ArraySlice(Array("tial".utf8))) == nil)

        #expect(line.bytes == Data("partial".utf8))
        #expect(line.searchedByteCount == 7)
    }
}

@Suite struct SocketTransportLongProbeResponseTests {
    @Test func probeCommandReturnsALongFirstLineWhole() throws {
        let path = UnixSocketFixture.makeTempSocketPath()
        let listenerFD = try UnixSocketFixture.bindListeningSocket(at: path)
        defer {
            Darwin.close(listenerFD)
            unlink(path)
        }

        let body = String(repeating: "x", count: 1_048_576)
        let handled = UnixSocketFixture.acceptSingleClient(on: listenerFD) { clientFD in
            var command = [UInt8](repeating: 0, count: 256)
            _ = read(clientFD, &command, command.count)
            // The newline is the last byte: the probe closes once it reads it,
            // so nothing may remain to write (SIGPIPE).
            #expect(SocketTransport().writeAll(Data((body + "\n").utf8), to: clientFD))
        }

        let response = SocketTransport().probeCommand("{\"method\":\"list\"}", at: path, timeout: 2.0)

        #expect(response == body)
        #expect(handled.wait(timeout: .now() + 3.0) == .success)
    }
}
