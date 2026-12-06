import AppKit
import SwiftUI
import WebKit
import UniformTypeIdentifiers
import CoreServices

struct VVConnection: Identifiable {
    let id = UUID()
    let fileURL: URL
    let sections: [String: [String: String]]

    var title: String {
        sections["virt-viewer"]?["title"] ?? fileURL.deletingPathExtension().lastPathComponent
    }

    var host: String {
        sections["virt-viewer"]?["host"] ?? "未知主机"
    }

    var port: String {
        sections["virt-viewer"]?["port"] ?? sections["virt-viewer"]?["tls-port"] ?? "未指定"
    }

    var proxy: String? { sections["virt-viewer"]?["proxy"] }
    var target: String {
        let host = sections["virt-viewer"]?["host"] ?? ""
        let targetPort = sections["virt-viewer"]?["tls-port"] ?? sections["virt-viewer"]?["port"] ?? ""
        return targetPort.isEmpty ? host : "\(host):\(targetPort)"
    }
    var tlsPort: String { sections["virt-viewer"]?["tls-port"] ?? "" }
    var certificateAuthority: String? {
        sections["virt-viewer"]?["ca"]?.replacingOccurrences(of: "\\n", with: "\n")
    }
    var hostSubject: String? { sections["virt-viewer"]?["host-subject"] }

    static func load(from url: URL) throws -> VVConnection {
        let contents = try String(contentsOf: url, encoding: .utf8)
        var sections: [String: [String: String]] = [:]
        var currentSection: String?

        for rawLine in contents.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }

            if line.hasPrefix("["), line.hasSuffix("]") {
                let name = String(line.dropFirst().dropLast())
                currentSection = name
                sections[name, default: [:]] = [:]
                continue
            }

            guard let section = currentSection,
                  let separator = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<separator]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
            sections[section, default: [:]][key] = value
        }

        guard let viewer = sections["virt-viewer"],
              viewer["type"]?.lowercased() == "spice",
              viewer["host"] != nil,
              viewer["port"] != nil || viewer["tls-port"] != nil else {
            throw VVError.invalidFile
        }

        return VVConnection(fileURL: url, sections: sections)
    }
}

enum VVError: LocalizedError {
    case invalidFile
    case invalidProxy
    case proxyFailure(String)

    var errorDescription: String? {
        switch self {
        case .invalidFile:
            return "这个文件缺少有效的 SPICE 主机或端口信息。请从 Proxmox VE 控制台重新下载 .vv 文件。"
        case .invalidProxy:
            return "这个 .vv 文件缺少有效的 PVE HTTP 代理或 TLS 端口。请从 Proxmox VE 重新下载连接文件。"
        case .proxyFailure(let message):
            return "PVE SPICE 连接失败：\(message)"
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var connection: VVConnection?
    @Published var errorMessage: String?
    @Published var isLaunching = false
    @Published var showClient = false
    @Published var websocketURL = "ws://127.0.0.1:5959"
    @Published var connectionStatus = "正在连接 PVE 代理…"
    @Published var defaultAppMessage: String?
    @Published var isDefaultVVHandler = false
    @Published var consoleToggleRequest = 0
    fileprivate var bridge: SpiceProxyBridge?
    private var lastOpenedFile: URL?
    private var workspaceObserver: NSObjectProtocol?

    init() {
        refreshDefaultVVHandler()
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshDefaultVVHandler() }
        }
    }

