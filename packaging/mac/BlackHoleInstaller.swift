import Foundation
import CryptoKit

enum BlackHoleInstaller {
    static let source = URL(string: "https://existential.audio/downloads/BlackHole2ch-0.7.1.pkg")!
    // Update the version and digest together after checking the signed package.
    private static let expected = "57b540f27a3e29c37e310e01bee0fdfab76733087e47f997ef9dccf851400dcf"

    enum Failure: LocalizedError {
        case unavailable, invalid
        var errorDescription: String? {
            switch self {
            case .unavailable: return "无法下载 BlackHole 2ch，请检查网络后重试。"
            case .invalid: return "BlackHole 安装包校验失败，未打开文件。请检查 VibeWand 更新。"
            }
        }
    }

    static func download(to folder: URL) async throws -> URL {
        let request = URLRequest(url: source, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
        let (temporary, response) = try await URLSession.shared.download(for: request)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https" else { throw Failure.unavailable }
        return try saveVerified(package: temporary, to: folder)
    }

    static func saveVerified(package: URL, to folder: URL) throws -> URL {
        let data = try Data(contentsOf: package)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard hash == expected else { throw Failure.invalid }
        // Never overwrite or launch an unrelated package already in Downloads.
        let original = folder.appendingPathComponent(source.lastPathComponent)
        let destination = FileManager.default.fileExists(atPath: original.path)
            ? folder.appendingPathComponent("BlackHole2ch-0.7.1-\(UUID().uuidString.prefix(8)).pkg")
            : original
        try FileManager.default.copyItem(at: package, to: destination)
        return destination
    }
}
