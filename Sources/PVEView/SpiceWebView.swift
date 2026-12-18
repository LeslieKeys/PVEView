import AppKit
import PVEViewCore
import SwiftUI
import WebKit

struct SpiceWebView: NSViewRepresentable {
    let connectionToken: String
    let serverEndpoint: String
    let password: String
    let remoteCommand: RemoteCommandRequest?
    let connectionFileURL: URL
    let transport: SpiceDirectTransport?
    let status: String
    let webdavEnabled: Bool
    let autoResizeEnabled: Bool
    let hidpiResizeEnabled: Bool
    let onConnected: (String) -> Void
    let onDisplaySize: (Int, Int, String) -> Void
    let onSessionError: (String, String) -> Void
    let onWebDAVStatus: ([String: Any]) -> Void

    private static let directSocketShimJS = """
    window.__pveviewConfig = null;
    window.addEventListener('error', event => window.webkit.messageHandlers.pveviewLog.postMessage(event.message));
    window.addEventListener('unhandledrejection', event => window.webkit.messageHandlers.pveviewLog.postMessage(String(event.reason)));
    (function() {
      const NativeWebSocket = window.WebSocket;
      const sockets = new Map();
      let nextId = 1;
      function toBase64(data) {
        const bytes = data instanceof Uint8Array ? data : new Uint8Array(data);
        const chunks = [];
        for (let i = 0; i < bytes.length; i += 0x8000) {
          chunks.push(String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000)));
        }
        return btoa(chunks.join(''));
      }
      function fromBase64(b64) {
        const bin = atob(b64);
        const bytes = new Uint8Array(bin.length);
        for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
        return bytes.buffer;
      }
      class DirectSpiceSocket extends EventTarget {
        constructor(url, protocols) {
          super();
          this.url = url;
          this.protocol = Array.isArray(protocols) ? (protocols[0] || '') : (protocols || '');
          this.binaryType = 'arraybuffer';
          this.readyState = 0;
          this.bufferedAmount = 0;
          this._id = nextId++;
          sockets.set(this._id, this);
          window.webkit.messageHandlers.pveviewDirectSocket.postMessage({ op: 'open', id: this._id });
        }
        send(data) {
          if (this.readyState !== 1) return;
          const buf = data instanceof ArrayBuffer ? data : (data && data.buffer ? data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength) : new ArrayBuffer(0));
          window.webkit.messageHandlers.pveviewDirectSocket.postMessage({ op: 'send', id: this._id, data: toBase64(buf) });
        }
        close() {
          if (this.readyState === 2 || this.readyState === 3) return;
          this.readyState = 3;
          sockets.delete(this._id);
          window.webkit.messageHandlers.pveviewDirectSocket.postMessage({ op: 'close', id: this._id });
        }
      }
      DirectSpiceSocket.CONNECTING = 0;
      DirectSpiceSocket.OPEN = 1;
      DirectSpiceSocket.CLOSING = 2;
      DirectSpiceSocket.CLOSED = 3;
      window.__pveviewDirectRecv = function(id, b64) {
        const sock = sockets.get(id);
        if (!sock || sock.readyState !== 1) return;
        const ev = new MessageEvent('message', { data: fromBase64(b64) });
        if (typeof sock.onmessage === 'function') sock.onmessage(ev);
        sock.dispatchEvent(ev);
      };
      window.__pveviewDirectEvent = function(id, kind, detail) {
        const sock = sockets.get(id);
        if (!sock) return;
        if (kind === 'open') {
          if (sock.readyState === 1) return;
          sock.readyState = 1;
          const ev = new Event('open');
          if (typeof sock.onopen === 'function') sock.onopen(ev);
          sock.dispatchEvent(ev);
        } else if (kind === 'error') {
          const ev = new ErrorEvent('error', { message: detail || 'Connection error' });
          if (typeof sock.onerror === 'function') sock.onerror(ev);
          sock.dispatchEvent(ev);
        } else if (kind === 'close') {
          sock.readyState = 3;
          sockets.delete(id);
          const ev = new CloseEvent('close');
          if (typeof sock.onclose === 'function') sock.onclose(ev);
          sock.dispatchEvent(ev);
        }
      };
      function PatchedWebSocket(url, protocols) {
        if (typeof url === 'string' && url.startsWith('spice://')) {
          return new DirectSpiceSocket(url, protocols);
        }
        return protocols !== undefined ? new NativeWebSocket(url, protocols) : new NativeWebSocket(url);
      }
      PatchedWebSocket.CONNECTING = 0;
      PatchedWebSocket.OPEN = 1;
      PatchedWebSocket.CLOSING = 2;
      PatchedWebSocket.CLOSED = 3;
      PatchedWebSocket.prototype = NativeWebSocket.prototype;
      window.WebSocket = PatchedWebSocket;
    })();
    """