    deinit {
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
        }
    }

    func open(_ url: URL, connectImmediately: Bool = false) {
        do {
            let standardizedURL = url.standardizedFileURL
            if lastOpenedFile == standardizedURL, (showClient || isLaunching || bridge != nil) {
                NSApp.activate(ignoringOtherApps: true)
                return
            }
            bridge?.stop()
            bridge = nil
            showClient = false
            isLaunching = false
            connection = try VVConnection.load(from: url)
            lastOpenedFile = standardizedURL
            errorMessage = nil
            if connectImmediately {
                launch()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func launch() {
        guard let connection, !isLaunching else { return }
        isLaunching = true
        do {
            let bridge = try SpiceProxyBridge(connection: connection)
            self.bridge = bridge
            connectionStatus = "等待 SPICE 客户端连接…"
            bridge.onStatus = { [weak self] status in
                DispatchQueue.main.async { self?.connectionStatus = status }
            }
            bridge.start { [weak self] result in
                Task { @MainActor in
                    switch result {
                    case .success(let url):
                        self?.isLaunching = false
                        self?.websocketURL = url
                        self?.connectionStatus = "等待 PVE 桥接握手…"
                        self?.errorMessage = nil
                        self?.showClient = true
                    case .failure(let error):
                        self?.isLaunching = false
                        self?.bridge?.stop()
                        self?.bridge = nil
                        self?.errorMessage = error.localizedDescription
                        self?.connectionStatus = error.localizedDescription
                    }
                }
            }
        } catch {
            isLaunching = false
            errorMessage = error.localizedDescription
        }
    }

    func registerAsVVHandler() {
        guard let contentType = UTType(filenameExtension: "vv") else {
            defaultAppMessage = "macOS 无法识别 .vv 文件类型。"
            return
        }

        NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: contentType) { [weak self] error in
            Task { @MainActor in
                if let error {
                    self?.defaultAppMessage = "未能设为默认应用：\(error.localizedDescription)"
                } else {
                    self?.defaultAppMessage = "已请求 macOS 将 PVEView 设为 .vv 默认应用。之后从 PVE 下载并在浏览器下载列表中打开连接文件即可唤醒。"
                    self?.refreshDefaultVVHandler()
                }
            }
        }
    }

    func refreshDefaultVVHandler() {
        guard let contentType = UTType(filenameExtension: "vv"),
              let handler = LSCopyDefaultRoleHandlerForContentType(contentType.identifier as CFString, .all)?
                .takeRetainedValue() as String? else {
            isDefaultVVHandler = false
            return
        }
        isDefaultVVHandler = handler == Bundle.main.bundleIdentifier
    }

    func toggleConsole() {
        consoleToggleRequest += 1
    }

    func quit() {
        NSApp.terminate(nil)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel? {
        didSet {
            guard let pendingURL else { return }
            self.pendingURL = nil
            model?.open(pendingURL, connectImmediately: true)
        }
    }
    private var pendingURL: URL?
    private var lastOpenURL: URL?
    private var lastOpenDate = Date.distantPast

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first(where: { $0.pathExtension.lowercased() == "vv" }) else { return }
        openVVFile(url)
    }

    func application(_ application: NSApplication, open url: URL) {
        guard url.pathExtension.lowercased() == "vv" else { return }
        openVVFile(url)
    }

    func application(_ application: NSApplication, openFile filename: String) -> Bool {
        let url = URL(fileURLWithPath: filename)
        guard url.pathExtension.lowercased() == "vv" else { return false }
        openVVFile(url)
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        model?.bridge?.stop()
        model?.bridge = nil
    }

    private func openVVFile(_ url: URL) {
        let standardizedURL = url.standardizedFileURL
        if lastOpenURL == standardizedURL, Date().timeIntervalSince(lastOpenDate) < 2 {
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        lastOpenURL = standardizedURL
        lastOpenDate = Date()
        if let model {
            model.open(standardizedURL, connectImmediately: true)
        } else {
            pendingURL = standardizedURL
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}

@main
struct PVEViewApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("PVEView", id: "main") {
            Group {
                if model.showClient, let connection = model.connection {
                    SpiceClientView(
                        websocketURL: model.websocketURL,
                        password: connection.sections["virt-viewer"]?["password"] ?? "",
                        consoleToggleRequest: model.consoleToggleRequest,
                        connectionFileURL: connection.fileURL,
                        bridge: model.bridge,
                        status: model.connectionStatus,
                        onClose: {
                            model.quit()
                        }
                    )
                } else {
                    ContentView(model: model)
                }
            }
                .frame(minWidth: 480, minHeight: 440)
                .onAppear { appDelegate.model = model }
                .onAppear { model.refreshDefaultVVHandler() }
        }
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("打开 .vv 文件…", action: chooseFile)
                    .keyboardShortcut("o", modifiers: .command)
            }
            CommandMenu("远程桌面") {
                Button("显示/隐藏控制台") {
                    model.toggleConsole()
                }
                .keyboardShortcut("`", modifiers: [.command, .shift])
                .disabled(!model.showClient)
            }
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText]
        panel.allowsOtherFileTypes = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "打开连接"
        if panel.runModal() == .OK, let url = panel.url { model.open(url) }
    }
}

