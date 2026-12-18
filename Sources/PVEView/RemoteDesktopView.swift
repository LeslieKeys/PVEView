import PVEViewCore
import SwiftUI

struct RemoteDesktopView: View {
    @ObservedObject var model: AppModel
    let connection: VVConnection

    var body: some View {
        VStack(spacing: 0) {
            if let sessionError = model.sessionError {
                alertBanner(
                    icon: "wifi.exclamationmark",
                    color: .red,
                    message: "连接异常：\(sessionError)",
                    actionTitle: "重试连接",
                    onAction: { model.sendCommand(.retryConnection) },
                    onDismiss: { model.sessionError = nil }
                )
            }

            if let vvError = model.vvDeletionError {
                alertBanner(
                    icon: "exclamationmark.triangle.fill",
                    color: .orange,
                    message: vvError,
                    actionTitle: "重试删除",
                    onAction: { model.retryDeleteConnectionFile() },
                    onDismiss: { model.vvDeletionError = nil }
                )
            }

            SpiceWebView(
                connectionToken: connection.id.uuidString,
                serverEndpoint: model.serverEndpoint,
                password: connection.sections["virt-viewer"]?["password"] ?? "",
                remoteCommand: model.remoteCommand,
                connectionFileURL: connection.fileURL,
                transport: model.transport,
                status: model.connectionStatus,
                webdavEnabled: model.autoFolderSharingEnabled,
                autoResizeEnabled: model.autoResizeEnabled,
                hidpiResizeEnabled: model.hidpiResizeEnabled,
                onConnected: { token in model.handleSpiceConnected(token: token) },
                onDisplaySize: { w, h, token in model.handleDisplaySize(width: w, height: h, token: token) },
                onSessionError: { msg, token in model.handleSessionError(message: msg, token: token) },
                onWebDAVStatus: { model.updateWebDAVStatus($0) }
            )
        }
        .navigationTitle(connection.title)
        .navigationSubtitle(model.windowSubtitle)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    model.disconnect()
                } label: {
                    Label("返回", systemImage: "chevron.left")
                }
                .help("断开当前 SPICE 会话并返回主界面")
                .accessibilityLabel("断开并返回文件选择")
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    model.sendCommand(.sendCtrlAltDel)
                } label: {
                    Label("Ctrl+Alt+Del", systemImage: "keyboard")
                }
                .help("向虚拟机发送 Ctrl+Alt+Del")

                Menu {
                    Toggle("自适应窗口分辨率", isOn: $model.autoResizeEnabled)
                    Toggle("Retina 高清分辨率 (2x)", isOn: $model.hidpiResizeEnabled)
                        .disabled(!model.autoResizeEnabled)
                    Divider()
                    Button("立即适配窗口尺寸") {
                        model.sendCommand(.refitDisplay)
                    }
                    Button("立即同步本机剪贴板") {
                        model.sendCommand(.syncClipboard)
                    }
                    Divider()
                    Button("重新连接") {
                        model.sendCommand(.retryConnection)
                    }
                } label: {
                    Label("显示与输入", systemImage: "display")
                }
                .help("分辨率、缩放与剪贴板控制")

                Menu {
                    Text(model.webdavStatusText)
                    Text("目录：\(model.sharedFolderURL.path)")
                    Divider()
                    Toggle("启用文件夹共享", isOn: $model.autoFolderSharingEnabled)
                    Toggle("只读模式", isOn: $model.sharedFolderReadOnly)
                        .disabled(!model.autoFolderSharingEnabled)
                    Divider()
                    Button("更改共享目录…") {
                        model.chooseSharedFolder()
                    }
                    Button("在 Finder 中打开") {
                        model.revealSharedFolderInFinder()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(model.webdavActive ? Color.green : (model.autoFolderSharingEnabled ? Color.orange : Color.secondary.opacity(0.45)))
                            .frame(width: 7, height: 7)
                        Image(systemName: "folder")
                        Text(model.sharedFolderURL.lastPathComponent)
                            .lineLimit(1)
                    }
                }
                .help("\(model.webdavStatusText)\n目录：\(model.sharedFolderURL.path)")

                Button {
                    model.sendCommand(.toggleConsole)
                } label: {
                    Label("日志控制台", systemImage: "terminal")
                }
                .help("显示/隐藏 SPICE 控制台日志 (⇧⌘`)")
            }
        }
    }

    private func alertBanner(
        icon: String,
        color: Color,
        message: String,
        actionTitle: String,
        onAction: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(color)
            Text(message)
                .font(.caption)
                .lineLimit(2)
            Spacer()
            Button(actionTitle, action: onAction)
                .buttonStyle(.bordered)
                .controlSize(.mini)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption2)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(color.opacity(0.14))
    }
}
