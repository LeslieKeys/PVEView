import Foundation
import NIOCore
import UniformTypeIdentifiers

public struct SharedFolderConfiguration: Equatable {
    public var directoryURL: URL
    public var enabled: Bool
    public var readOnly: Bool

    public init(directoryURL: URL, enabled: Bool, readOnly: Bool) {
        self.directoryURL = directoryURL
        self.enabled = enabled
        self.readOnly = readOnly
    }
}

/// Implements the SPICE WebDAV multiplexing protocol (10-byte little-endian header:
/// int64 client_id + uint16 size + payload) and an RFC 4918 WebDAV HTTP/1.1 server
/// backed by a local macOS folder.
public final class SpiceWebDAVMuxSession {
    public typealias ConfigProvider = () -> SharedFolderConfiguration
    public typealias FrameSender = (ByteBuffer) -> Void

    public static let maxConcurrentClients = 64
    public static let maxInboundMuxBufferBytes = 4 * 1024 * 1024

    private let configProvider: ConfigProvider
    private let sendFrame: FrameSender
    private let allocator: ByteBufferAllocator
    private var inboundBuffer: ByteBuffer
    private var clients: [Int64: WebDAVClientConnection] = [:]
    private let engine = SpiceWebDAVEngine()
    private var wireEndianness: Endianness?

    public init(
        allocator: ByteBufferAllocator = ByteBufferAllocator(),
        configProvider: @escaping ConfigProvider,
        sendFrame: @escaping FrameSender
    ) {
        self.allocator = allocator
        self.configProvider = configProvider
        self.sendFrame = sendFrame
        self.inboundBuffer = allocator.buffer(capacity: 65536)
    }

    public func receiveMuxBytes(_ buffer: inout ByteBuffer) {
        if inboundBuffer.readableBytes + buffer.readableBytes > Self.maxInboundMuxBufferBytes {
            closeAll()
            inboundBuffer.clear(minimumCapacity: 65536)
            return
        }
        inboundBuffer.writeBuffer(&buffer)

        while inboundBuffer.readableBytes >= 10 {
            let readerIndex = inboundBuffer.readerIndex
            if wireEndianness == nil,
               let leSize = inboundBuffer.getInteger(at: readerIndex + 8, endianness: .little, as: UInt16.self),
               let beSize = inboundBuffer.getInteger(at: readerIndex + 8, endianness: .big, as: UInt16.self),
               leSize != beSize {
                let avail = inboundBuffer.readableBytes
                if 10 + Int(leSize) == avail {
                    wireEndianness = .little
                } else if 10 + Int(beSize) == avail {
                    wireEndianness = .big
                } else if leSize > 0 && leSize <= 8192 && beSize > 8192 {
                    wireEndianness = .little
                } else if beSize > 0 && beSize <= 8192 && leSize > 8192 {
                    wireEndianness = .big
                } else {
                    wireEndianness = .little
                }
            }
            let endian = wireEndianness ?? .little
            guard let clientID = inboundBuffer.getInteger(at: readerIndex, endianness: endian, as: Int64.self),
                  let payloadSize = inboundBuffer.getInteger(at: readerIndex + 8, endianness: endian, as: UInt16.self) else {
                break
            }
            let totalNeeded = 10 + Int(payloadSize)
            guard inboundBuffer.readableBytes >= totalNeeded else {
                break
            }

            inboundBuffer.moveReaderIndex(forwardBy: 10)
            if payloadSize == 0 {
                if let existing = clients.removeValue(forKey: clientID) {
                    existing.close()
                }
                continue
            }

            guard let payloadSlice = inboundBuffer.readSlice(length: Int(payloadSize)) else {
                break
            }
            let payloadData = Data(payloadSlice.readableBytesView)
            let client: WebDAVClientConnection
            if let existing = clients[clientID] {
                client = existing
            } else {
                if clients.count >= Self.maxConcurrentClients {
                    sendMuxClose(clientID: clientID)
                    continue
                }
                let created = WebDAVClientConnection(
                    clientID: clientID,
                    configProvider: configProvider,
                    engine: engine,
                    sendBytes: { [weak self] data in
                        self?.sendMuxData(clientID: clientID, data: data)
                    },
                    sendEOF: { [weak self] in
                        self?.clients.removeValue(forKey: clientID)
                        self?.sendMuxClose(clientID: clientID)
                    }
                )
                clients[clientID] = created
                client = created
            }
            client.receive(payloadData)
        }

        if inboundBuffer.readableBytes == 0 {
            inboundBuffer.clear(minimumCapacity: 65536)
        } else if inboundBuffer.readerIndex > 65536 {
            inboundBuffer.discardReadBytes()
        }
    }

    public func closeAll() {
        for (_, client) in clients {
            client.close()
        }
        clients.removeAll()
    }

    private func sendMuxData(clientID: Int64, data: Data) {
        guard !data.isEmpty else { return }
        let endian = wireEndianness ?? .little
        let maxChunk = Int(UInt16.max)
        var offset = 0
        while offset < data.count {
            let end = min(offset + maxChunk, data.count)
            let chunk = data[offset..<end]
            var out = allocator.buffer(capacity: 10 + chunk.count)
            out.writeInteger(clientID, endianness: endian, as: Int64.self)
            out.writeInteger(UInt16(chunk.count), endianness: endian, as: UInt16.self)
            out.writeBytes(chunk)
            sendFrame(out)
            offset = end
        }
    }

    private func sendMuxClose(clientID: Int64) {
        let endian = wireEndianness ?? .little
        var out = allocator.buffer(capacity: 10)
        out.writeInteger(clientID, endianness: endian, as: Int64.self)
        out.writeInteger(UInt16(0), endianness: endian, as: UInt16.self)
        sendFrame(out)
    }
}

// MARK: - Per-client HTTP/1.1 stream parser