struct ContentView: View {
    @ObservedObject var model: AppModel
    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: "display.2")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.tint)

            VStack(spacing: 6) {
                Text("PVEView")
                    .font(.largeTitle.bold())
                Text("Proxmox VE SPICE 远程桌面")
                    .foregroundStyle(.secondary)
            }

            Group {
                if let connection = model.connection {
                    connectionCard(connection)
                } else {
                    dropTarget
                }
            }
            .frame(maxWidth: .infinity, minHeight: 150)

            if let error = model.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: 10) {
                Button("选择 .vv 文件…", action: chooseFile)
                    .buttonStyle(.bordered)
                if !model.isDefaultVVHandler {
                    Button("设为 .vv 默认应用") {
                        model.registerAsVVHandler()
                    }
                    .buttonStyle(.bordered)
                }
                if model.connection != nil {
                    Button {
                        model.launch()
                    } label: {
                        Label("连接", systemImage: "arrow.up.right")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isLaunching)
                }
            }

            if let message = model.defaultAppMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            Text("连接信息只从本机 .vv 文件读取，认证密码不会显示在界面中。")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(30)
        .background(Color(nsColor: .windowBackgroundColor))
        .onDrop(of: [UTType.fileURL], isTargeted: $isDropTargeted, perform: acceptDrop)
    }

    private var dropTarget: some View {
        VStack(spacing: 10) {
            Image(systemName: "arrow.down.doc")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
            Text("将 Proxmox 下载的 .vv 文件拖到此处")
                .foregroundStyle(.secondary)
            Text("或使用下方按钮选择文件")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(isDropTargeted ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(isDropTargeted ? Color.accentColor : .clear, lineWidth: 2))
    }

    private func connectionCard(_ connection: VVConnection) -> some View {
        VStack(spacing: 14) {
            Label(connection.title, systemImage: "desktopcomputer")
                .font(.headline)
                .lineLimit(1)
            HStack(spacing: 20) {
                Label(connection.host, systemImage: "network")
                Label(connection.port, systemImage: "point.3.connected.trianglepath.dotted")
            }
            .font(.callout.monospaced())
            .foregroundStyle(.secondary)
            Text(connection.fileURL.lastPathComponent)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText]
        panel.allowsOtherFileTypes = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "打开连接"
        if panel.runModal() == .OK, let url = panel.url { model.open(url) }
    }

    private func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }
            Task { @MainActor in model.open(url) }
        }
        return true
    }
}

struct SpiceClientView: View {
    let websocketURL: String
    let password: String
    let consoleToggleRequest: Int
    let connectionFileURL: URL
    let bridge: SpiceProxyBridge?
    let status: String
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("返回") { onClose() }
                    .buttonStyle(.borderless)
                Text("SPICE 桌面").font(.headline)
                Spacer()
                Text(websocketURL).font(.caption).foregroundStyle(.secondary)
            }
            .padding(12)
            SpiceWebView(
                websocketURL: websocketURL,
                password: password,
                consoleToggleRequest: consoleToggleRequest,
                connectionFileURL: connectionFileURL,
                bridge: bridge,
                status: status
            )
        }
    }
}

struct SpiceWebView: NSViewRepresentable {
    let websocketURL: String
    let password: String
    let consoleToggleRequest: Int
    let connectionFileURL: URL
    let bridge: SpiceProxyBridge?
    let status: String

