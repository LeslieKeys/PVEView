import Foundation
import NIOCore
import NIOPosix
import NIOSSL
import NIOTLS

/// Direct SwiftNIO client transport to Proxmox VE SPICE server (or direct SPICE host).
/// Connects directly to the remote server via TCP -> (optional HTTP CONNECT) -> TLS
/// without binding any local 127.0.0.1 proxy port or WebSocket server.
public final class SpiceDirectTransport {
    public enum Event {
        case open(channelID: Int)
        case data(channelID: Int, data: Data)
        case error(channelID: Int, message: String)
        case close(channelID: Int)
    }

    private enum Route {
        case httpConnectTLS(proxyHost: String, proxyPort: Int, target: String, tlsContext: NIOSSLContext, serverName: String)
        case directTLS(host: String, port: Int, tlsContext: NIOSSLContext, serverName: String)
        case directPlain(host: String, port: Int)
    }

    public let connection: VVConnection
    public let displayEndpoint: String
    private let route: Route
    private let group = MultiThreadedEventLoopGroup(numberOfThreads: 2)
    private let channelsLock = NSLock()
    private var channels: [Int: DirectChannelState] = [:]
    private let sharedFolderLock = NSLock()
    private var _sharedFolderConfig: SharedFolderConfiguration
    private let webdavQueue = DispatchQueue(label: "com.pveview.webdav.io", qos: .userInitiated)
    private var webdavSession: SpiceWebDAVMuxSession?
    private var isStopped = false

    public var onStatus: ((String) -> Void)?
    public var onEvent: ((Event) -> Void)?
    public var onWebDAVOutbound: ((Data) -> Void)?

    public var sharedFolderConfig: SharedFolderConfiguration {
        get {
            sharedFolderLock.lock()
            defer { sharedFolderLock.unlock() }
            return _sharedFolderConfig
        }
        set {
            sharedFolderLock.lock()
            _sharedFolderConfig = newValue
            sharedFolderLock.unlock()
        }
    }

    public init(connection: VVConnection, sharedFolderConfig: SharedFolderConfiguration) throws {
        self.connection = connection
        self._sharedFolderConfig = sharedFolderConfig

        let targetHost = connection.sections["virt-viewer"]?["host"] ?? ""
        let tlsPortInt = Int(connection.tlsPort)
        let plainPortInt = Int(connection.sections["virt-viewer"]?["port"] ?? "")

        if let proxyString = connection.proxy, !proxyString.isEmpty {
            guard let proxyURL = URLComponents(string: proxyString),
                  let proxyHost = proxyURL.host,
                  let proxyPort = proxyURL.port,
                  let caPEM = connection.certificateAuthority,
                  let subject = connection.hostSubject,
                  let commonName = Self.commonName(from: subject) else {
                throw VVError.invalidProxy
            }
            let tlsContext = try Self.makeTLSContext(caPEM: caPEM)
            self.route = .httpConnectTLS(
                proxyHost: proxyHost,
                proxyPort: proxyPort,
                target: connection.target,
                tlsContext: tlsContext,
                serverName: commonName
            )
            self.displayEndpoint = "spice://\(connection.target) (via \(proxyHost):\(proxyPort))"
        } else if let tlsPortInt, !targetHost.isEmpty,
                  let caPEM = connection.certificateAuthority {
            let tlsContext = try Self.makeTLSContext(caPEM: caPEM)
            let serverName = connection.hostSubject.flatMap(Self.commonName(from:)) ?? targetHost
            self.route = .directTLS(
                host: targetHost,
                port: tlsPortInt,
                tlsContext: tlsContext,
                serverName: serverName
            )
            self.displayEndpoint = "spice+tls://\(targetHost):\(tlsPortInt)"
        } else if let plainPortInt, !targetHost.isEmpty {
            self.route = .directPlain(host: targetHost, port: plainPortInt)
            self.displayEndpoint = "spice://\(targetHost):\(plainPortInt)"
        } else {
            throw VVError.invalidProxy
        }
    }

