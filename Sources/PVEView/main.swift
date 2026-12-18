import AppKit
import SwiftUI
import WebKit
import UniformTypeIdentifiers
import CoreServices
import PVEViewCore

@MainActor
final class AppModel: ObservableObject {
    private enum DefaultsKey {
        static let autoFolderSharing = "autoFolderSharingEnabled"
        static let sharedFolderPath = "sharedFolderPath"
        static let sharedFolderReadOnly = "sharedFolderReadOnly"
        static let autoResize = "autoResizeEnabled"
        static let hidpiResize = "hidpiResizeEnabled"
    }

    @Published var connection: VVConnection?
    @Published var errorMessage: String?
    @Published var isLaunching = false
    @Published var showClient = false
    @Published var serverEndpoint = ""
    @Published var connectionStatus = "正在直连 PVE 服务器…"
    @Published var defaultAppMessage: String?
    @Published var isDefaultVVHandler = false
    @Published var consoleToggleRequest = 0
    @Published var autoFolderSharingEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoFolderSharingEnabled, forKey: DefaultsKey.autoFolderSharing)
            syncSharedFolderConfig()
        }
    }
    @Published var sharedFolderURL: URL {
        didSet {
            UserDefaults.standard.set(sharedFolderURL.path, forKey: DefaultsKey.sharedFolderPath)
            syncSharedFolderConfig()
        }
    }
    @Published var sharedFolderReadOnly: Bool {
        didSet {
            UserDefaults.standard.set(sharedFolderReadOnly, forKey: DefaultsKey.sharedFolderReadOnly)
            syncSharedFolderConfig()
        }
    }
    @Published var autoResizeEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoResizeEnabled, forKey: DefaultsKey.autoResize)
        }
    }
    @Published var hidpiResizeEnabled: Bool {
        didSet {
            UserDefaults.standard.set(hidpiResizeEnabled, forKey: DefaultsKey.hidpiResize)
        }
    }
    @Published var webdavStatusText = "未检测到共享通道"
    @Published var webdavActive = false
    @Published var vvDeletionError: String?
    fileprivate var transport: SpiceDirectTransport?
    private var lastOpenedFile: URL?
    private var deletedConnectionFileURL: URL?
    private var workspaceObserver: NSObjectProtocol?

    var sharedFolderConfig: SharedFolderConfiguration {
        SharedFolderConfiguration(
            directoryURL: sharedFolderURL,
            enabled: autoFolderSharingEnabled,
            readOnly: sharedFolderReadOnly
        )
    }

    init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: DefaultsKey.autoFolderSharing) == nil {
            self.autoFolderSharingEnabled = true
        } else {
            self.autoFolderSharingEnabled = defaults.bool(forKey: DefaultsKey.autoFolderSharing)
        }

        let defaultFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Public")
        if let savedPath = defaults.string(forKey: DefaultsKey.sharedFolderPath), !savedPath.isEmpty {
            let savedURL = URL(fileURLWithPath: savedPath).standardizedFileURL
            if FileManager.default.fileExists(atPath: savedURL.path) {
                self.sharedFolderURL = savedURL
            } else {
                self.sharedFolderURL = defaultFolder
            }
        } else {
            self.sharedFolderURL = defaultFolder
        }

        self.sharedFolderReadOnly = defaults.bool(forKey: DefaultsKey.sharedFolderReadOnly)
        if defaults.object(forKey: DefaultsKey.autoResize) == nil {
            self.autoResizeEnabled = true
        } else {
            self.autoResizeEnabled = defaults.bool(forKey: DefaultsKey.autoResize)
        }
        self.hidpiResizeEnabled = defaults.bool(forKey: DefaultsKey.hidpiResize)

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
            if lastOpenedFile == standardizedURL, (showClient || isLaunching || transport != nil) {
                NSApp.activate(ignoringOtherApps: true)
                return
            }
            transport?.stop()
            transport = nil
            showClient = false
            isLaunching = false
            vvDeletionError = nil
            webdavActive = false
            webdavStatusText = autoFolderSharingEnabled ? "等待共享通道…" : "文件夹共享已关闭"
            connection = try VVConnection.load(from: url)
            lastOpenedFile = standardizedURL
            deletedConnectionFileURL = nil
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
            if autoFolderSharingEnabled {
                ensureSharedFolderExistsIfDefault()
            }
            let transport = try SpiceDirectTransport(connection: connection, sharedFolderConfig: sharedFolderConfig)
            self.transport = transport
            self.serverEndpoint = "spice://\(connection.target)"
            self.connectionStatus = "正在直连 \(transport.displayEndpoint)…"
            transport.onStatus = { [weak self] status in
                DispatchQueue.main.async { self?.connectionStatus = status }
            }
            self.isLaunching = false
            self.errorMessage = nil
            self.showClient = true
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

    func chooseSharedFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = sharedFolderURL
        panel.prompt = "选择共享目录"
        if panel.runModal() == .OK, let url = panel.url {
            sharedFolderURL = url.standardizedFileURL
        }
    }

    func handleSpiceConnected(token: String) {
        guard let connection, connection.id.uuidString == token else { return }
        deleteConnectionFile(connection.fileURL, shouldDelete: connection.shouldDeleteFile)
    }

    func retryDeleteConnectionFile() {
        guard let connection else { return }
        deletedConnectionFileURL = nil
        deleteConnectionFile(connection.fileURL, shouldDelete: true)
    }

    func deleteConnectionFile(_ url: URL, shouldDelete: Bool) {
        guard shouldDelete else { return }
        let standardized = url.standardizedFileURL
        guard deletedConnectionFileURL != standardized else { return }

        let fm = FileManager.default
        if !fm.fileExists(atPath: standardized.path) {
            deletedConnectionFileURL = standardized
            vvDeletionError = nil
            return
        }

        let accessed = standardized.startAccessingSecurityScopedResource()
        defer {
            if accessed { standardized.stopAccessingSecurityScopedResource() }
        }

        do {
            try fm.removeItem(at: standardized)
            deletedConnectionFileURL = standardized
            vvDeletionError = nil
        } catch let removeError {
            do {
                try fm.trashItem(at: standardized, resultingItemURL: nil)
                deletedConnectionFileURL = standardized
                vvDeletionError = nil
            } catch {
                vvDeletionError = "未能删除 \(standardized.lastPathComponent)：\(removeError.localizedDescription)"
            }
        }
    }

    func updateWebDAVStatus(_ info: [String: Any]) {
        if let token = info["token"] as? String,
           !token.isEmpty,
           let currentToken = connection?.id.uuidString,
           token != currentToken {
            return
        }
        let state = (info["state"] as? String) ?? ""
        let detail = (info["detail"] as? String) ?? ""
        switch state {
        case "active":
            webdavActive = true
            webdavStatusText = "已共享：\(sharedFolderURL.lastPathComponent)"
        case "waiting":
            webdavActive = false
            webdavStatusText = "等待虚拟机内 spice-webdavd 连接 (org.spice-space.webdav.0)"
        case "disabled":
            webdavActive = false
            webdavStatusText = "文件夹共享已暂停"
        case "error":
            webdavActive = false
            webdavStatusText = detail.isEmpty ? "文件夹共享异常" : detail
        default:
            break
        }
    }

    private func syncSharedFolderConfig() {
        transport?.sharedFolderConfig = sharedFolderConfig
        if !autoFolderSharingEnabled {
            webdavActive = false
            webdavStatusText = "文件夹共享已关闭"
        } else if webdavActive {
            webdavStatusText = "已共享：\(sharedFolderURL.lastPathComponent)"
        }
    }

    private func ensureSharedFolderExistsIfDefault() {
        let defaultFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Public")
        if sharedFolderURL.standardizedFileURL == defaultFolder.standardizedFileURL,
           !FileManager.default.fileExists(atPath: defaultFolder.path) {
            try? FileManager.default.createDirectory(at: defaultFolder, withIntermediateDirectories: true)
        }
    }

    func disconnect() {
        transport?.stop()
        transport = nil
        showClient = false
        isLaunching = false
        connection = nil
        lastOpenedFile = nil
        vvDeletionError = nil
        webdavActive = false
        webdavStatusText = autoFolderSharingEnabled ? "等待共享通道…" : "文件夹共享已关闭"
        connectionStatus = "等待连接…"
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
        model?.transport?.stop()
        model?.transport = nil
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
                        title: connection.title,
                        connectionToken: connection.id.uuidString,
                        serverEndpoint: model.serverEndpoint,
                        password: connection.sections["virt-viewer"]?["password"] ?? "",
                        consoleToggleRequest: model.consoleToggleRequest,
                        connectionFileURL: connection.fileURL,
                        transport: model.transport,
                        status: model.connectionStatus,
                        autoFolderSharingEnabled: $model.autoFolderSharingEnabled,
                        autoResizeEnabled: $model.autoResizeEnabled,
                        hidpiResizeEnabled: $model.hidpiResizeEnabled,
                        sharedFolderURL: model.sharedFolderURL,
                        webdavStatusText: model.webdavStatusText,
                        webdavActive: model.webdavActive,
                        vvDeletionError: model.vvDeletionError,
                        onChooseSharedFolder: { model.chooseSharedFolder() },
                        onConnected: { token in model.handleSpiceConnected(token: token) },
                        onWebDAVStatus: { model.updateWebDAVStatus($0) },
                        onRetryDeleteVV: { model.retryDeleteConnectionFile() },
                        onDismissVVError: { model.vvDeletionError = nil },
                        onClose: {
                            model.disconnect()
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
        .defaultSize(width: 1180, height: 760)
        .windowResizability(.contentMinSize)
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
                Divider()
                Toggle("自适应窗口分辨率", isOn: $model.autoResizeEnabled)
                Toggle("Retina 高清分辨率 (2x)", isOn: $model.hidpiResizeEnabled)
                    .disabled(!model.autoResizeEnabled)
                Divider()
                Toggle("自动共享文件夹", isOn: $model.autoFolderSharingEnabled)
                Button("选择共享文件夹…") {
                    model.chooseSharedFolder()
                }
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
                Toggle("自动共享文件夹", isOn: $model.autoFolderSharingEnabled)
                    .toggleStyle(.checkbox)
                Spacer()
                Label(model.sharedFolderURL.lastPathComponent, systemImage: "folder")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(model.sharedFolderURL.path)
                Button("更改…") {
                    model.chooseSharedFolder()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 10))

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
    let title: String
    let connectionToken: String
    let serverEndpoint: String
    let password: String
    let consoleToggleRequest: Int
    let connectionFileURL: URL
    let transport: SpiceDirectTransport?
    let status: String
    @Binding var autoFolderSharingEnabled: Bool
    @Binding var autoResizeEnabled: Bool
    @Binding var hidpiResizeEnabled: Bool
    let sharedFolderURL: URL
    let webdavStatusText: String
    let webdavActive: Bool
    let vvDeletionError: String?
    let onChooseSharedFolder: () -> Void
    let onConnected: (String) -> Void
    let onWebDAVStatus: ([String: Any]) -> Void
    let onRetryDeleteVV: () -> Void
    let onDismissVVError: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button("返回") { onClose() }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("断开并返回文件选择")
                Text(title).font(.headline).lineLimit(1)
                if !status.isEmpty {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer()
                HStack(spacing: 6) {
                    Circle()
                        .fill(webdavActive ? Color.green : (autoFolderSharingEnabled ? Color.orange : Color.secondary.opacity(0.4)))
                        .frame(width: 7, height: 7)
                    Button {
                        onChooseSharedFolder()
                    } label: {
                        Label(sharedFolderURL.lastPathComponent, systemImage: "folder")
                            .font(.caption)
                            .lineLimit(1)
                    }
                    .buttonStyle(.borderless)
                    .help("\(webdavStatusText)\n目录：\(sharedFolderURL.path)")
                    Toggle("共享", isOn: $autoFolderSharingEnabled)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .help("自动启用 SPICE 文件夹共享 (WebDAV)")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            if let vvDeletionError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(vvDeletionError)
                        .font(.caption)
                        .lineLimit(2)
                    Spacer()
                    Button("重试删除", action: onRetryDeleteVV)
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    Button {
                        onDismissVVError()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("关闭删除失败提示")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.14))
            }

            SpiceWebView(
                connectionToken: connectionToken,
                serverEndpoint: serverEndpoint,
                password: password,
                consoleToggleRequest: consoleToggleRequest,
                connectionFileURL: connectionFileURL,
                transport: transport,
                status: status,
                webdavEnabled: autoFolderSharingEnabled,
                autoResizeEnabled: autoResizeEnabled,
                hidpiResizeEnabled: hidpiResizeEnabled,
                onConnected: onConnected,
                onWebDAVStatus: onWebDAVStatus
            )
        }
    }
}

