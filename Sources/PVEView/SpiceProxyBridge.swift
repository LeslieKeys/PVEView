import Foundation
import NIOCore
import NIOPosix
import NIOHTTP1
import NIOWebSocket
import NIOSSL
import NIOTLS

final class SpiceProxyBridge {
    private let connection: VVConnection
    private let group = MultiThreadedEventLoopGroup(numberOfThreads: 2)
    private var server: Channel?
    private let tlsContext: NIOSSLContext
    private let accessToken = UUID().uuidString.lowercased()
    private let sharedFolderLock = NSLock()
    private var _sharedFolderConfig: SharedFolderConfiguration
    var onStatus: ((String) -> Void)?

    var sharedFolderConfig: SharedFolderConfiguration {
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

    fileprivate func report(_ status: String) {
        onStatus?(status)
    }

    init(connection: VVConnection, sharedFolderConfig: SharedFolderConfiguration) throws {
        self.connection = connection
        self._sharedFolderConfig = sharedFolderConfig
        guard let proxyString = connection.proxy,
              let proxyURL = URLComponents(string: proxyString),
              let proxyHost = proxyURL.host,
              let proxyPort = proxyURL.port,
              let caPEM = connection.certificateAuthority,
              let subject = connection.hostSubject,
              let commonName = Self.commonName(from: subject) else {
            throw VVError.invalidProxy
        }

        let certificates = try NIOSSLCertificate.fromPEMBytes(Array(caPEM.utf8))
        var configuration = TLSConfiguration.makeClientConfiguration()
        configuration.trustRoots = .certificates(certificates)
        configuration.certificateVerification = .fullVerification
        self.tlsContext = try NIOSSLContext(configuration: configuration)
        self.proxyHost = proxyHost
        self.proxyPort = proxyPort
        self.tlsServerName = commonName
    }

    private let proxyHost: String
    private let proxyPort: Int
    private let tlsServerName: String

    func start(completion: @escaping (Result<String, Error>) -> Void) {
        let upgrader = NIOWebSocketServerUpgrader(
            maxFrameSize: 64 * 1024 * 1024,
            shouldUpgrade: { channel, request in
                let origin = request.headers.first(name: "Origin")
                let isLocalOrigin = origin == nil || origin == "null" || origin == "pveview://app"
                let isSpiceURI = request.uri == "/\(self.accessToken)"
                let isWebDAVURI = request.uri == "/\(self.accessToken)/webdav"
                guard (isSpiceURI || isWebDAVURI), isLocalOrigin else {
                    return channel.eventLoop.makeFailedFuture(HTTPError.invalidOrigin)
                }
                var responseHeaders = HTTPHeaders()
                responseHeaders.add(name: "Sec-WebSocket-Protocol", value: "binary")
                return channel.eventLoop.makeSucceededFuture(responseHeaders)
            },
            upgradePipelineHandler: { channel, request in
                if request.uri == "/\(self.accessToken)/webdav" {
                    return channel.pipeline.addHandler(WebDAVMuxWebSocketHandler(owner: self))
                }
                return channel.pipeline.addHandler(SpiceWebSocketHandler(owner: self))
            }
        )
        let configuration = NIOHTTPServerUpgradeConfiguration(
            upgraders: [upgrader],
            completionHandler: { _ in }
        )

        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.backlog, value: 16)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                channel.pipeline.configureHTTPServerPipeline(withServerUpgrade: configuration)
            }

