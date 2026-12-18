import XCTest
import NIOCore
@testable import PVEViewCore

final class PVEViewTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pveview-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - VVConnection Tests

    func testVVConnectionLoadValidAndDeleteFlags() throws {
        let vvURL = tempDir.appendingPathComponent("test.vv")
        let content = """
        [virt-viewer]
        type=spice
        host=pve.example.local
        tls-port=61000
        proxy=http://10.0.0.1:3128
        password=secret
        title=Win11-VM
        delete-this-file=1
        """
        try content.write(to: vvURL, atomically: true, encoding: .utf8)

        let conn = try VVConnection.load(from: vvURL)
        XCTAssertEqual(conn.title, "Win11-VM")
        XCTAssertEqual(conn.host, "pve.example.local")
        XCTAssertEqual(conn.target, "pve.example.local:61000")
        XCTAssertTrue(conn.shouldDeleteFile)

        let keepURL = tempDir.appendingPathComponent("keep.vv")
        try content.replacingOccurrences(of: "delete-this-file=1", with: "delete-this-file=0")
            .write(to: keepURL, atomically: true, encoding: .utf8)
        let keepConn = try VVConnection.load(from: keepURL)
        XCTAssertFalse(keepConn.shouldDeleteFile)
    }

    func testVVConnectionRejectsInvalidAndOversizedFiles() throws {
        let invalidURL = tempDir.appendingPathComponent("invalid.vv")
        try "[virt-viewer]\ntype=vnc\nhost=127.0.0.1\n".write(to: invalidURL, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try VVConnection.load(from: invalidURL)) { error in
            XCTAssertEqual(error as? VVError, .invalidFile)
        }

        let bigURL = tempDir.appendingPathComponent("big.vv")
        let bigData = Data(repeating: 0x41, count: VVConnection.maxFileSizeBytes + 16)
        try bigData.write(to: bigURL)
        XCTAssertThrowsError(try VVConnection.load(from: bigURL)) { error in
            XCTAssertEqual(error as? VVError, .fileTooLarge)
        }
    }

    // MARK: - WebDAV + Mux Tests

    private func makeMuxFrame(clientID: Int64, data: Data) -> ByteBuffer {
        var buf = ByteBufferAllocator().buffer(capacity: 10 + data.count)
        buf.writeInteger(clientID, endianness: .little, as: Int64.self)
        buf.writeInteger(UInt16(data.count), endianness: .little, as: UInt16.self)
        buf.writeBytes(data)
        return buf
    }

    private func decodeMuxFrames(_ frames: [ByteBuffer]) -> [Int64: (data: Data, closed: Bool)] {
        var combined = ByteBufferAllocator().buffer(capacity: 65536)
        for var f in frames { combined.writeBuffer(&f) }
        var result: [Int64: (Data, Bool)] = [:]
        while combined.readableBytes >= 10 {
            let cid = combined.readInteger(endianness: .little, as: Int64.self)!
            let size = combined.readInteger(endianness: .little, as: UInt16.self)!
            var entry = result[cid] ?? (Data(), false)
            if size == 0 {
                entry.1 = true
            } else {
                let slice = combined.readSlice(length: Int(size))!
                entry.0.append(contentsOf: slice.readableBytesView)
            }
            result[cid] = entry
        }
        XCTAssertEqual(combined.readableBytes, 0)
        return result
    }

    func testWebDAVFullWorkflowAndMuxFraming() throws {
        var config = SharedFolderConfiguration(directoryURL: tempDir, enabled: true, readOnly: false)
        var outbound: [ByteBuffer] = []
        let session = SpiceWebDAVMuxSession(
            configProvider: { config },
            sendFrame: { outbound.append($0) }
        )

        func sendHTTP(_ clientID: Int64, _ raw: Data) -> String {
            outbound.removeAll()
            var frame = makeMuxFrame(clientID: clientID, data: raw)
            session.receiveMuxBytes(&frame)
            let decoded = decodeMuxFrames(outbound)
            return String(data: decoded[clientID]?.data ?? Data(), encoding: .utf8) ?? ""
        }

        // OPTIONS
        let opt = sendHTTP(1, Data("OPTIONS / HTTP/1.1\r\nHost: localhost:9843\r\n\r\n".utf8))
        XCTAssertTrue(opt.contains("HTTP/1.1 200 OK"))
        XCTAssertTrue(opt.contains("DAV: 1, 2"))
        XCTAssertTrue(opt.contains("MS-Author-Via: DAV"))

        // MKCOL nested dirs
        XCTAssertTrue(sendHTTP(1, Data("MKCOL /docs HTTP/1.1\r\nHost: localhost:9843\r\n\r\n".utf8)).contains("201 Created"))
        XCTAssertTrue(sendHTTP(1, Data("MKCOL /docs/sub HTTP/1.1\r\nHost: localhost:9843\r\n\r\n".utf8)).contains("201 Created"))

        // HTML directory listing must append trailing '/' for subdirectories
        let htmlListing = sendHTTP(1, Data("GET /docs HTTP/1.1\r\nHost: localhost:9843\r\n\r\n".utf8))
        XCTAssertTrue(htmlListing.contains("href=\"/docs/sub/\""), "Expected trailing slash on directory link: \(htmlListing)")

        // PUT with Expect: 100-continue
        let body = "Hello PVEView WebDAV 中文测试!"
        let bodyBytes = Data(body.utf8)
        let putResp = sendHTTP(1, Data("PUT /docs/sub/note.txt HTTP/1.1\r\nHost: localhost:9843\r\nExpect: 100-continue\r\nContent-Length: \(bodyBytes.count)\r\n\r\n\(body)".utf8))
        XCTAssertTrue(putResp.contains("100 Continue"))
        XCTAssertTrue(putResp.contains("201 Created"))

        // PROPFIND Depth: infinity must include nested /docs/sub/note.txt
        let pfInf = sendHTTP(1, Data("PROPFIND /docs HTTP/1.1\r\nHost: localhost:9843\r\nDepth: infinity\r\n\r\n".utf8))
        XCTAssertTrue(pfInf.contains("207 Multi-Status"))
        XCTAssertTrue(pfInf.contains("/docs/sub/"))
        XCTAssertTrue(pfInf.contains("/docs/sub/note.txt"))

        // PROPFIND Depth: 1 must NOT include grandchildren
        let pfOne = sendHTTP(1, Data("PROPFIND /docs HTTP/1.1\r\nHost: localhost:9843\r\nDepth: 1\r\n\r\n".utf8))
        XCTAssertTrue(pfOne.contains("/docs/sub/"))
        XCTAssertFalse(pfOne.contains("/docs/sub/note.txt"))

        // Invalid Content-Length must return 400 Bad Request
        let badCL = sendHTTP(9, Data("PUT /docs/bad.txt HTTP/1.1\r\nHost: localhost:9843\r\nContent-Length: -5\r\n\r\n".utf8))
        XCTAssertTrue(badCL.contains("400 Bad Request"))

        // LOCK / PROPPATCH / UNLOCK
        let lockResp = sendHTTP(2, Data("LOCK /docs/sub/note.txt HTTP/1.1\r\nHost: localhost:9843\r\n\r\n".utf8))
        XCTAssertTrue(lockResp.contains("200 OK"))
        let tokenStart = lockResp.range(of: "opaquelocktoken:")!.lowerBound
        let tokenEnd = lockResp[tokenStart...].firstIndex(of: ">")!
        let token = String(lockResp[tokenStart..<tokenEnd])
        XCTAssertTrue(sendHTTP(2, Data("UNLOCK /docs/sub/note.txt HTTP/1.1\r\nHost: localhost:9843\r\nLock-Token: <\(token)>\r\n\r\n".utf8)).contains("204 No Content"))

        // Chunked PUT + multi-frame GET (> 65535 bytes)
        let largePayload = Data(repeating: 0x5A, count: 80_000)
        var chunked = Data("PUT /docs/big.bin HTTP/1.1\r\nHost: localhost:9843\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)
        chunked.append(Data("\(String(40_000, radix: 16))\r\n".utf8))
        chunked.append(Data(repeating: 0x5A, count: 40_000))
        chunked.append(Data("\r\n\(String(40_000, radix: 16))\r\n".utf8))
        chunked.append(Data(repeating: 0x5A, count: 40_000))
        chunked.append(Data("\r\n0\r\n\r\n".utf8))

        outbound.removeAll()
        var pos = 0
        while pos < chunked.count {
            let end = min(pos + 1024, chunked.count)
            var f = makeMuxFrame(clientID: 3, data: chunked[pos..<end])
            session.receiveMuxBytes(&f)
            pos = end
        }
        let chunkedResp = String(data: decodeMuxFrames(outbound)[3]?.data ?? Data(), encoding: .utf8) ?? ""
        XCTAssertTrue(chunkedResp.contains("201 Created"))

        outbound.removeAll()
        var getBig = makeMuxFrame(clientID: 3, data: Data("GET /docs/big.bin HTTP/1.1\r\nHost: localhost:9843\r\n\r\n".utf8))
        session.receiveMuxBytes(&getBig)
        XCTAssertGreaterThanOrEqual(outbound.count, 2)
        let getBigData = decodeMuxFrames(outbound)[3]?.data ?? Data()
        let sep = Data([0x0D, 0x0A, 0x0D, 0x0A])
        let sepRange = getBigData.range(of: sep)!
        XCTAssertEqual(getBigData.subdata(in: sepRange.upperBound..<getBigData.endIndex), largePayload)

        // Range GET + 416
        let rangeResp = sendHTTP(3, Data("GET /docs/sub/note.txt HTTP/1.1\r\nHost: localhost:9843\r\nRange: bytes=0-4\r\n\r\n".utf8))
        XCTAssertTrue(rangeResp.contains("206 Partial Content") && rangeResp.hasSuffix("Hello"))
        let badRange = sendHTTP(3, Data("GET /docs/sub/note.txt HTTP/1.1\r\nHost: localhost:9843\r\nRange: bytes=9999-10000\r\n\r\n".utf8))
        XCTAssertTrue(badRange.contains("416 Range Not Satisfiable"))

        // COPY / MOVE / DELETE / Traversal / Read-Only
        XCTAssertTrue(sendHTTP(1, Data("COPY /docs/sub/note.txt HTTP/1.1\r\nHost: localhost:9843\r\nDestination: /docs/copy.txt\r\n\r\n".utf8)).contains("201 Created"))
        XCTAssertTrue(sendHTTP(1, Data("MOVE /docs/copy.txt HTTP/1.1\r\nHost: localhost:9843\r\nDestination: /docs/moved.txt\r\n\r\n".utf8)).contains("201 Created"))
        XCTAssertTrue(sendHTTP(1, Data("DELETE /docs/moved.txt HTTP/1.1\r\nHost: localhost:9843\r\n\r\n".utf8)).contains("204 No Content"))
        XCTAssertTrue(sendHTTP(1, Data("GET /../../etc/passwd HTTP/1.1\r\nHost: localhost:9843\r\n\r\n".utf8)).contains("403 Forbidden"))

        config.readOnly = true
        XCTAssertTrue(sendHTTP(1, Data("PUT /docs/ro.txt HTTP/1.1\r\nHost: localhost:9843\r\nContent-Length: 1\r\n\r\na".utf8)).contains("403 Forbidden"))
    }

    func testWebDAVAutoDetectsBigEndianMuxHeader() throws {
        let config = SharedFolderConfiguration(directoryURL: tempDir, enabled: true, readOnly: false)
        var outbound: [ByteBuffer] = []
        let session = SpiceWebDAVMuxSession(
            configProvider: { config },
            sendFrame: { outbound.append($0) }
        )

        let req = Data("OPTIONS / HTTP/1.1\r\nHost: localhost:9843\r\n\r\n".utf8)
        var frame = ByteBufferAllocator().buffer(capacity: 10 + req.count)
        frame.writeInteger(Int64(7), endianness: .big, as: Int64.self)
        frame.writeInteger(UInt16(req.count), endianness: .big, as: UInt16.self)
        frame.writeBytes(req)
        session.receiveMuxBytes(&frame)

        XCTAssertFalse(outbound.isEmpty)
        var respBuf = outbound[0]
        let cid = respBuf.readInteger(endianness: .big, as: Int64.self)
        let size = respBuf.readInteger(endianness: .big, as: UInt16.self)
        XCTAssertEqual(cid, 7)
        XCTAssertGreaterThan(size ?? 0, 0)
        let text = respBuf.readString(length: Int(size!)) ?? ""
        XCTAssertTrue(text.contains("HTTP/1.1 200 OK"))
    }
}
