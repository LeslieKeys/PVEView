import AppKit
import CoreServices
import Foundation
import PVEViewCore
import UniformTypeIdentifiers

enum RemoteCommandAction: Equatable {
    case toggleConsole
    case sendCtrlAltDel
    case refitDisplay
    case syncClipboard
    case retryConnection
}

struct RemoteCommandRequest: Equatable {
    let id = UUID()
    let action: RemoteCommandAction
}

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
    @Published var displayResolutionText: String?
    @Published var sessionError: String?
    @Published var defaultAppMessage: String?
    @Published var isDefaultVVHandler = false
    @Published var remoteCommand: RemoteCommandRequest?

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

    var transport: SpiceDirectTransport?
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

    var windowSubtitle: String {
        if let displayResolutionText {
            return "\(displayResolutionText) · SPICE 直连"
        }
        return connectionStatus
    }

    init() {
        let defaults = UserDefaults.standard
        self.autoFolderSharingEnabled = defaults.object(forKey: DefaultsKey.autoFolderSharing) == nil
            ? true
            : defaults.bool(forKey: DefaultsKey.autoFolderSharing)

        let defaultFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Public")
        if let savedPath = defaults.string(forKey: DefaultsKey.sharedFolderPath), !savedPath.isEmpty {
            let savedURL = URL(fileURLWithPath: savedPath).standardizedFileURL
            self.sharedFolderURL = FileManager.default.fileExists(atPath: savedURL.path) ? savedURL : defaultFolder
        } else {
            self.sharedFolderURL = defaultFolder
        }

        self.sharedFolderReadOnly = defaults.bool(forKey: DefaultsKey.sharedFolderReadOnly)
        self.autoResizeEnabled = defaults.object(forKey: DefaultsKey.autoResize) == nil
            ? true
            : defaults.bool(forKey: DefaultsKey.autoResize)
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
            sessionError = nil
            displayResolutionText = nil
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
        sessionError = nil
        displayResolutionText = nil
        do {
            if autoFolderSharingEnabled {
                ensureSharedFolderExistsIfDefault()
            }
            let newTransport = try SpiceDirectTransport(connection: connection, sharedFolderConfig: sharedFolderConfig)
            self.transport = newTransport
            self.serverEndpoint = "spice://\(connection.target)"
            self.connectionStatus = "正在直连 \(newTransport.displayEndpoint)…"
            newTransport.onStatus = { [weak self] status in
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

    func sendCommand(_ action: RemoteCommandAction) {
        if action == .retryConnection {
            sessionError = nil
            displayResolutionText = nil
            connectionStatus = "正在重新连接…"
        }
        remoteCommand = RemoteCommandRequest(action: action)
    }

    func chooseVVFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText]
        panel.allowsOtherFileTypes = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "打开连接"
        if panel.runModal() == .OK, let url = panel.url {
            open(url)
        }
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

    func revealSharedFolderInFinder() {
        NSWorkspace.shared.open(sharedFolderURL)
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
                    self?.defaultAppMessage = "已将 PVEView 设为 .vv 默认应用。"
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

    func handleSpiceConnected(token: String) {
        guard let connection, connection.id.uuidString == token else { return }
        sessionError = nil
        deleteConnectionFile(connection.fileURL, shouldDelete: connection.shouldDeleteFile)
    }

    func handleDisplaySize(width: Int, height: Int, token: String) {
        guard let connection, connection.id.uuidString == token else { return }
        displayResolutionText = "\(width)×\(height)"
    }

    func handleSessionError(message: String, token: String) {
        guard let connection, connection.id.uuidString == token else { return }
        sessionError = message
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

    func disconnect() {
        transport?.stop()
        transport = nil
        showClient = false
        isLaunching = false
        connection = nil
        lastOpenedFile = nil
        vvDeletionError = nil
        sessionError = nil
        displayResolutionText = nil
        webdavActive = false
        webdavStatusText = autoFolderSharingEnabled ? "等待共享通道…" : "文件夹共享已关闭"
        connectionStatus = "等待连接…"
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