        bootstrap.bind(host: "127.0.0.1", port: 0).whenComplete { result in
            switch result {
            case .success(let channel):
                self.server = channel
                guard let port = channel.localAddress?.port else {
                    completion(.failure(HTTPError.bindFailed))
                    return
                }
                completion(.success("ws://127.0.0.1:\(port)/\(self.accessToken)"))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    func stop() {
        report("连接已关闭")
        server?.close(promise: nil)
        server = nil
        group.shutdownGracefully { _ in }
    }

    fileprivate func connectUpstream(for websocket: Channel, handler: SpiceWebSocketHandler) {
        report("正在连接 PVE HTTP 代理 \(proxyHost):\(proxyPort)…")
        let bootstrap = ClientBootstrap(group: websocket.eventLoop)
            .connectTimeout(.seconds(12))
            .channelInitializer { channel in
                channel.pipeline.addHandler(ProxyConnectHandler(owner: self, webSocketHandler: handler))
            }

        bootstrap.connect(host: proxyHost, port: proxyPort).whenComplete { result in
            switch result {
            case .success(let upstream):
                handler.upstream = upstream
                self.report("代理已连接，正在请求 PVE SPICE 隧道…")
                let request = "CONNECT \(self.connection.target) HTTP/1.0\r\nHost: \(self.connection.target)\r\nProxy-Connection: Keep-Alive\r\nUser-Agent: PVEView\r\n\r\n"
                upstream.writeAndFlush(upstream.allocator.buffer(string: request), promise: nil)
            case .failure(let error):
                handler.fail(error)
            }
        }
    }

    fileprivate func beginTLS(on channel: Channel, websocketHandler: SpiceWebSocketHandler) {
        report("PVE 隧道已建立，正在验证 TLS 证书…")
        do {
            let tlsHandler = try NIOSSLClientHandler(context: tlsContext, serverHostname: tlsServerName)
            channel.pipeline.addHandler(TLSHandshakeHandler(websocketHandler: websocketHandler)).flatMap {
                channel.pipeline.addHandler(tlsHandler, position: .first)
            }.whenComplete { result in
                switch result {
                case .success: break
                case .failure(let error):
                    websocketHandler.fail(error)
                }
            }
        } catch {
            websocketHandler.fail(error)
        }
    }

    private static func commonName(from subject: String) -> String? {
        subject.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { $0.hasPrefix("CN=") })
            .map { String($0.dropFirst(3)) }
    }
}

private final class ProxyConnectHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer
    private let owner: SpiceProxyBridge
    private let webSocketHandler: SpiceWebSocketHandler
    private var response = ByteBuffer()
    private var timeoutTask: Scheduled<Void>?

    init(owner: SpiceProxyBridge, webSocketHandler: SpiceWebSocketHandler) {
        self.owner = owner
        self.webSocketHandler = webSocketHandler
    }

    func handlerAdded(context: ChannelHandlerContext) {
        timeoutTask = context.eventLoop.scheduleTask(in: .seconds(12)) { [weak self, weak context] in
            guard let self, let context else { return }
            self.webSocketHandler.fail(HTTPError.proxyTimeout)
            context.close(promise: nil)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var bytes = unwrapInboundIn(data)
        response.writeBuffer(&bytes)
        guard let responseText = response.getString(at: response.readerIndex, length: response.readableBytes),
              let range = responseText.range(of: "\r\n\r\n") else { return }

        let header = String(responseText[..<range.lowerBound])
        let statusLine = header.split(separator: "\n").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        owner.report("PVE 代理响应：\(statusLine)")
        guard statusLine.split(separator: " ").dropFirst().first == "200" else {
            timeoutTask?.cancel()
            webSocketHandler.fail(HTTPError.proxyRejected(header))
            context.close(promise: nil)
            return
        }

        timeoutTask?.cancel()
        context.pipeline.removeHandler(self).whenComplete { _ in
            self.owner.beginTLS(on: context.channel, websocketHandler: self.webSocketHandler)
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        webSocketHandler.fail(error)
        context.close(promise: nil)
    }
}

private final class TLSHandshakeHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer
    private let websocketHandler: SpiceWebSocketHandler

    init(websocketHandler: SpiceWebSocketHandler) {
        self.websocketHandler = websocketHandler
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let tlsEvent = event as? TLSUserEvent,
           case .handshakeCompleted = tlsEvent {
            websocketHandler.owner.report("PVE TLS 证书验证通过，正在启动 SPICE…")
            websocketHandler.isTunnelReady = true
            websocketHandler.flushPendingPayloads()
            context.pipeline.removeHandler(self).whenComplete { _ in
                context.pipeline.addHandler(UpstreamSpiceHandler(websocketHandler: self.websocketHandler))
            }
        } else {
            context.fireUserInboundEventTriggered(event)
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        websocketHandler.fail(error)
        context.close(promise: nil)
    }
}

private final class SpiceWebSocketHandler: ChannelInboundHandler {
    typealias InboundIn = WebSocketFrame
    weak var upstream: Channel?
    fileprivate unowned let owner: SpiceProxyBridge
    private var websocketContext: ChannelHandlerContext?
    var isTunnelReady = false
    private var pendingPayloads: [ByteBuffer] = []

    init(owner: SpiceProxyBridge) { self.owner = owner }

    func handlerAdded(context: ChannelHandlerContext) {
        websocketContext = context
        owner.connectUpstream(for: context.channel, handler: self)
    }

    func channelActive(context: ChannelHandlerContext) {
        owner.report("SPICE WebSocket 已连接，等待 PVE 代理…")
        context.fireChannelActive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let frame = unwrapInboundIn(data)
        switch frame.opcode {
        case .binary, .continuation:
            let payload = frame.unmaskedData
            if isTunnelReady {
                upstream?.writeAndFlush(payload, promise: nil)
            } else {
                pendingPayloads.append(payload)
            }
        case .ping:
            var pong = frame
            pong.opcode = .pong
            context.writeAndFlush(NIOAny(pong), promise: nil)
        case .connectionClose:
            upstream?.close(promise: nil)
            context.close(promise: nil)
        default:
            break
        }
    }

    func flushPendingPayloads() {
        guard let upstream else { return }
        for payload in pendingPayloads { upstream.write(payload, promise: nil) }
        pendingPayloads.removeAll()
        upstream.flush()
    }

    func channelInactive(context: ChannelHandlerContext) {
        owner.report("SPICE WebSocket 已断开")
        upstream?.close(promise: nil)
    }

    func fail(_ error: Error) {
        owner.report("连接失败：\(error.localizedDescription)")
        upstream?.close(promise: nil)
        guard let websocketContext else { return }
        let payload = websocketContext.channel.allocator.buffer(string: error.localizedDescription)
        let frame = WebSocketFrame(fin: true, opcode: .text, data: payload)
        websocketContext.writeAndFlush(NIOAny(frame), promise: nil)
    }

    func send(_ buffer: ByteBuffer) {
        guard let websocketContext else { return }
        let frame = WebSocketFrame(fin: true, opcode: .binary, data: buffer)
        websocketContext.writeAndFlush(NIOAny(frame), promise: nil)
    }
}

private final class UpstreamSpiceHandler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    private let frameHandler: SpiceWebSocketHandler

    init(websocketHandler: SpiceWebSocketHandler) {
        self.frameHandler = websocketHandler
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        frameHandler.send(unwrapInboundIn(data))
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        frameHandler.fail(error)
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        context.close(promise: nil)
    }
}

private final class WebDAVMuxWebSocketHandler: ChannelInboundHandler {
    typealias InboundIn = WebSocketFrame
    private unowned let owner: SpiceProxyBridge
    private var session: SpiceWebDAVMuxSession?