    public func openChannel(id: Int) {
        channelsLock.lock()
        guard !isStopped else {
            channelsLock.unlock()
            return
        }
        let state = DirectChannelState(id: id, owner: self)
        channels[id] = state
        channelsLock.unlock()

        switch route {
        case .httpConnectTLS(let proxyHost, let proxyPort, let target, let tlsContext, let serverName):
            report("正在直连 PVE 服务器 \(proxyHost):\(proxyPort)…")
            let bootstrap = ClientBootstrap(group: group)
                .connectTimeout(.seconds(12))
                .channelInitializer { channel in
                    channel.pipeline.addHandler(DirectProxyConnectHandler(
                        target: target,
                        tlsContext: tlsContext,
                        serverName: serverName,
                        state: state
                    ))
                }
            bootstrap.connect(host: proxyHost, port: proxyPort).whenComplete { result in
                switch result {
                case .success(let channel):
                    state.attach(channel: channel)
                    self.report("已连接服务器，正在建立 SPICE TLS 隧道…")
                    let request = "CONNECT \(target) HTTP/1.0\r\nHost: \(target)\r\nProxy-Connection: Keep-Alive\r\nUser-Agent: PVEView\r\n\r\n"
                    channel.writeAndFlush(channel.allocator.buffer(string: request), promise: nil)
                case .failure(let error):
                    state.fail(error.localizedDescription)
                }
            }

        case .directTLS(let host, let port, let tlsContext, let serverName):
            report("正在直连 SPICE 服务器 \(host):\(port)…")
            let bootstrap = ClientBootstrap(group: group)
                .connectTimeout(.seconds(12))
                .channelInitializer { channel in
                    do {
                        let tlsHandler = try NIOSSLClientHandler(context: tlsContext, serverHostname: serverName)
                        let handshakeHandler = DirectTLSHandshakeHandler(state: state)
                        try channel.pipeline.syncOperations.addHandlers([tlsHandler, handshakeHandler])
                        return channel.eventLoop.makeSucceededFuture(())
                    } catch {
                        return channel.eventLoop.makeFailedFuture(error)
                    }
                }
            bootstrap.connect(host: host, port: port).whenComplete { result in
                switch result {
                case .success(let channel):
                    state.attach(channel: channel)
                case .failure(let error):
                    state.fail(error.localizedDescription)
                }
            }

        case .directPlain(let host, let port):
            report("正在直连 SPICE 服务器 \(host):\(port)…")
            let bootstrap = ClientBootstrap(group: group)
                .connectTimeout(.seconds(12))
                .channelInitializer { channel in
                    channel.pipeline.addHandler(DirectUpstreamHandler(state: state))
                }
            bootstrap.connect(host: host, port: port).whenComplete { result in
                switch result {
                case .success(let channel):
                    state.attach(channel: channel)
                    state.markReady()
                case .failure(let error):
                    state.fail(error.localizedDescription)
                }
            }
        }
    }

    public func send(channelID: Int, data: Data) {
        channelsLock.lock()
        let state = channels[channelID]
        channelsLock.unlock()
        state?.send(data)
    }

    public func closeChannel(id: Int) {
        channelsLock.lock()
        let state = channels.removeValue(forKey: id)
        channelsLock.unlock()
        state?.close()
    }

    // MARK: - In-process SPICE WebDAV (no local socket)

    public func openWebDAV() {
        webdavQueue.async { [weak self] in
            guard let self, !self.isStopped else { return }
            self.webdavSession?.closeAll()
            self.webdavSession = SpiceWebDAVMuxSession(
                configProvider: { [weak self] in
                    self?.sharedFolderConfig ?? SharedFolderConfiguration(
                        directoryURL: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Public"),
                        enabled: false,
                        readOnly: false
                    )
                },
                sendFrame: { [weak self] buffer in
                    let data = Data(buffer.readableBytesView)
                    self?.onWebDAVOutbound?(data)
                }
            )
        }
    }

    public func receiveWebDAVBytes(_ data: Data) {
        webdavQueue.async { [weak self] in
            guard let self, !self.isStopped else { return }
            if self.webdavSession == nil {
                self.webdavSession = SpiceWebDAVMuxSession(
                    configProvider: { [weak self] in
                        self?.sharedFolderConfig ?? SharedFolderConfiguration(
                            directoryURL: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Public"),
                            enabled: false,
                            readOnly: false
                        )
                    },
                    sendFrame: { [weak self] buffer in
                        let out = Data(buffer.readableBytesView)
                        self?.onWebDAVOutbound?(out)
                    }
                )
            }
            var buf = ByteBufferAllocator().buffer(capacity: data.count)
            buf.writeBytes(data)
            self.webdavSession?.receiveMuxBytes(&buf)
        }
    }

    public func closeWebDAV() {
        webdavQueue.async { [weak self] in
            self?.webdavSession?.closeAll()
            self?.webdavSession = nil
        }
    }