private final class WebDAVClientConnection {
    private static let maxHeaderBytes = 65536
    private static let maxXMLBodyBytes: Int64 = 2 * 1024 * 1024
    private static let maxPutBodyBytes: Int64 = 2 * 1024 * 1024 * 1024
    private static let maxChunkSize = 16 * 1024 * 1024

    private enum ParseState {
        case headers
        case fixedBody(request: HTTPRequestHead, remaining: Int64, sink: BodySink)
        case chunkedBody(request: HTTPRequestHead, sink: BodySink, chunkState: ChunkState)
    }

    private enum ChunkState {
        case sizeLine
        case data(remaining: Int)
        case trailingCRLF
        case trailers
    }

    private struct HTTPRequestHead {
        let method: String
        let target: String
        let version: String
        let headers: [String: String]
        let keepAlive: Bool
    }

    private final class BodySink {
        var memoryData = Data()
        var tempFileURL: URL?
        var fileHandle: FileHandle?
        let streamToDisk: Bool
        let maxBytes: Int64
        var totalBytes: Int64 = 0
        var exceededLimit = false
        var writeError: Error?

        init(streamToDisk: Bool, maxBytes: Int64) {
            self.streamToDisk = streamToDisk
            self.maxBytes = maxBytes
            if streamToDisk {
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("pveview-dav-\(UUID().uuidString).tmp")
                FileManager.default.createFile(atPath: url.path, contents: nil)
                self.tempFileURL = url
                self.fileHandle = try? FileHandle(forWritingTo: url)
            }
        }

        func append(_ data: Data) {
            guard !data.isEmpty, writeError == nil, !exceededLimit else { return }
            if totalBytes + Int64(data.count) > maxBytes {
                exceededLimit = true
                return
            }
            totalBytes += Int64(data.count)
            if streamToDisk {
                do {
                    try fileHandle?.write(contentsOf: data)
                } catch {
                    writeError = error
                }
            } else {
                memoryData.append(data)
            }
        }

        func finish() {
            try? fileHandle?.close()
            fileHandle = nil
        }

        func cleanup() {
            finish()
            if let tempFileURL {
                try? FileManager.default.removeItem(at: tempFileURL)
                self.tempFileURL = nil
            }
        }
    }

    private let clientID: Int64
    private let configProvider: SpiceWebDAVMuxSession.ConfigProvider
    private let engine: SpiceWebDAVEngine
    private let sendBytes: (Data) -> Void
    private let sendEOF: () -> Void
    private var buffer = Data()
    private var state: ParseState = .headers
    private var isClosed = false

    init(
        clientID: Int64,
        configProvider: @escaping SpiceWebDAVMuxSession.ConfigProvider,
        engine: SpiceWebDAVEngine,
        sendBytes: @escaping (Data) -> Void,
        sendEOF: @escaping () -> Void
    ) {
        self.clientID = clientID
        self.configProvider = configProvider
        self.engine = engine
        self.sendBytes = sendBytes
        self.sendEOF = sendEOF
    }

    func receive(_ data: Data) {
        guard !isClosed else { return }
        buffer.append(data)
        processBuffer()
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        switch state {
        case .fixedBody(_, _, let sink), .chunkedBody(_, let sink, _):
            sink.cleanup()
        case .headers:
            break
        }
        buffer.removeAll(keepingCapacity: false)
    }

