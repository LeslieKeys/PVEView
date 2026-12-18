import Foundation

public struct VVConnection: Identifiable {
    public static let maxFileSizeBytes = 1 * 1024 * 1024 // 1 MB

    public let id = UUID()
    public let fileURL: URL
    public let sections: [String: [String: String]]

    public init(fileURL: URL, sections: [String: [String: String]]) {
        self.fileURL = fileURL
        self.sections = sections
    }

    public var title: String {
        sections["virt-viewer"]?["title"] ?? fileURL.deletingPathExtension().lastPathComponent
    }

    public var host: String {
        sections["virt-viewer"]?["host"] ?? "未知主机"
    }

    public var port: String {
        sections["virt-viewer"]?["port"] ?? sections["virt-viewer"]?["tls-port"] ?? "未指定"
    }

    public var proxy: String? { sections["virt-viewer"]?["proxy"] }

    public var target: String {
        let host = sections["virt-viewer"]?["host"] ?? ""
        let targetPort = sections["virt-viewer"]?["tls-port"] ?? sections["virt-viewer"]?["port"] ?? ""
        return targetPort.isEmpty ? host : "\(host):\(targetPort)"
    }

    public var tlsPort: String { sections["virt-viewer"]?["tls-port"] ?? "" }

    public var certificateAuthority: String? {
        sections["virt-viewer"]?["ca"]?.replacingOccurrences(of: "\\n", with: "\n")
    }

    public var hostSubject: String? { sections["virt-viewer"]?["host-subject"] }

    public var shouldDeleteFile: Bool {
        sections["virt-viewer"]?["delete-this-file"] != "0"
    }

    public static func load(from url: URL) throws -> VVConnection {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        if let fileSize = (attrs[.size] as? NSNumber)?.intValue, fileSize > maxFileSizeBytes {
            throw VVError.fileTooLarge
        }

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

public enum VVError: LocalizedError, Equatable {
    case invalidFile
    case fileTooLarge
    case invalidProxy
    case proxyFailure(String)

    public var errorDescription: String? {
        switch self {
        case .invalidFile:
            return "这个文件缺少有效的 SPICE 主机或端口信息。请从 Proxmox VE 控制台重新下载 .vv 文件。"
        case .fileTooLarge:
            return "这个 .vv 文件体积超过 1 MB，已拒绝读取。"
        case .invalidProxy:
            return "这个 .vv 文件缺少有效的 PVE HTTP 代理或 TLS 端口。请从 Proxmox VE 重新下载连接文件。"
        case .proxyFailure(let message):
            return "PVE SPICE 连接失败：\(message)"
        }
    }
}