struct SpiceWebView: NSViewRepresentable {
    let connectionToken: String
    let serverEndpoint: String
    let password: String
    let consoleToggleRequest: Int
    let connectionFileURL: URL
    let transport: SpiceDirectTransport?
    let status: String
    let webdavEnabled: Bool
    let autoResizeEnabled: Bool
    let hidpiResizeEnabled: Bool
    let onConnected: (String) -> Void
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
            consoleToggleRequest: consoleToggleRequest,
            connectionFileURL: connectionFileURL,
            transport: transport,
            status: status,
            webdavEnabled: webdavEnabled,
            autoResizeEnabled: autoResizeEnabled,
            hidpiResizeEnabled: hidpiResizeEnabled,
            onConnected: onConnected,
            onWebDAVStatus: onWebDAVStatus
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
        configuration.userContentController.add(context.coordinator, name: "pveviewWebDAVStatus")
        configuration.userContentController.add(context.coordinator, name: "pveviewDirectSocket")
        configuration.userContentController.add(context.coordinator, name: "pveviewWebDAV")
        configuration.userContentController.addUserScript(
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
        if context.coordinator.consoleToggleRequest != consoleToggleRequest {
            context.coordinator.consoleToggleRequest = consoleToggleRequest
            context.coordinator.toggleConsole()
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
        var consoleToggleRequest: Int
        var connectionFileURL: URL
        var transport: SpiceDirectTransport?
        var status: String
        var webdavEnabled: Bool
        var autoResizeEnabled: Bool
        var hidpiResizeEnabled: Bool
        var onConnected: (String) -> Void
        var onWebDAVStatus: ([String: Any]) -> Void
        private var isReady = false
        private var pasteboardTimer: Timer?
        private var appActiveObserver: NSObjectProtocol?
        private var lastPasteboardChangeCount = NSPasteboard.general.changeCount
        private let inboundLock = NSLock()
        private var pendingInbound: [Int: Data] = [:]
        private var inboundDrainScheduled = false

        init(connectionToken: String, serverEndpoint: String, password: String, consoleToggleRequest: Int,
             connectionFileURL: URL, transport: SpiceDirectTransport?, status: String,
             webdavEnabled: Bool, autoResizeEnabled: Bool, hidpiResizeEnabled: Bool,
             onConnected: @escaping (String) -> Void,
             onWebDAVStatus: @escaping ([String: Any]) -> Void) {
            self.connectionToken = connectionToken
            self.serverEndpoint = serverEndpoint
            self.password = password
            self.consoleToggleRequest = consoleToggleRequest
            self.connectionFileURL = connectionFileURL
            self.transport = transport
            self.status = status
            self.webdavEnabled = webdavEnabled
            self.autoResizeEnabled = autoResizeEnabled
            self.hidpiResizeEnabled = hidpiResizeEnabled
            self.onConnected = onConnected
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
                        in: .defaultClient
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
                        in: .defaultClient
                    )
                }
            case .error(let channelID, let message):
                DispatchQueue.main.async { [weak self] in
                    self?.webView?.callAsyncJavaScript(
                        "window.__pveviewDirectEvent && window.__pveviewDirectEvent(id, 'error', msg);",
                        arguments: ["id": channelID, "msg": message],
                        in: nil,
                        in: .defaultClient
                    )
                }
            case .close(let channelID):
                DispatchQueue.main.async { [weak self] in
                    self?.drainInboundData()
                    self?.webView?.callAsyncJavaScript(
                        "window.__pveviewDirectEvent && window.__pveviewDirectEvent(id, 'close', '');",
                        arguments: ["id": channelID],
                        in: nil,
                        in: .defaultClient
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
                    in: .defaultClient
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
            webView.evaluateJavaScript("document.getElementById('status').textContent = \(Self.json(error.localizedDescription));")
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            webView.evaluateJavaScript("document.getElementById('status').textContent = \(Self.json(error.localizedDescription));")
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
                Task { @MainActor in
                    self.onConnected(token)
                }
            case "pveviewWebDAVStatus":
                if let info = message.body as? [String: Any] {
                    Task { @MainActor in
                        self.onWebDAVStatus(info)
                    }
                }
            default:
                webView?.evaluateJavaScript("document.getElementById('status').textContent = \(Self.json("客户端脚本错误：\(message.body)"));")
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

        private func checkHostClipboard(force: Bool) {
            let pasteboard = NSPasteboard.general
            if !force, pasteboard.changeCount == lastPasteboardChangeCount { return }
            lastPasteboardChangeCount = pasteboard.changeCount
            guard isReady, let webView else { return }
            guard pasteboard.string(forType: .string) != nil else { return }
            webView.evaluateJavaScript("window.spice_connection && window.spice_connection.send_clipboard_grab();")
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