    private func processBuffer() {
        while !isClosed {
            switch state {
            case .headers:
                let delimiter = Data([0x0D, 0x0A, 0x0D, 0x0A]) // \r\n\r\n
                guard let headerRange = buffer.range(of: delimiter) else {
                    if buffer.count > Self.maxHeaderBytes {
                        sendSimpleError(status: 431, reason: "Request Header Fields Too Large", keepAlive: false)
                        terminate()
                    }
                    return
                }

                let headerData = buffer.subdata(in: buffer.startIndex..<headerRange.lowerBound)
                buffer.removeSubrange(buffer.startIndex..<headerRange.upperBound)

                guard let head = parseHeaders(headerData) else {
                    sendSimpleError(status: 400, reason: "Bad Request", keepAlive: false)
                    terminate()
                    return
                }

                let isChunked = head.headers["transfer-encoding"]?.lowercased().contains("chunked") == true
                let streamToDisk = head.method == "PUT"
                let maxBody = streamToDisk ? Self.maxPutBodyBytes : Self.maxXMLBodyBytes

                var contentLength: Int64 = 0
                if let rawCL = head.headers["content-length"] {
                    let trimmed = rawCL.trimmingCharacters(in: .whitespaces)
                    guard !trimmed.isEmpty,
                          trimmed.allSatisfy({ $0.isASCII && $0.isNumber }),
                          let parsed = Int64(trimmed),
                          parsed >= 0 else {
                        sendSimpleError(status: 400, reason: "Bad Request", keepAlive: false)
                        terminate()
                        return
                    }
                    if parsed > maxBody {
                        sendSimpleError(status: 413, reason: "Payload Too Large", keepAlive: false)
                        terminate()
                        return
                    }
                    contentLength = parsed
                }

                if head.headers["expect"]?.lowercased().contains("100-continue") == true {
                    sendBytes(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8))
                }

                if isChunked {
                    state = .chunkedBody(
                        request: head,
                        sink: BodySink(streamToDisk: streamToDisk, maxBytes: maxBody),
                        chunkState: .sizeLine
                    )
                } else if contentLength > 0 {
                    state = .fixedBody(
                        request: head,
                        remaining: contentLength,
                        sink: BodySink(streamToDisk: streamToDisk, maxBytes: maxBody)
                    )
                } else {
                    let emptySink = BodySink(streamToDisk: false, maxBytes: maxBody)
                    dispatch(request: head, sink: emptySink)
                }

            case .fixedBody(let request, let remaining, let sink):
                if buffer.isEmpty { return }
                let take = Int(min(remaining, Int64(buffer.count)))
                let chunk = buffer.prefix(take)
                buffer.removeFirst(take)
                sink.append(Data(chunk))
                let nextRemaining = remaining - Int64(take)
                if nextRemaining == 0 {
                    state = .headers
                    dispatch(request: request, sink: sink)
                } else {
                    state = .fixedBody(request: request, remaining: nextRemaining, sink: sink)
                    return
                }

            case .chunkedBody(let request, let sink, var chunkState):
                var progressed = true
                while progressed && !isClosed {
                    progressed = false
                    switch chunkState {
                    case .sizeLine:
                        let crlf = Data([0x0D, 0x0A])
                        guard let lineRange = buffer.range(of: crlf) else {
                            if buffer.count > 1024 {
                                sink.cleanup()
                                sendSimpleError(status: 400, reason: "Bad Request", keepAlive: false)
                                terminate()
                            }
                            break
                        }
                        let lineData = buffer.subdata(in: buffer.startIndex..<lineRange.lowerBound)
                        buffer.removeSubrange(buffer.startIndex..<lineRange.upperBound)
                        let lineText = String(data: lineData, encoding: .utf8) ?? ""
                        let sizeHex = lineText.split(separator: ";", maxSplits: 1).first?
                            .trimmingCharacters(in: .whitespaces) ?? ""
                        guard !sizeHex.isEmpty,
                              let chunkSize = Int(sizeHex, radix: 16),
                              chunkSize >= 0,
                              chunkSize <= Self.maxChunkSize else {
                            sink.cleanup()
                            sendSimpleError(status: 400, reason: "Bad Request", keepAlive: false)
                            terminate()
                            return
                        }
                        if chunkSize == 0 {
                            chunkState = .trailers
                        } else {
                            chunkState = .data(remaining: chunkSize)
                        }
                        progressed = true

                    case .data(let remaining):
                        guard !buffer.isEmpty else { break }
                        let take = min(remaining, buffer.count)
                        let chunk = buffer.prefix(take)
                        buffer.removeFirst(take)
                        sink.append(Data(chunk))
                        if sink.exceededLimit {
                            sink.cleanup()
                            sendSimpleError(status: 413, reason: "Payload Too Large", keepAlive: false)
                            terminate()
                            return
                        }
                        if take == remaining {
                            chunkState = .trailingCRLF
                        } else {
                            chunkState = .data(remaining: remaining - take)
                        }
                        progressed = true

                    case .trailingCRLF:
                        guard buffer.count >= 2 else { break }
                        let b0 = buffer[buffer.startIndex]
                        let b1 = buffer[buffer.index(after: buffer.startIndex)]
                        guard b0 == 0x0D && b1 == 0x0A else {
                            sink.cleanup()
                            sendSimpleError(status: 400, reason: "Bad Request", keepAlive: false)
                            terminate()
                            return
                        }
                        buffer.removeFirst(2)
                        chunkState = .sizeLine
                        progressed = true

                    case .trailers:
                        let crlf = Data([0x0D, 0x0A])
                        guard let lineRange = buffer.range(of: crlf) else { break }
                        let isEmptyLine = lineRange.lowerBound == buffer.startIndex
                        buffer.removeSubrange(buffer.startIndex..<lineRange.upperBound)
                        if isEmptyLine {
                            state = .headers
                            dispatch(request: request, sink: sink)
                            progressed = false
                            break
                        } else {
                            progressed = true
                        }
                    }
                }
                if case .chunkedBody = state {
                    state = .chunkedBody(request: request, sink: sink, chunkState: chunkState)
                    return
                }
            }
        }
    }

    private func parseHeaders(_ data: Data) -> HTTPRequestHead? {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return nil
        }
        let lines = text.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2 else { return nil }

        let method = String(parts[0]).uppercased()
        let target = String(parts[1])
        let version = parts.count >= 3 ? String(parts[2]) : "HTTP/1.1"

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }

        let connHeader = headers["connection"]?.lowercased()
        let keepAlive: Bool
        if let connHeader {
            keepAlive = !connHeader.contains("close")
        } else {
            keepAlive = version != "HTTP/1.0"
        }

        return HTTPRequestHead(method: method, target: target, version: version, headers: headers, keepAlive: keepAlive)
    }

    private func dispatch(request: HTTPRequestHead, sink: BodySink) {
        sink.finish()
        defer { sink.cleanup() }

        let config = configProvider()
        guard config.enabled else {
            sendSimpleError(status: 503, reason: "Service Unavailable", keepAlive: false)
            terminate()
            return
        }

        if sink.exceededLimit {
            sendSimpleError(status: 413, reason: "Payload Too Large", keepAlive: false)
            terminate()
            return
        }

        if let writeError = sink.writeError {
            sendSimpleError(status: 500, reason: "Internal Server Error", body: writeError.localizedDescription, keepAlive: request.keepAlive)
            if !request.keepAlive { terminate() }
            return
        }

        let webdavRequest = WebDAVRequest(
            method: request.method,
            target: request.target,
            headers: request.headers,
            bodyData: sink.memoryData,
            bodyFileURL: sink.tempFileURL,
            keepAlive: request.keepAlive
        )
        engine.handle(request: webdavRequest, config: config, sendBytes: sendBytes)

        if !request.keepAlive {
            terminate()
        }
    }

    private func sendSimpleError(status: Int, reason: String, body: String = "", keepAlive: Bool) {
        let bodyData = Data(body.utf8)
        let conn = keepAlive ? "keep-alive" : "close"
        let header = "HTTP/1.1 \(status) \(reason)\r\nContent-Length: \(bodyData.count)\r\nConnection: \(conn)\r\n\r\n"
        sendBytes(Data(header.utf8))
        if !bodyData.isEmpty {
            sendBytes(bodyData)
        }
    }

    private func terminate() {
        guard !isClosed else { return }
        close()
        sendEOF()
    }
}

// MARK: - RFC 4918 WebDAV Engine

private struct WebDAVRequest {
    let method: String
    let target: String
    let headers: [String: String]
    let bodyData: Data
    let bodyFileURL: URL?
    let keepAlive: Bool
}