    func makeCoordinator() -> Coordinator {
        Coordinator(
            websocketURL: websocketURL,
            password: password,
            consoleToggleRequest: consoleToggleRequest,
            connectionFileURL: connectionFileURL,
            bridge: bridge,
            status: status
        )
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.setURLSchemeHandler(SpiceAssetSchemeHandler(), forURLScheme: "pveview")
        configuration.userContentController.add(context.coordinator, name: "pveviewLog")
        configuration.userContentController.add(context.coordinator, name: "pveviewClipboardRead")
        configuration.userContentController.add(context.coordinator, name: "pveviewClipboardWrite")
        configuration.userContentController.add(context.coordinator, name: "pveviewConnected")
        let pendingConfig = "window.__pveviewConfig = null; window.addEventListener('error', event => window.webkit.messageHandlers.pveviewLog.postMessage(event.message)); window.addEventListener('unhandledrejection', event => window.webkit.messageHandlers.pveviewLog.postMessage(String(event.reason)));"
        configuration.userContentController.addUserScript(
            WKUserScript(source: pendingConfig, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        context.coordinator.webView = webView
        webView.load(URLRequest(url: URL(string: "pveview://app/index.html")!))
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.websocketURL = websocketURL
        context.coordinator.password = password
        context.coordinator.status = status
        context.coordinator.connectionFileURL = connectionFileURL
        context.coordinator.bridge = bridge
        if context.coordinator.consoleToggleRequest != consoleToggleRequest {
            context.coordinator.consoleToggleRequest = consoleToggleRequest
            context.coordinator.toggleConsole()
        }
        context.coordinator.configureWhenReady()
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        weak var webView: WKWebView?
        var websocketURL: String
        var password: String
        var consoleToggleRequest: Int
        var connectionFileURL: URL
        var bridge: SpiceProxyBridge?
        var status: String
        private var isReady = false
        private var didDeleteConnectionFile = false
        private var pasteboardTimer: Timer?
        private var lastPasteboardChangeCount = NSPasteboard.general.changeCount

        init(websocketURL: String, password: String, consoleToggleRequest: Int,
             connectionFileURL: URL, bridge: SpiceProxyBridge?, status: String) {
            self.websocketURL = websocketURL
            self.password = password
            self.consoleToggleRequest = consoleToggleRequest
            self.connectionFileURL = connectionFileURL
            self.bridge = bridge
            self.status = status
            super.init()
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isReady = true
            configureWhenReady()
            pasteboardTimer?.invalidate()
            pasteboardTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                self?.checkHostClipboard()
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            webView.evaluateJavaScript("document.getElementById('status').textContent = \(Self.json(error.localizedDescription));")
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            webView.evaluateJavaScript("document.getElementById('status').textContent = \(Self.json(error.localizedDescription));")
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            switch message.name {
            case "pveviewClipboardRead":
                let text = NSPasteboard.general.string(forType: .string) ?? ""
                webView?.evaluateJavaScript("window.provideHostClipboard && window.provideHostClipboard(\(Self.json(text)));")
            case "pveviewClipboardWrite":
                guard let text = message.body as? String else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                lastPasteboardChangeCount = NSPasteboard.general.changeCount
            case "pveviewConnected":
                guard !didDeleteConnectionFile else { return }
                didDeleteConnectionFile = true
                do {
                    try FileManager.default.removeItem(at: connectionFileURL)
                    webView?.evaluateJavaScript("window.setStatus && window.setStatus('SPICE 桌面已就绪；本次 .vv 文件已删除', true);")
                } catch {
                    webView?.evaluateJavaScript("window.setStatus && window.setStatus(\(Self.json("SPICE 桌面已连接，但删除 .vv 文件失败：\(error.localizedDescription)")), true);")
                }
            default:
                webView?.evaluateJavaScript("document.getElementById('status').textContent = \(Self.json("客户端脚本错误：\(message.body)"));")
            }
        }

        func configureWhenReady() {
            guard isReady, let webView,
                  let data = try? JSONSerialization.data(withJSONObject: [websocketURL, password]),
                  let json = String(data: data, encoding: .utf8) else { return }
            webView.evaluateJavaScript("window.__pveviewConfig = \(json); if (window.configureSpice) window.configureSpice(\(json));")
        }

        private func checkHostClipboard() {
            let pasteboard = NSPasteboard.general
            guard pasteboard.changeCount != lastPasteboardChangeCount else { return }
            lastPasteboardChangeCount = pasteboard.changeCount
            guard isReady, let webView else { return }
            guard pasteboard.string(forType: .string) != nil else { return }
            webView.evaluateJavaScript("window.spice_connection && window.spice_connection.send_clipboard_grab();")
        }

        func stop() {
            pasteboardTimer?.invalidate()
            pasteboardTimer = nil
            webView?.evaluateJavaScript("window.dispatchEvent(new Event('pveview-stop'));")
        }

        func toggleConsole() {
            webView?.evaluateJavaScript("window.toggleSpiceConsole && window.toggleSpiceConsole();")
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
