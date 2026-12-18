import SwiftUI

@main
struct PVEViewApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("PVEView", id: "main") {
            Group {
                if model.showClient, let connection = model.connection {
                    RemoteDesktopView(model: model, connection: connection)
                } else {
                    WelcomeView(model: model)
                }
            }
            .frame(minWidth: 560, minHeight: 460)
            .onAppear {
                appDelegate.model = model
                model.refreshDefaultVVHandler()
            }
        }
        .defaultSize(width: 1180, height: 760)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("打开 .vv 文件…") {
                    model.chooseVVFile()
                }
                .keyboardShortcut("o", modifiers: .command)

                Divider()

                Button("重新连接") {
                    model.sendCommand(.retryConnection)
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!model.showClient)

                Button("断开并返回") {
                    model.disconnect()
                }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(!model.showClient)
            }

            CommandMenu("显示") {
                Toggle("自适应窗口分辨率", isOn: $model.autoResizeEnabled)
                Toggle("Retina 高清分辨率 (2x)", isOn: $model.hidpiResizeEnabled)
                    .disabled(!model.autoResizeEnabled)
                Divider()
                Button("立即适配窗口尺寸") {
                    model.sendCommand(.refitDisplay)
                }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(!model.showClient)

                Button("显示/隐藏 SPICE 日志") {
                    model.sendCommand(.toggleConsole)
                }
                .keyboardShortcut("`", modifiers: [.command, .shift])
                .disabled(!model.showClient)
            }

            CommandMenu("远程桌面") {
                Button("发送 Ctrl+Alt+Del") {
                    model.sendCommand(.sendCtrlAltDel)
                }
                .disabled(!model.showClient)

                Button("同步本机剪贴板到虚拟机") {
                    model.sendCommand(.syncClipboard)
                }
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .disabled(!model.showClient)

                Divider()

                Toggle("自动共享文件夹", isOn: $model.autoFolderSharingEnabled)
                Toggle("只读共享模式", isOn: $model.sharedFolderReadOnly)
                    .disabled(!model.autoFolderSharingEnabled)

                Button("选择共享文件夹…") {
                    model.chooseSharedFolder()
                }

                Button("在 Finder 中打开共享文件夹") {
                    model.revealSharedFolderInFinder()
                }
            }
        }
    }
}
