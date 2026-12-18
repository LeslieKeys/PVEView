<div align="center">

# PVEView

### 面向 Proxmox VE 的 macOS 原生 SPICE 远程桌面客户端

[![平台](https://img.shields.io/badge/平台-macOS%2013%2B-black?style=flat-square&logo=apple)](https://www.apple.com/macos/)
[![Swift](https://img.shields.io/badge/Swift-6.4%2B-orange?style=flat-square&logo=swift&logoColor=white)](https://swift.org/)
[![许可证](https://img.shields.io/badge/许可证-LGPL--2.1%2B-blue?style=flat-square)](LICENSE)
[![架构](https://img.shields.io/badge/架构-Apple%20芯片%20%7C%20Intel-lightgrey?style=flat-square)](#安装)

[English](README.md) · [简体中文](README_CN.md) · [下载版本](https://github.com/LeslieKeys/PVEView/releases) · [反馈问题](https://github.com/LeslieKeys/PVEView/issues)

</div>

---

## ✨ 项目简介

PVEView 可以直接打开从 Proxmox VE 下载的 SPICE `.vv` 连接文件，通过 SwiftNIO + NIOSSL 直连远端 PVE/SPICE 服务器并在 macOS 原生窗口中呈现远程桌面（不再监听任何本机 `127.0.0.1` 代理端口，无需安装 Homebrew 软件包或独立的 `virt-viewer`）。

可从 Finder、浏览器下载列表或应用内打开 `.vv` 文件。远程显示初始化成功后，PVEView 会删除本次连接文件，因为文件中含有短时访问票据。

## 🚀 功能特性

- **直接连接 `.vv` 文件并自动清理** —— 支持打开、拖放，也可将 PVEView 设为 `.vv` 文件的默认应用。SPICE 会话认证或显示就绪后自动删除本次 `.vv` 连接文件（若直接删除受限则回退移至废纸篓，并在顶部栏提示重试）。
- **自动 SPICE 文件夹共享（WebDAV）** —— 内置原生 RFC 4918 WebDAV 服务器并通过 SPICE WebDAV 通道（`org.spice-space.webdav.0`）自动桥接。连接后自动将选定的 macOS 目录（默认 `~/Public`）共享至安装了 `spice-webdavd` 的 Windows / Linux 虚拟机，支持在顶部栏和菜单栏实时开关共享或切换目录。
- **原生剪贴板透明同步** —— 通过 SPICE Agent 通道双向共享 macOS 剪贴板与虚拟机剪贴板中的纯文本。Agent 就绪后会发送主机当前剪贴板；连接期间主机剪贴板变化和虚拟机剪贴板更新均会同步。
- **TLS 证书验证** —— 使用连接文件提供的 CA 和主机身份验证 PVE 代理服务器证书。
- **桌面集成** —— 支持键盘鼠标输入、音频播放、Retina 显示和虚拟机分辨率调整。
- **虚拟机文件传输** —— 通过 SPICE Agent 向支持的虚拟机发送选定文件。
- **DMG 安装包** —— 分别提供 Apple 芯片（`arm64`）和 Intel（`x86_64`）原生版本，支持拖入「应用程序」安装。

剪贴板、文件传输和动态分辨率需要虚拟机安装兼容的 SPICE Agent。自动文件夹共享需要在 Proxmox VE 虚拟机的 **选项 → SPICE Enhancements** 中启用 **Folder sharing**，并在虚拟机内运行 `spice-webdavd`（Windows 可直接安装 Proxmox/SPICE Guest Tools）。

## 📦 安装

从 [GitHub Releases](https://github.com/LeslieKeys/PVEView/releases) 下载对应架构的磁盘映像：

| Mac 类型 | 安装包 |
| --- | --- |
| Apple 芯片（M1/M2/M3/M4） | `PVEView-1.0.6-macOS-arm64.dmg` |
| Intel | `PVEView-1.0.6-macOS-x86_64.dmg` |

打开 DMG，将 **PVEView** 拖到「应用程序」文件夹。首次启动后，在应用中选择「**设为 .vv 默认应用**」，即可关联连接文件。随后从 Proxmox 或浏览器下载列表打开最新的 `.vv` 文件。

> 未使用 Apple Developer ID 签名和公证的 DMG 采用临时签名，macOS 首次打开时可能显示安全提示。

## ✅ 系统要求

- macOS 13 或更新版本。
- 从 Proxmox VE 下载的有效 SPICE `.vv` 连接文件。连接票据会过期，需要时请重新下载。
- 剪贴板同步、文件传输和动态分辨率需要虚拟机安装兼容的 SPICE Agent。Windows 虚拟机可安装新版 Proxmox/SPICE Guest Tools。

## 🔐 隐私与安全

PVEView 只从用户选择的 `.vv` 文件读取连接凭据和 TLS 参数。本机临时 WebSocket 监听器仅绑定回环接口；发往上游的连接通过配置的 PVE 代理建立，并验证 TLS 证书。远程显示初始化后，应用会删除本次 `.vv` 文件。

剪贴板内容仅在 SPICE 会话进行期间，在本机剪贴板与已连接虚拟机之间传输。PVEView 不保存剪贴板历史，也不会将剪贴板数据上传到 PVEView 服务。请勿分享 `.vv` 文件，其中包含短时连接凭据。

## 🛠️ 从源码构建

安装 Xcode Command Line Tools 和 Swift 6.4 或更新版本，然后构建并运行：

```sh
git clone https://github.com/LeslieKeys/PVEView.git
cd PVEView
swift build
./scripts/build-app.sh
open dist/PVEView.app
```

构建两个架构的 DMG 安装包并验证校验和：

```sh
./scripts/build-release.sh
shasum -a 256 -c dist/SHA256SUMS.txt
```

打包脚本会生成 `dist/PVEView-1.0.6-macOS-arm64.dmg`、`dist/PVEView-1.0.6-macOS-x86_64.dmg` 和 `dist/SHA256SUMS.txt`。可通过 `PVEVIEW_VERSION=1.0.7 ./scripts/build-release.sh` 指定其他版本。脚本按 `Package.resolved` 构建 Swift 依赖，并创建本地 Python 虚拟环境安装 `ds-store` 与 `mac-alias`，用于设置 Finder 安装窗口布局。

如需 Developer ID 签名和公证，请设置 `DEVELOPER_ID_APPLICATION` 为 Developer ID Application 身份，并将 `NOTARY_PROFILE` 设为 `notarytool` 的钥匙串配置名称。

## 🤝 参与贡献

欢迎提交 Issue 和 Pull Request。反馈连接问题时，请提供 macOS 版本、Mac 芯片架构、虚拟机操作系统及不含敏感信息的错误文本。**请勿附上 `.vv` 文件、连接票据、私钥证书或包含凭据的截图。**

## 📄 许可证

PVEView 原创源码采用 [LGPL-2.1-or-later](LICENSE) 许可证。应用内置的 spice-html5 客户端采用 LGPL-3.0-or-later；其源码和许可证文本均包含在仓库和应用程序中。其他依赖和打包工具的信息请参阅[第三方声明](THIRD_PARTY_NOTICES.md)。