private struct WebDAVLock {
    let token: String
    let path: String
    let ownerXML: String
    let depth: String
    var expiresAt: Date
}

final class SpiceWebDAVEngine {
    private static let maxPropfindEntries = 5000
    private static let maxPropfindDepth = 16

    private let fm = FileManager.default
    private var locksByToken: [String: WebDAVLock] = [:]

    private static let rfc1123Formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return f
    }()

    private static let iso8601Formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    fileprivate func handle(
        request: WebDAVRequest,
        config: SharedFolderConfiguration,
        sendBytes: (Data) -> Void
    ) {
        purgeExpiredLocks()

        let rootURL = config.directoryURL.standardizedFileURL
        guard let resolved = resolvePath(request.target, rootURL: rootURL) else {
            writeResponse(status: 403, reason: "Forbidden", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
            return
        }

        switch request.method {
        case "OPTIONS":
            handleOptions(config: config, keepAlive: request.keepAlive, sendBytes: sendBytes)
        case "PROPFIND":
            handlePropfind(url: resolved.fileURL, relativePath: resolved.relativePath, rootURL: rootURL, request: request, sendBytes: sendBytes)
        case "PROPPATCH":
            handleProppatch(url: resolved.fileURL, relativePath: resolved.relativePath, request: request, config: config, sendBytes: sendBytes)
        case "GET", "HEAD":
            handleGetOrHead(url: resolved.fileURL, relativePath: resolved.relativePath, request: request, sendBytes: sendBytes)
        case "PUT":
            handlePut(url: resolved.fileURL, request: request, config: config, sendBytes: sendBytes)
        case "MKCOL":
            handleMkcol(url: resolved.fileURL, request: request, config: config, sendBytes: sendBytes)
        case "DELETE":
            handleDelete(url: resolved.fileURL, isRoot: resolved.relativePath == "/", request: request, config: config, sendBytes: sendBytes)
        case "MOVE":
            handleMoveOrCopy(sourceURL: resolved.fileURL, isCopy: false, rootURL: rootURL, request: request, config: config, sendBytes: sendBytes)
        case "COPY":
            handleMoveOrCopy(sourceURL: resolved.fileURL, isCopy: true, rootURL: rootURL, request: request, config: config, sendBytes: sendBytes)
        case "LOCK":
            handleLock(url: resolved.fileURL, relativePath: resolved.relativePath, request: request, config: config, sendBytes: sendBytes)
        case "UNLOCK":
            handleUnlock(request: request, config: config, sendBytes: sendBytes)
        default:
            writeResponse(status: 405, reason: "Method Not Allowed", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
        }
    }

    // MARK: - Path Resolution

    private func isInsideResolvedRoot(_ url: URL, resolvedRoot: String) -> Bool {
        let resolved = url.resolvingSymlinksInPath().path
        return resolved == resolvedRoot || resolved.hasPrefix(resolvedRoot == "/" ? "/" : resolvedRoot + "/")
    }

    private func resolvePath(_ rawTarget: String, rootURL: URL) -> (fileURL: URL, relativePath: String)? {
        var pathPart = rawTarget
        if let schemeRange = pathPart.range(of: "://") {
            let afterScheme = pathPart[schemeRange.upperBound...]
            if let slash = afterScheme.firstIndex(of: "/") {
                pathPart = String(afterScheme[slash...])
            } else {
                pathPart = "/"
            }
        }
        if let qIndex = pathPart.firstIndex(of: "?") {
            pathPart = String(pathPart[..<qIndex])
        }
        guard let decoded = pathPart.removingPercentEncoding, !decoded.contains("\0") else {
            return nil
        }

        let components = decoded.split(separator: "/").map(String.init)
        var cleanComponents: [String] = []
        for comp in components {
            if comp == "." || comp.isEmpty { continue }
            if comp == ".." {
                if cleanComponents.isEmpty { return nil }
                cleanComponents.removeLast()
            } else {
                cleanComponents.append(comp)
            }
        }

        var fileURL = rootURL
        for comp in cleanComponents {
            fileURL.appendPathComponent(comp)
        }
        fileURL = fileURL.standardizedFileURL

        let rootPath = rootURL.path
        guard fileURL.path == rootPath || fileURL.path.hasPrefix(rootPath == "/" ? "/" : rootPath + "/") else {
            return nil
        }

        // Prevent symlink escape outside shared root (both target and parent, except root's own parent)
        let resolvedRoot = rootURL.resolvingSymlinksInPath().path
        if fileURL.path != rootPath {
            let parentURL = fileURL.deletingLastPathComponent()
            if fm.fileExists(atPath: parentURL.path), !isInsideResolvedRoot(parentURL, resolvedRoot: resolvedRoot) {
                return nil
            }
        }
        if fm.fileExists(atPath: fileURL.path), !isInsideResolvedRoot(fileURL, resolvedRoot: resolvedRoot) {
            return nil
        }

        let relativePath = cleanComponents.isEmpty ? "/" : "/" + cleanComponents.joined(separator: "/")
        return (fileURL, relativePath)
    }

    // MARK: - Handlers

    private func handleOptions(config: SharedFolderConfiguration, keepAlive: Bool, sendBytes: (Data) -> Void) {
        let allow = config.readOnly
            ? "OPTIONS, GET, HEAD, PROPFIND"
            : "OPTIONS, GET, HEAD, PUT, DELETE, PROPFIND, PROPPATCH, MKCOL, MOVE, COPY, LOCK, UNLOCK"
        let headers: [String: String] = [
            "DAV": "1, 2",
            "MS-Author-Via": "DAV",
            "Allow": allow,
            "Accept-Ranges": "bytes"
        ]
        writeResponse(status: 200, reason: "OK", headers: headers, body: Data(), keepAlive: keepAlive, sendBytes: sendBytes)
    }

    private func handlePropfind(url: URL, relativePath: String, rootURL: URL, request: WebDAVRequest, sendBytes: (Data) -> Void) {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
            writeResponse(status: 404, reason: "Not Found", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
            return
        }

        let depthHeader = (request.headers["depth"] ?? "1").lowercased().trimmingCharacters(in: .whitespaces)
        let maxDepth: Int
        switch depthHeader {
        case "0": maxDepth = 0
        case "1": maxDepth = 1
        case "infinity": maxDepth = Self.maxPropfindDepth
        default: maxDepth = 1
        }

        let resolvedRoot = rootURL.resolvingSymlinksInPath().path
        var entries: [(URL, String, Bool)] = [(url, relativePath, isDir.boolValue)]
        var queue: [(URL, String, Int)] = isDir.boolValue && maxDepth > 0 ? [(url, relativePath, 0)] : []
        var visitedDirs: Set<String> = [url.resolvingSymlinksInPath().path]

        while !queue.isEmpty && entries.count < Self.maxPropfindEntries {
            let (dirURL, dirRel, depth) = queue.removeFirst()
            guard depth < maxDepth else { continue }
            guard let children = try? fm.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey],
                options: []
            ) else { continue }

            for child in children {
                guard entries.count < Self.maxPropfindEntries else { break }
                let name = child.lastPathComponent
                if name == ".DS_Store" { continue }
                guard isInsideResolvedRoot(child, resolvedRoot: resolvedRoot) else { continue }
                var childIsDir: ObjCBool = false
                guard fm.fileExists(atPath: child.path, isDirectory: &childIsDir) else { continue }
                let childRel = dirRel == "/" ? "/\(name)" : "\(dirRel)/\(name)"
                entries.append((child, childRel, childIsDir.boolValue))
                if childIsDir.boolValue && depth + 1 < maxDepth {
                    let canonical = child.resolvingSymlinksInPath().path
                    if visitedDirs.insert(canonical).inserted {
                        queue.append((child, childRel, depth + 1))
                    }
                }
            }
        }

        var xml = "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n"
        xml += "<D:multistatus xmlns:D=\"DAV:\" xmlns:Z=\"urn:schemas-microsoft-com:\">\n"
        for (itemURL, itemRel, itemIsDir) in entries {
            xml += propfindResponseXML(url: itemURL, relativePath: itemRel, isDirectory: itemIsDir)
        }
        xml += "</D:multistatus>\n"

        let body = Data(xml.utf8)
        writeResponse(
            status: 207,
            reason: "Multi-Status",
            headers: ["Content-Type": "application/xml; charset=\"utf-8\""],
            body: body,
            keepAlive: request.keepAlive,
            sendBytes: sendBytes
        )
    }

    private func propfindResponseXML(url: URL, relativePath: String, isDirectory: Bool) -> String {
        let attrs = (try? fm.attributesOfItem(atPath: url.path)) ?? [:]
        let modDate = (attrs[.modificationDate] as? Date) ?? Date()
        let createDate = (attrs[.creationDate] as? Date) ?? modDate
        let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let href = encodeHref(relativePath, isDirectory: isDirectory)
        let displayName = relativePath == "/" ? "" : xmlEscape(url.lastPathComponent)
        let lastModified = Self.rfc1123Formatter.string(from: modDate)
        let creationISO = Self.iso8601Formatter.string(from: createDate)
        let etag = makeETag(size: fileSize, modDate: modDate)
        let winAttrs = isDirectory ? "00000010" : "00000020"

        var xml = "  <D:response>\n"
        xml += "    <D:href>\(href)</D:href>\n"
        xml += "    <D:propstat>\n"
        xml += "      <D:prop>\n"
        xml += "        <D:displayname>\(displayName)</D:displayname>\n"
        if isDirectory {
            xml += "        <D:resourcetype><D:collection/></D:resourcetype>\n"
        } else {
            xml += "        <D:resourcetype/>\n"
            xml += "        <D:getcontentlength>\(fileSize)</D:getcontentlength>\n"
            xml += "        <D:getcontenttype>\(xmlEscape(mimeType(for: url)))</D:getcontenttype>\n"
        }
        xml += "        <D:getlastmodified>\(lastModified)</D:getlastmodified>\n"
        xml += "        <D:creationdate>\(creationISO)</D:creationdate>\n"
        xml += "        <D:getetag>\(xmlEscape(etag))</D:getetag>\n"
        xml += "        <Z:Win32CreationTime>\(lastModified)</Z:Win32CreationTime>\n"
        xml += "        <Z:Win32LastAccessTime>\(lastModified)</Z:Win32LastAccessTime>\n"
        xml += "        <Z:Win32LastModifiedTime>\(lastModified)</Z:Win32LastModifiedTime>\n"
        xml += "        <Z:Win32FileAttributes>\(winAttrs)</Z:Win32FileAttributes>\n"
        xml += "        <D:supportedlock><D:lockentry><D:lockscope><D:exclusive/></D:lockscope><D:locktype><D:write/></D:locktype></D:lockentry></D:supportedlock>\n"
        xml += "        <D:lockdiscovery>\(lockDiscoveryXML(forPath: relativePath))</D:lockdiscovery>\n"
        xml += "      </D:prop>\n"
        xml += "      <D:status>HTTP/1.1 200 OK</D:status>\n"
        xml += "    </D:propstat>\n"
        xml += "  </D:response>\n"
        return xml
    }

    private func handleProppatch(url: URL, relativePath: String, request: WebDAVRequest, config: SharedFolderConfiguration, sendBytes: (Data) -> Void) {
        guard !config.readOnly else {
            writeResponse(status: 403, reason: "Forbidden", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
            return
        }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
            writeResponse(status: 404, reason: "Not Found", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
            return
        }

        if let bodyText = String(data: request.bodyData, encoding: .utf8),
           let modText = extractXMLTagValue(named: "Win32LastModifiedTime", from: bodyText),
           let parsedDate = Self.rfc1123Formatter.date(from: modText) {
            try? fm.setAttributes([.modificationDate: parsedDate], ofItemAtPath: url.path)
        }

        let href = encodeHref(relativePath, isDirectory: isDir.boolValue)
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <D:multistatus xmlns:D="DAV:" xmlns:Z="urn:schemas-microsoft-com:">
          <D:response>
            <D:href>\(href)</D:href>
            <D:propstat>
              <D:prop>
                <Z:Win32CreationTime/>
                <Z:Win32LastAccessTime/>
                <Z:Win32LastModifiedTime/>
                <Z:Win32FileAttributes/>
              </D:prop>
              <D:status>HTTP/1.1 200 OK</D:status>
            </D:propstat>
          </D:response>
        </D:multistatus>
        """
        writeResponse(
            status: 207,
            reason: "Multi-Status",
            headers: ["Content-Type": "application/xml; charset=\"utf-8\""],
            body: Data(xml.utf8),
            keepAlive: request.keepAlive,
            sendBytes: sendBytes
        )
    }

    private func handleGetOrHead(url: URL, relativePath: String, request: WebDAVRequest, sendBytes: (Data) -> Void) {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
            writeResponse(status: 404, reason: "Not Found", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
            return
        }

        if isDir.boolValue {
            let children = (try? fm.contentsOfDirectory(atPath: url.path).filter { $0 != ".DS_Store" }.sorted()) ?? []
            var html = "<!doctype html><html><head><meta charset=\"utf-8\"><title>\(xmlEscape(relativePath))</title></head><body><h1>\(xmlEscape(relativePath))</h1><ul>"
            for name in children {
                let childURL = url.appendingPathComponent(name)
                var childIsDir: ObjCBool = false
                let exists = fm.fileExists(atPath: childURL.path, isDirectory: &childIsDir)
                guard exists else { continue }
                let childRel = relativePath == "/" ? "/\(name)" : "\(relativePath)/\(name)"
                let label = childIsDir.boolValue ? "\(name)/" : name
                html += "<li><a href=\"\(encodeHref(childRel, isDirectory: childIsDir.boolValue))\">\(xmlEscape(label))</a></li>"
            }
            html += "</ul></body></html>"
            let data = Data(html.utf8)
            if request.method == "HEAD" {
                writeHeadOnly(status: 200, reason: "OK", headers: ["Content-Type": "text/html; charset=utf-8", "Content-Length": "\(data.count)"], keepAlive: request.keepAlive, sendBytes: sendBytes)
            } else {
                writeResponse(status: 200, reason: "OK", headers: ["Content-Type": "text/html; charset=utf-8"], body: data, keepAlive: request.keepAlive, sendBytes: sendBytes)
            }
            return
        }

        let attrs = (try? fm.attributesOfItem(atPath: url.path)) ?? [:]
        let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let modDate = (attrs[.modificationDate] as? Date) ?? Date()
        let etag = makeETag(size: fileSize, modDate: modDate)

        var startOffset: Int64 = 0
        var endOffset: Int64 = max(0, fileSize - 1)
        var isPartial = false

        if let rangeHeader = request.headers["range"], rangeHeader.lowercased().hasPrefix("bytes="), fileSize > 0 {
            let spec = rangeHeader.dropFirst(6).split(separator: ",").first.map(String.init) ?? ""
            let bounds = spec.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            if bounds.count == 2 {
                if bounds[0].isEmpty, let suffix = Int64(bounds[1]), suffix > 0 {
                    startOffset = max(0, fileSize - suffix)
                    endOffset = fileSize - 1
                    isPartial = true
                } else if let s = Int64(bounds[0]) {
                    let e = bounds[1].isEmpty ? (fileSize - 1) : (Int64(bounds[1]) ?? (fileSize - 1))
                    if s >= 0 && s < fileSize && e >= s {
                        startOffset = s
                        endOffset = min(e, fileSize - 1)
                        isPartial = true
                    } else {
                        writeResponse(
                            status: 416,
                            reason: "Range Not Satisfiable",
                            headers: ["Content-Range": "bytes */\(fileSize)"],
                            body: Data(),
                            keepAlive: request.keepAlive,
                            sendBytes: sendBytes
                        )
                        return
                    }
                }
            }
        }

        let contentLength: Int64 = fileSize == 0 ? 0 : (endOffset - startOffset + 1)

        var readHandle: FileHandle?
        if request.method == "GET" && contentLength > 0 {
            guard let handle = try? FileHandle(forReadingFrom: url) else {
                writeResponse(status: 403, reason: "Forbidden", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
                return
            }
            if startOffset > 0 {
                do {
                    try handle.seek(toOffset: UInt64(startOffset))
                } catch {
                    try? handle.close()
                    writeResponse(status: 500, reason: "Internal Server Error", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
                    return
                }
            }
            readHandle = handle
        }
        defer { try? readHandle?.close() }

        var headers: [String: String] = [
            "Content-Type": mimeType(for: url),
            "Content-Length": "\(contentLength)",
            "Accept-Ranges": "bytes",
            "ETag": etag,
            "Last-Modified": Self.rfc1123Formatter.string(from: modDate)
        ]
        if isPartial {
            headers["Content-Range"] = "bytes \(startOffset)-\(endOffset)/\(fileSize)"
        }

        let status = isPartial ? 206 : 200
        let reason = isPartial ? "Partial Content" : "OK"
        writeHeadOnly(status: status, reason: reason, headers: headers, keepAlive: request.keepAlive, sendBytes: sendBytes)

        guard let handle = readHandle else { return }
        var remaining = contentLength
        let chunkSize = 65536
        while remaining > 0 {
            let toRead = Int(min(Int64(chunkSize), remaining))
            guard let chunk = try? handle.read(upToCount: toRead), !chunk.isEmpty else {
                // File shrank concurrently; pad remaining bytes with zeros to keep HTTP framing valid
                let pad = Data(repeating: 0, count: toRead)
                sendBytes(pad)
                remaining -= Int64(pad.count)
                continue
            }
            sendBytes(chunk)
            remaining -= Int64(chunk.count)
        }
    }

    private func handlePut(url: URL, request: WebDAVRequest, config: SharedFolderConfiguration, sendBytes: (Data) -> Void) {
        guard !config.readOnly else {
            writeResponse(status: 403, reason: "Forbidden", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
            return
        }

        let parent = url.deletingLastPathComponent()
        var parentIsDir: ObjCBool = false
        guard fm.fileExists(atPath: parent.path, isDirectory: &parentIsDir), parentIsDir.boolValue else {
            writeResponse(status: 409, reason: "Conflict", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
            return
        }

        var existingIsDir: ObjCBool = false
        let existed = fm.fileExists(atPath: url.path, isDirectory: &existingIsDir)
        if existed && existingIsDir.boolValue {
            writeResponse(status: 405, reason: "Method Not Allowed", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
            return
        }

        do {
            if let tempURL = request.bodyFileURL {
                if existed {
                    _ = try fm.replaceItemAt(url, withItemAt: tempURL)
                } else {
                    try fm.moveItem(at: tempURL, to: url)
                }
            } else {
                try request.bodyData.write(to: url, options: .atomic)
            }
            let attrs = (try? fm.attributesOfItem(atPath: url.path)) ?? [:]
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            let modDate = (attrs[.modificationDate] as? Date) ?? Date()
            let headers = ["ETag": makeETag(size: size, modDate: modDate)]
            if existed {
                writeResponse(status: 204, reason: "No Content", headers: headers, body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
            } else {
                writeResponse(status: 201, reason: "Created", headers: headers, body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
            }
        } catch {
            writeResponse(status: 500, reason: "Internal Server Error", headers: [:], body: Data(error.localizedDescription.utf8), keepAlive: request.keepAlive, sendBytes: sendBytes)
        }
    }

    private func handleMkcol(url: URL, request: WebDAVRequest, config: SharedFolderConfiguration, sendBytes: (Data) -> Void) {
        guard !config.readOnly else {
            writeResponse(status: 403, reason: "Forbidden", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
            return
        }
        if fm.fileExists(atPath: url.path) {
            writeResponse(status: 405, reason: "Method Not Allowed", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
            return
        }
        let parent = url.deletingLastPathComponent()
        var parentIsDir: ObjCBool = false
        guard fm.fileExists(atPath: parent.path, isDirectory: &parentIsDir), parentIsDir.boolValue else {
            writeResponse(status: 409, reason: "Conflict", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
            return
        }
        do {
            try fm.createDirectory(at: url, withIntermediateDirectories: false)
            writeResponse(status: 201, reason: "Created", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
        } catch {
            writeResponse(status: 500, reason: "Internal Server Error", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
        }
    }

    private func handleDelete(url: URL, isRoot: Bool, request: WebDAVRequest, config: SharedFolderConfiguration, sendBytes: (Data) -> Void) {
        guard !config.readOnly, !isRoot else {
            writeResponse(status: 403, reason: "Forbidden", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
            return
        }
        guard fm.fileExists(atPath: url.path) else {
            writeResponse(status: 404, reason: "Not Found", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
            return
        }
        do {
            try fm.removeItem(at: url)
            writeResponse(status: 204, reason: "No Content", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
        } catch {
            writeResponse(status: 500, reason: "Internal Server Error", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
        }
    }

    private func handleMoveOrCopy(
        sourceURL: URL,
        isCopy: Bool,
        rootURL: URL,
        request: WebDAVRequest,
        config: SharedFolderConfiguration,
        sendBytes: (Data) -> Void
    ) {
        guard !config.readOnly else {
            writeResponse(status: 403, reason: "Forbidden", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
            return
        }
        guard fm.fileExists(atPath: sourceURL.path) else {
            writeResponse(status: 404, reason: "Not Found", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
            return
        }
        guard let destHeader = request.headers["destination"],
              let dest = resolvePath(destHeader, rootURL: rootURL) else {
            writeResponse(status: 400, reason: "Bad Request", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
            return
        }
        if dest.fileURL.path == sourceURL.path {
            writeResponse(status: 403, reason: "Forbidden", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
            return
        }

        let parent = dest.fileURL.deletingLastPathComponent()
        var parentIsDir: ObjCBool = false
        guard fm.fileExists(atPath: parent.path, isDirectory: &parentIsDir), parentIsDir.boolValue else {
            writeResponse(status: 409, reason: "Conflict", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
            return
        }

        let overwrite = (request.headers["overwrite"] ?? "T").uppercased() != "F"
        let destExisted = fm.fileExists(atPath: dest.fileURL.path)
        if destExisted && !overwrite {
            writeResponse(status: 412, reason: "Precondition Failed", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
            return
        }

        do {
            if destExisted {
                try fm.removeItem(at: dest.fileURL)
            }
            if isCopy {
                try fm.copyItem(at: sourceURL, to: dest.fileURL)
            } else {
                try fm.moveItem(at: sourceURL, to: dest.fileURL)
            }
            if destExisted {
                writeResponse(status: 204, reason: "No Content", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
            } else {
                writeResponse(status: 201, reason: "Created", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
            }
        } catch {
            writeResponse(status: 500, reason: "Internal Server Error", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
        }
    }

    private func handleLock(url: URL, relativePath: String, request: WebDAVRequest, config: SharedFolderConfiguration, sendBytes: (Data) -> Void) {
        guard !config.readOnly else {
            writeResponse(status: 403, reason: "Forbidden", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
            return
        }

        if let ifHeader = request.headers["if"],
           let existingToken = extractLockToken(from: ifHeader),
           var existing = locksByToken[existingToken] {
            existing.expiresAt = Date().addingTimeInterval(3600)
            locksByToken[existingToken] = existing
            sendLockResponse(lock: existing, status: 200, reason: "OK", keepAlive: request.keepAlive, sendBytes: sendBytes)
            return
        }

        var createdEmpty = false
        if !fm.fileExists(atPath: url.path) {
            let parent = url.deletingLastPathComponent()
            var parentIsDir: ObjCBool = false
            guard fm.fileExists(atPath: parent.path, isDirectory: &parentIsDir), parentIsDir.boolValue else {
                writeResponse(status: 409, reason: "Conflict", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
                return
            }
            fm.createFile(atPath: url.path, contents: Data())
            createdEmpty = true
        }

        let token = "opaquelocktoken:\(UUID().uuidString.lowercased())"
        let depth = request.headers["depth"] ?? "infinity"
        let owner: String
        if let bodyText = String(data: request.bodyData, encoding: .utf8),
           let ownerVal = extractXMLTagValue(named: "owner", from: bodyText) {
            owner = ownerVal
        } else {
            owner = "PVEView"
        }

        let lock = WebDAVLock(
            token: token,
            path: relativePath,
            ownerXML: owner,
            depth: depth,
            expiresAt: Date().addingTimeInterval(3600)
        )
        locksByToken[token] = lock
        sendLockResponse(
            lock: lock,
            status: createdEmpty ? 201 : 200,
            reason: createdEmpty ? "Created" : "OK",
            keepAlive: request.keepAlive,
            sendBytes: sendBytes
        )
    }

    private func sendLockResponse(lock: WebDAVLock, status: Int, reason: String, keepAlive: Bool, sendBytes: (Data) -> Void) {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <D:prop xmlns:D="DAV:">
          <D:lockdiscovery>
            \(activeLockXML(lock))
          </D:lockdiscovery>
        </D:prop>
        """
        writeResponse(
            status: status,
            reason: reason,
            headers: [
                "Content-Type": "application/xml; charset=\"utf-8\"",
                "Lock-Token": "<\(lock.token)>"
            ],
            body: Data(xml.utf8),
            keepAlive: keepAlive,
            sendBytes: sendBytes
        )
    }

    private func handleUnlock(request: WebDAVRequest, config: SharedFolderConfiguration, sendBytes: (Data) -> Void) {
        guard !config.readOnly else {
            writeResponse(status: 403, reason: "Forbidden", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
            return
        }
        if let tokenHeader = request.headers["lock-token"],
           let token = extractLockToken(from: tokenHeader) {
            locksByToken.removeValue(forKey: token)
        }
        writeResponse(status: 204, reason: "No Content", headers: [:], body: Data(), keepAlive: request.keepAlive, sendBytes: sendBytes)
    }

    // MARK: - Helpers

    private func purgeExpiredLocks() {
        let now = Date()
        locksByToken = locksByToken.filter { $0.value.expiresAt > now }
    }

    private func lockDiscoveryXML(forPath path: String) -> String {
        locksByToken.values
            .filter { $0.path == path }
            .map { activeLockXML($0) }
            .joined()
    }

    private func activeLockXML(_ lock: WebDAVLock) -> String {
        "<D:activelock><D:locktype><D:write/></D:locktype><D:lockscope><D:exclusive/></D:lockscope><D:depth>\(xmlEscape(lock.depth))</D:depth><D:owner>\(xmlEscape(lock.ownerXML))</D:owner><D:timeout>Second-3600</D:timeout><D:locktoken><D:href>\(xmlEscape(lock.token))</D:href></D:locktoken></D:activelock>"
    }

    private func extractLockToken(from header: String) -> String? {
        guard let start = header.firstIndex(of: "<"),
              let end = header[header.index(after: start)...].firstIndex(of: ">") else {
            let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return String(header[header.index(after: start)..<end])
    }

    private func extractXMLTagValue(named localName: String, from xml: String) -> String? {
        let pattern = "<(?:[A-Za-z0-9_.-]+:)?\(NSRegularExpression.escapedPattern(for: localName))(?:\\s[^>]*)?>([^<]*)</(?:[A-Za-z0-9_.-]+:)?\(NSRegularExpression.escapedPattern(for: localName))>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: xml, range: NSRange(xml.startIndex..., in: xml)),
              let range = Range(match.range(at: 1), in: xml) else {
            return nil
        }
        return String(xml[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func encodeHref(_ relativePath: String, isDirectory: Bool) -> String {
        if relativePath == "/" { return "/" }
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        let encoded = relativePath.split(separator: "/").map { segment in
            String(segment).addingPercentEncoding(withAllowedCharacters: allowed) ?? String(segment)
        }.joined(separator: "/")
        return "/" + encoded + (isDirectory ? "/" : "")
    }

    private func xmlEscape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private func makeETag(size: Int64, modDate: Date) -> String {
        let mtime = Int64(modDate.timeIntervalSince1970 * 1000)
        return "\"\(size)-\(mtime)\""
    }

    private func mimeType(for url: URL) -> String {
        if let utType = UTType(filenameExtension: url.pathExtension),
           let mime = utType.preferredMIMEType {
            return mime
        }
        return "application/octet-stream"
    }

    private func writeResponse(
        status: Int,
        reason: String,
        headers: [String: String],
        body: Data,
        keepAlive: Bool,
        sendBytes: (Data) -> Void
    ) {
        var allHeaders = headers
        allHeaders["Content-Length"] = "\(body.count)"
        writeHeadOnly(status: status, reason: reason, headers: allHeaders, keepAlive: keepAlive, sendBytes: sendBytes)
        if !body.isEmpty {
            sendBytes(body)
        }
    }

    private func writeHeadOnly(
        status: Int,
        reason: String,
        headers: [String: String],
        keepAlive: Bool,
        sendBytes: (Data) -> Void
    ) {
        var lines = ["HTTP/1.1 \(status) \(reason)"]
        lines.append("Date: \(Self.rfc1123Formatter.string(from: Date()))")
        lines.append("Server: PVEView-WebDAV/1.0")
        lines.append("Connection: \(keepAlive ? "keep-alive" : "close")")
        for (key, value) in headers.sorted(by: { $0.key < $1.key }) {
            lines.append("\(key): \(value)")
        }
        lines.append("")
        lines.append("")
        sendBytes(Data(lines.joined(separator: "\r\n").utf8))
    }
}