    init(owner: SpiceProxyBridge) {
        self.owner = owner
    }

    func handlerAdded(context: ChannelHandlerContext) {
        session = SpiceWebDAVMuxSession(
            allocator: context.channel.allocator,
            configProvider: { [weak owner] in
                owner?.sharedFolderConfig ?? SharedFolderConfiguration(
                    directoryURL: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Public"),
                    enabled: false,
                    readOnly: false
                )
            },
            sendFrame: { [weak context] buffer in
                guard let context else { return }
                let frame = WebSocketFrame(fin: true, opcode: .binary, data: buffer)
                context.writeAndFlush(NIOAny(frame), promise: nil)
            }
        )
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let frame = unwrapInboundIn(data)
        switch frame.opcode {
        case .binary, .continuation:
            var payload = frame.unmaskedData
            session?.receiveMuxBytes(&payload)
        case .ping:
            var pong = frame
            pong.opcode = .pong
            context.writeAndFlush(NIOAny(pong), promise: nil)
        case .connectionClose:
            session?.closeAll()
            context.close(promise: nil)
        default:
            break
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        session?.closeAll()
        session = nil
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        session?.closeAll()
        context.close(promise: nil)
    }
}

private enum HTTPError: LocalizedError {
    case invalidOrigin
    case bindFailed
    case unreachableProxy
    case proxyTimeout
    case proxyRejected(String)

    var errorDescription: String? {
        switch self {
        case .invalidOrigin: return "拒绝非本机 WebSocket 来源。"
        case .bindFailed: return "无法取得本地 WebSocket 监听端口。"
        case .unreachableProxy: return "连接代理失败，请检查网络和 .vv 文件中的代理地址。"
        case .proxyTimeout: return "等待 PVE HTTP 代理响应超时；请确认代理地址、网络连通性，以及 .vv 连接票据是否仍有效。"
        case .proxyRejected(let response): return "PVE HTTP 代理拒绝了 CONNECT 请求：\(response.trimmingCharacters(in: .whitespacesAndNewlines))。请重新下载未过期的 .vv 文件。"
        }
    }
}
