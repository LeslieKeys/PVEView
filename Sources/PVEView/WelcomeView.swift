import PVEViewCore
import SwiftUI
import UniformTypeIdentifiers

struct WelcomeView: View {
    @ObservedObject var model: AppModel
    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 16)

            VStack(spacing: 22) {
                headerSection
                connectionArea
                settingsCard

                if let error = model.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.center)
                }

                actionBar

                if let message = model.defaultAppMessage {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                Text("直连 Proxmox VE SPICE 服务器，连接凭据仅保存在内存中，连接成功后自动清理 .vv 文件。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, 36)
            .padding(.vertical, 28)

            Spacer(minLength: 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle("PVEView")
        .navigationSubtitle("Proxmox VE SPICE 远程桌面")
        .onDrop(of: [UTType.fileURL], isTargeted: $isDropTargeted, perform: acceptDrop)
    }

    private var headerSection: some View {
        VStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.accentColor.opacity(0.22), Color.orange.opacity(0.14)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 60, height: 60)
                Image(systemName: "display.2")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            }
            Text("PVEView")
                .font(.system(size: 26, weight: .bold, design: .rounded))
            Text("打开 Proxmox VE 下载的 .vv 连接文件以直连远程桌面")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var connectionArea: some View {
        if let connection = model.connection {
            connectionCard(connection)
        } else {
            dropTarget
        }
    }

    private var dropTarget: some View {
        VStack(spacing: 10) {
            Image(systemName: "arrow.down.doc")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(isDropTargeted ? Color.accentColor : .secondary)
            Text("将 .vv 连接文件拖放至此")
                .font(.headline)
                .foregroundStyle(isDropTargeted ? Color.accentColor : .primary)
            Text("或按 ⌘O 选择文件，双击浏览器下载的 .vv 也会自动唤醒")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 148)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isDropTargeted ? Color.accentColor.opacity(0.1) : Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.22),
                    style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1, dash: [6, 4])
                )
        )
        .animation(.easeInOut(duration: 0.15), value: isDropTargeted)
    }

    private func connectionCard(_ connection: VVConnection) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "desktopcomputer")
                    .foregroundStyle(Color.accentColor)
                Text(connection.title)
                    .font(.headline)
                    .lineLimit(1)
            }
            HStack(spacing: 18) {
                Label(connection.host, systemImage: "network")
                Label(connection.port, systemImage: "lock.shield")
            }
            .font(.callout.monospaced())
            .foregroundStyle(.secondary)
            Text(connection.fileURL.lastPathComponent)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 148)
        .padding(.horizontal, 18)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.secondary.opacity(0.18), lineWidth: 1)
        )
    }

    private var settingsCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Label("自动文件夹共享", systemImage: "folder.badge.person.crop")
                    .font(.callout)
                Spacer()
                Button {
                    model.chooseSharedFolder()
                } label: {
                    Text(model.sharedFolderURL.lastPathComponent)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("当前共享目录：\(model.sharedFolderURL.path)")

                Toggle("", isOn: $model.autoFolderSharingEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider().padding(.leading, 14)

            HStack(spacing: 10) {
                Label("自适应窗口分辨率", systemImage: "arrow.up.left.and.arrow.down.right")
                    .font(.callout)
                Spacer()
                if model.autoResizeEnabled {
                    Toggle("Retina 2x", isOn: $model.hidpiResizeEnabled)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Toggle("", isOn: $model.autoResizeEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.secondary.opacity(0.15), lineWidth: 1)
        )
    }

    private var actionBar: some View {
        HStack(spacing: 10) {
            Button("选择 .vv 文件…") {
                model.chooseVVFile()
            }
            .buttonStyle(.bordered)
            .controlSize(.large)

            if !model.isDefaultVVHandler {
                Button("设为 .vv 默认应用") {
                    model.registerAsVVHandler()
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }

            if model.connection != nil {
                Button {
                    model.launch()
                } label: {
                    Label("连接桌面", systemImage: "arrow.up.right.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(model.isLaunching)
            }
        }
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