    func makeCoordinator() -> Coordinator {
        Coordinator(
            connectionToken: connectionToken,
            serverEndpoint: serverEndpoint,
            password: password,
            connectionFileURL: connectionFileURL,
            transport: transport,
            status: status,
            webdavEnabled: webdavEnabled,
            autoResizeEnabled: autoResizeEnabled,
            hidpiResizeEnabled: hidpiResizeEnabled,
            onConnected: onConnected,
            onDisplaySize: onDisplaySize,
            onSessionError: onSessionError,
            onWebDAVStatus: onWebDAVStatus
        )
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.setURLSchemeHandler(SpiceAssetSchemeHandler(), forURLScheme: "pveview")
        let ucc = configuration.userContentController
        ucc.add(context.coordinator, name: "pveviewLog")
        ucc.add(context.coordinator, name: "pveviewClipboardRead")
        ucc.add(context.coordinator, name: "pveviewClipboardWrite")
        ucc.add(context.coordinator, name: "pveviewConnected")
        ucc.add(context.coordinator, name: "pveviewDisplaySize")
        ucc.add(context.coordinator, name: "pveviewError")
        ucc.add(context.coordinator, name: "pveviewWebDAVStatus")
        ucc.add(context.coordinator, name: "pveviewDirectSocket")
        ucc.add(context.coordinator, name: "pveviewWebDAV")
        ucc.addUserScript(
            WKUserScript(source: Self.directSocketShimJS, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        context.coordinator.webView = webView
        context.coordinator.bindTransport()
        webView.load(URLRequest(url: URL(string: "pveview://app/index.html")!))
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let statusChanged = context.coordinator.status != status
        let transportChanged = context.coordinator.transport !== transport
        context.coordinator.connectionToken = connectionToken
        context.coordinator.serverEndpoint = serverEndpoint
        context.coordinator.password = password
        context.coordinator.status = status
        context.coordinator.connectionFileURL = connectionFileURL
        context.coordinator.transport = transport
        context.coordinator.onConnected = onConnected
        context.coordinator.onDisplaySize = onDisplaySize
        context.coordinator.onSessionError = onSessionError
        context.coordinator.onWebDAVStatus = onWebDAVStatus

        if transportChanged {
            context.coordinator.bindTransport()
        }
        if context.coordinator.webdavEnabled != webdavEnabled {
            context.coordinator.webdavEnabled = webdavEnabled
            context.coordinator.updateWebDAVEnabled()
        }
        if context.coordinator.autoResizeEnabled != autoResizeEnabled ||
            context.coordinator.hidpiResizeEnabled != hidpiResizeEnabled {
            context.coordinator.autoResizeEnabled = autoResizeEnabled
            context.coordinator.hidpiResizeEnabled = hidpiResizeEnabled
            context.coordinator.updateDisplayOptions()
        }
        if let remoteCommand, context.coordinator.lastCommandID != remoteCommand.id {
            context.coordinator.lastCommandID = remoteCommand.id
            context.coordinator.perform(remoteCommand.action)
        }
        if statusChanged {
            context.coordinator.pushBridgeStatus()
        }
        context.coordinator.configureWhenReady()
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        weak var webView: WKWebView?
        var connectionToken: String
        var serverEndpoint: String
        var password: String
        var lastCommandID: UUID?
        var connectionFileURL: URL
        var transport: SpiceDirectTransport?
        var status: String
        var webdavEnabled: Bool
        var autoResizeEnabled: Bool
        var hidpiResizeEnabled: Bool
        var onConnected: (String) -> Void
        var onDisplaySize: (Int, Int, String) -> Void
        var onSessionError: (String, String) -> Void
        var onWebDAVStatus: ([String: Any]) -> Void

        private var isReady = false
        private var pasteboardTimer: Timer?
        private var appActiveObserver: NSObjectProtocol?
        private var lastPasteboardChangeCount = NSPasteboard.general.changeCount
        private let inboundLock = NSLock()
        private var pendingInbound: [Int: Data] = [:]
        private var inboundDrainScheduled = false

        init(connectionToken: String, serverEndpoint: String, password: String,
             connectionFileURL: URL, transport: SpiceDirectTransport?, status: String,
             webdavEnabled: Bool, autoResizeEnabled: Bool, hidpiResizeEnabled: Bool,
             onConnected: @escaping (String) -> Void,
             onDisplaySize: @escaping (Int, Int, String) -> Void,
             onSessionError: @escaping (String, String) -> Void,
             onWebDAVStatus: @escaping ([String: Any]) -> Void) {
            self.connectionToken = connectionToken
            self.serverEndpoint = serverEndpoint
            self.password = password
            self.connectionFileURL = connectionFileURL
            self.transport = transport
            self.status = status
            self.webdavEnabled = webdavEnabled
            self.autoResizeEnabled = autoResizeEnabled
            self.hidpiResizeEnabled = hidpiResizeEnabled
            self.onConnected = onConnected
            self.onDisplaySize = onDisplaySize
            self.onSessionError = onSessionError
            self.onWebDAVStatus = onWebDAVStatus
            super.init()
        }

        func bindTransport() {
            transport?.onEvent = { [weak self] event in
                self?.handleTransportEvent(event)
            }
            transport?.onWebDAVOutbound = { [weak self] data in
                let b64 = data.base64EncodedString()
                DispatchQueue.main.async {
                    self?.webView?.callAsyncJavaScript(
                        "window.__pveviewWebDAVSend && window.__pveviewWebDAVSend(data);",
                        arguments: ["data": b64],
                        in: nil,
                        in: .page
                    )
                }
            }
        }

        private func handleTransportEvent(_ event: SpiceDirectTransport.Event) {
            switch event {
            case .data(let channelID, let data):
                inboundLock.lock()
                if pendingInbound[channelID] != nil {
                    pendingInbound[channelID]?.append(data)
                } else {
                    pendingInbound[channelID] = data
                }
                let shouldSchedule = !inboundDrainScheduled
                if shouldSchedule { inboundDrainScheduled = true }
                inboundLock.unlock()

                if shouldSchedule {
                    DispatchQueue.main.async { [weak self] in
                        self?.drainInboundData()
                    }
                }
            case .open(let channelID):
                DispatchQueue.main.async { [weak self] in
                    self?.webView?.callAsyncJavaScript(
                        "window.__pveviewDirectEvent && window.__pveviewDirectEvent(id, 'open', '');",
                        arguments: ["id": channelID],
                        in: nil,
                        in: .page
                    )
                }
            case .error(let channelID, let message):
                DispatchQueue.main.async { [weak self] in
                    self?.webView?.callAsyncJavaScript(
                        "window.__pveviewDirectEvent && window.__pveviewDirectEvent(id, 'error', msg);",
                        arguments: ["id": channelID, "msg": message],
                        in: nil,
                        in: .page
                    )
                }
            case .close(let channelID):
                DispatchQueue.main.async { [weak self] in
                    self?.drainInboundData()
                    self?.webView?.callAsyncJavaScript(
                        "window.__pveviewDirectEvent && window.__pveviewDirectEvent(id, 'close', '');",
                        arguments: ["id": channelID],
                        in: nil,
                        in: .page
                    )
                }
            }
        }

        private func drainInboundData() {
            inboundLock.lock()
            let batch = pendingInbound
            pendingInbound.removeAll(keepingCapacity: true)
            inboundDrainScheduled = false
            inboundLock.unlock()

            guard let webView else { return }
            for (channelID, data) in batch where !data.isEmpty {
                let b64 = data.base64EncodedString()
                webView.callAsyncJavaScript(
                    "window.__pveviewDirectRecv && window.__pveviewDirectRecv(id, data);",
                    arguments: ["id": channelID, "data": b64],
                    in: nil,
                    in: .page
                )
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isReady = true
            configureWhenReady()
            pasteboardTimer?.invalidate()
            pasteboardTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
                self?.checkHostClipboard(force: false)
            }
            if let appActiveObserver {
                NotificationCenter.default.removeObserver(appActiveObserver)
            }
            appActiveObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.checkHostClipboard(force: true)
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            webView.evaluateJavaScript("window.setStatus && window.setStatus(\(Self.json(error.localizedDescription)), false);")
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            webView.evaluateJavaScript("window.setStatus && window.setStatus(\(Self.json(error.localizedDescription)), false);")
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            switch message.name {
            case "pveviewDirectSocket":
                guard let dict = message.body as? [String: Any],
                      let op = dict["op"] as? String,
                      let id = dict["id"] as? Int else { return }
                switch op {
                case "open":
                    transport?.openChannel(id: id)
                case "send":
                    if let b64 = dict["data"] as? String,
                       let data = Data(base64Encoded: b64) {
                        transport?.send(channelID: id, data: data)
                    }
                case "close":
                    transport?.closeChannel(id: id)
                default:
                    break
                }
            case "pveviewWebDAV":
                guard let dict = message.body as? [String: Any],
                      let op = dict["op"] as? String else { return }
                switch op {
                case "open":
                    transport?.openWebDAV()
                case "data":
                    if let b64 = dict["data"] as? String,
                       let data = Data(base64Encoded: b64) {
                        transport?.receiveWebDAVBytes(data)
                    }
                case "close":
                    transport?.closeWebDAV()
                default:
                    break
                }
            case "pveviewClipboardRead":
                let text = NSPasteboard.general.string(forType: .string) ?? ""
                webView?.evaluateJavaScript("window.provideHostClipboard && window.provideHostClipboard(\(Self.json(text)));")
            case "pveviewClipboardWrite":
                guard let text = message.body as? String else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                lastPasteboardChangeCount = NSPasteboard.general.changeCount
            case "pveviewConnected":
                let token = (message.body as? [String: Any])?["token"] as? String ?? ""
                Task { @MainActor in self.onConnected(token) }
            case "pveviewDisplaySize":
                if let dict = message.body as? [String: Any],
                   let w = dict["width"] as? Int,
                   let h = dict["height"] as? Int,
                   let token = dict["token"] as? String {
                    Task { @MainActor in self.onDisplaySize(w, h, token) }
                }
            case "pveviewError":
                if let dict = message.body as? [String: Any],
                   let msg = dict["message"] as? String,
                   let token = dict["token"] as? String {
                    Task { @MainActor in self.onSessionError(msg, token) }
                }
            case "pveviewWebDAVStatus":
                if let info = message.body as? [String: Any] {
                    Task { @MainActor in self.onWebDAVStatus(info) }
                }
            default:
                webView?.evaluateJavaScript("window.setStatus && window.setStatus(\(Self.json("客户端脚本错误：\(message.body)")), false);")
            }
        }

        func configureWhenReady() {
            guard isReady, let webView,
                  let data = try? JSONSerialization.data(withJSONObject: [serverEndpoint, password, webdavEnabled, autoResizeEnabled, hidpiResizeEnabled, connectionToken]),
                  let json = String(data: data, encoding: .utf8) else { return }
            webView.evaluateJavaScript("window.__pveviewConfig = \(json); if (window.configureSpice) window.configureSpice(\(json));")
        }

        func pushBridgeStatus() {
            guard isReady, let webView, !status.isEmpty else { return }
            webView.evaluateJavaScript("window.setBridgeStatus && window.setBridgeStatus(\(Self.json(status)));")
        }

        func updateWebDAVEnabled() {
            guard isReady, let webView else { return }
            webView.evaluateJavaScript("window.setWebDAVEnabled && window.setWebDAVEnabled(\(webdavEnabled ? "true" : "false"));")
        }

        func updateDisplayOptions() {
            guard isReady, let webView else { return }
            webView.evaluateJavaScript("window.setDisplayOptions && window.setDisplayOptions(\(autoResizeEnabled ? "true" : "false"), \(hidpiResizeEnabled ? "true" : "false"));")
        }

        func perform(_ action: RemoteCommandAction) {
            guard isReady, let webView else { return }
            switch action {
            case .toggleConsole:
                webView.evaluateJavaScript("window.toggleSpiceConsole && window.toggleSpiceConsole();")
            case .sendCtrlAltDel:
                webView.evaluateJavaScript("window.sendCtrlAltDel && window.sendCtrlAltDel();")
            case .refitDisplay:
                webView.evaluateJavaScript("window.refitDisplay && window.refitDisplay();")
            case .syncClipboard:
                checkHostClipboard(force: true)
            case .retryConnection:
                webView.evaluateJavaScript("window.retrySpice && window.retrySpice();")
            }
        }

        private func checkHostClipboard(force: Bool) {
            let pasteboard = NSPasteboard.general
            if !force, pasteboard.changeCount == lastPasteboardChangeCount { return }
            lastPasteboardChangeCount = pasteboard.changeCount
            guard isReady, let webView else { return }
            guard pasteboard.string(forType: .string) != nil else { return }
            webView.evaluateJavaScript("window.syncClipboardNow && window.syncClipboardNow();")
        }

        func stop() {
            pasteboardTimer?.invalidate()
            pasteboardTimer = nil
            if let appActiveObserver {
                NotificationCenter.default.removeObserver(appActiveObserver)
                self.appActiveObserver = nil
            }
            transport?.onEvent = nil
            transport?.onWebDAVOutbound = nil
            webView?.evaluateJavaScript("window.dispatchEvent(new Event('pveview-stop'));")
        }

        private static func json(_ text: String) -> String {
            guard let data = try? JSONSerialization.data(withJSONObject: [text]),
                  let encoded = String(data: data, encoding: .utf8),
                  let start = encoded.firstIndex(of: "[") else { return "\"加载失败\"" }
            return String(encoded[encoded.index(after: start)..<encoded.index(before: encoded.endIndex)])
        }
    }
}

final class SpiceAssetSchemeHandler: NSObject, WKURLSchemeHandler {
    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let requestedURL = urlSchemeTask.request.url,
              let root = Bundle.module.url(forResource: "WebClient", withExtension: nil),
              let asset = resourceURL(for: requestedURL, root: root),
              let data = try? Data(contentsOf: asset) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }

        let response = HTTPURLResponse(
            url: requestedURL,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Type": "\(mimeType(for: asset)); charset=utf-8",
                "Access-Control-Allow-Origin": "*",
                "Cache-Control": "no-store"
            ]
        )!
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}

    private func resourceURL(for requestURL: URL, root: URL) -> URL? {
        guard let components = URLComponents(url: requestURL, resolvingAgainstBaseURL: false),
              components.host == "app",
              !components.path.split(separator: "/").contains("..") else { return nil }

        let path = components.path.split(separator: "/").reduce(root) { url, component in
            url.appendingPathComponent(String(component))
        }.standardizedFileURL
        return path.path.hasPrefix(root.standardizedFileURL.path + "/") ? path : nil
    }

    private func mimeType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "html": return "text/html"
        case "js": return "text/javascript"
        case "css": return "text/css"
        case "png": return "image/png"
        case "svg": return "image/svg+xml"
        default: return "application/octet-stream"
        }
    }
}