    public func stop() {
        channelsLock.lock()
        guard !isStopped else {
            channelsLock.unlock()
            return
        }
        isStopped = true
        let active = Array(channels.values)
        channels.removeAll()
        channelsLock.unlock()

        for state in active {
            state.close()
        }
        webdavQueue.async { [weak self] in
            self?.webdavSession?.closeAll()
            self?.webdavSession = nil
        }
        report("连接已关闭")
        group.shutdownGracefully { _ in }
    }

    fileprivate func report(_ status: String) {
        onStatus?(status)
    }

    fileprivate func emit(_ event: Event) {
        onEvent?(event)
    }

    fileprivate func removeChannel(id: Int) {
        channelsLock.lock()
        channels.removeValue(forKey: id)
        channelsLock.unlock()
    }

    private static func makeTLSContext(caPEM: String) throws -> NIOSSLContext {
        let certificates = try NIOSSLCertificate.fromPEMBytes(Array(caPEM.utf8))
        var configuration = TLSConfiguration.makeClientConfiguration()
        configuration.trustRoots = .certificates(certificates)
        configuration.certificateVerification = .fullVerification
        return try NIOSSLContext(configuration: configuration)
    }

    private static func commonName(from subject: String) -> String? {
        subject.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { $0.hasPrefix("CN=") })
            .map { String($0.dropFirst(3)) }
    }
}

// MARK: - Per-Channel State & NIO Handlers

private final class DirectChannelState {
    let id: Int
    unowned let owner: SpiceDirectTransport
    private let lock = NSLock()
    private var channel: Channel?
    private var isReady = false
    private var isClosed = false
    private var pendingWrites: [Data] = []

    init(id: Int, owner: SpiceDirectTransport) {
        self.id = id
        self.owner = owner
    }

    func attach(channel: Channel) {
        lock.lock()
        let closed = isClosed
        self.channel = channel
        lock.unlock()
        if closed {
            channel.close(promise: nil)
        }
    }

    func markReady() {
        lock.lock()
        guard !isClosed, !isReady else {
            lock.unlock()
            return
        }
        isReady = true
        let ch = channel
        let queued = pendingWrites
        pendingWrites.removeAll()
        lock.unlock()

        if let ch, !queued.isEmpty {
            ch.eventLoop.execute {
                for data in queued {
                    var buf = ch.allocator.buffer(capacity: data.count)
                    buf.writeBytes(data)
                    ch.write(buf, promise: nil)
                }
                ch.flush()
            }
        }
        owner.emit(.open(channelID: id))
    }

    func send(_ data: Data) {
        lock.lock()
        guard !isClosed else {
            lock.unlock()
            return
        }
        if !isReady {
            pendingWrites.append(data)
            lock.unlock()
            return
        }
        let ch = channel
        lock.unlock()

        guard let ch else { return }
        ch.eventLoop.execute {
            var buf = ch.allocator.buffer(capacity: data.count)
            buf.writeBytes(data)
            ch.writeAndFlush(buf, promise: nil)
        }
    }

    func receive(_ buffer: ByteBuffer) {
        let data = Data(buffer.readableBytesView)
        guard !data.isEmpty else { return }
        owner.emit(.data(channelID: id, data: data))
    }

    func fail(_ message: String) {
        lock.lock()
        guard !isClosed else {
            lock.unlock()
            return
        }
        isClosed = true
        let ch = channel
        channel = nil
        pendingWrites.removeAll()
        lock.unlock()

        ch?.close(promise: nil)
        owner.removeChannel(id: id)
        owner.report("连接失败：\(message)")
        owner.emit(.error(channelID: id, message: message))
        owner.emit(.close(channelID: id))
    }

    func handleRemoteClose() {
        lock.lock()
        guard !isClosed else {
            lock.unlock()
            return
        }
        isClosed = true
        channel = nil
        pendingWrites.removeAll()
        lock.unlock()

        owner.removeChannel(id: id)
        owner.emit(.close(channelID: id))
    }

    func close() {
        lock.lock()
        guard !isClosed else {
            lock.unlock()
            return
        }
        isClosed = true
        let ch = channel
        channel = nil
        pendingWrites.removeAll()
        lock.unlock()

        ch?.close(promise: nil)
    }
}

private final class DirectProxyConnectHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer
    private static let maxHeaderBytes = 16 * 1024

    private let target: String
    private let tlsContext: NIOSSLContext
    private let serverName: String
    private let state: DirectChannelState
    private var response = ByteBuffer()
    private var timeoutTask: Scheduled<Void>?
    private var upgraded = false

    init(target: String, tlsContext: NIOSSLContext, serverName: String, state: DirectChannelState) {
        self.target = target
        self.tlsContext = tlsContext
        self.serverName = serverName
        self.state = state
    }

    func handlerAdded(context: ChannelHandlerContext) {
        timeoutTask = context.eventLoop.scheduleTask(in: .seconds(12)) { [weak self, weak context] in
            guard let self, let context else { return }
            self.state.fail("等待 PVE 代理响应超时；请检查网络连通性及 .vv 连接票据是否过期。")
            context.close(promise: nil)
        }
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        timeoutTask?.cancel()
        timeoutTask = nil
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var bytes = unwrapInboundIn(data)
        response.writeBuffer(&bytes)

        guard let readableView = response.getBytes(at: response.readerIndex, length: response.readableBytes) else {
            return
        }
        guard let headerEndOffset = findHeaderTerminator(in: readableView) else {
            if response.readableBytes > Self.maxHeaderBytes {
                timeoutTask?.cancel()
                state.fail("PVE 代理响应头过长。")
                context.close(promise: nil)
            }
            return
        }

        let headerString = response.readString(length: headerEndOffset) ?? ""
        response.moveReaderIndex(forwardBy: 4)
        let trailingBytes: ByteBuffer? = response.readableBytes > 0 ? response.readSlice(length: response.readableBytes) : nil

        let statusLine = headerString.split(separator: "\n").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        state.owner.report("PVE 代理响应：\(statusLine)")
        guard statusLine.split(separator: " ").dropFirst().first == "200" else {
            timeoutTask?.cancel()
            state.fail("PVE 代理拒绝 CONNECT：\(headerString.trimmingCharacters(in: .whitespacesAndNewlines))")
            context.close(promise: nil)
            return
        }

        timeoutTask?.cancel()
        upgraded = true
        let channel = context.channel
        context.pipeline.removeHandler(self).whenComplete { _ in
            channel.eventLoop.execute {
                do {
                    self.state.owner.report("隧道已建立，正在验证 TLS 证书…")
                    let tlsHandler = try NIOSSLClientHandler(context: self.tlsContext, serverHostname: self.serverName)
                    let handshakeHandler = DirectTLSHandshakeHandler(state: self.state)
                    try channel.pipeline.syncOperations.addHandlers([tlsHandler, handshakeHandler], position: .first)
                    if let trailingBytes, trailingBytes.readableBytes > 0 {
                        channel.pipeline.syncOperations.fireChannelRead(NIOAny(trailingBytes))
                    }
                } catch {
                    self.state.fail(error.localizedDescription)
                }
            }
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        timeoutTask?.cancel()
        if !upgraded {
            state.fail("与 PVE 服务器断开连接。")
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        timeoutTask?.cancel()
        state.fail(error.localizedDescription)
        context.close(promise: nil)
    }

    private func findHeaderTerminator(in bytes: [UInt8]) -> Int? {
        guard bytes.count >= 4 else { return nil }
        for i in 0...(bytes.count - 4) {
            if bytes[i] == 0x0D && bytes[i + 1] == 0x0A && bytes[i + 2] == 0x0D && bytes[i + 3] == 0x0A {
                return i
            }
        }
        return nil
    }
}

private final class DirectTLSHandshakeHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer
    private let state: DirectChannelState
    private var completed = false

    init(state: DirectChannelState) {
        self.state = state
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let tlsEvent = event as? TLSUserEvent,
           case .handshakeCompleted = tlsEvent {
            completed = true
            state.owner.report("TLS 证书验证通过，正在启动 SPICE…")
            let channel = context.channel
            context.pipeline.removeHandler(self).whenComplete { _ in
                channel.eventLoop.execute {
                    do {
                        try channel.pipeline.syncOperations.addHandler(DirectUpstreamHandler(state: self.state))
                        self.state.markReady()
                    } catch {
                        self.state.fail(error.localizedDescription)
                    }
                }
            }
        } else {
            context.fireUserInboundEventTriggered(event)
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        if !completed {
            state.fail("TLS 握手未完成即断开连接。")
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        state.fail(error.localizedDescription)
        context.close(promise: nil)
    }
}

private final class DirectUpstreamHandler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    private let state: DirectChannelState

    init(state: DirectChannelState) {
        self.state = state
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        state.receive(unwrapInboundIn(data))
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        state.fail(error.localizedDescription)
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        state.handleRemoteClose()
    }
}
