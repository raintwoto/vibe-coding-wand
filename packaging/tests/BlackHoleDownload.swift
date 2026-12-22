// Run manually with BlackHoleInstaller.swift. Downloads into a disposable
// directory, without launching Installer or changing any audio devices.
import Foundation

@main struct BlackHoleDownloadTest {
    static func main() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        let existing = dir.appendingPathComponent(BlackHoleInstaller.source.lastPathComponent)
        let sample = Data("not a package".utf8)
        try sample.write(to: existing)
        do {
            _ = try BlackHoleInstaller.saveVerified(package: existing, to: dir)
            fatalError("Bad checksum accepted")
        } catch BlackHoleInstaller.Failure.invalid {}
        let downloaded = try await BlackHoleInstaller.download(to: dir)
        precondition(downloaded != existing && downloaded.pathExtension == "pkg")
        let previous = try Data(contentsOf: existing)
        precondition(previous == sample)
        let check = Process()
        check.executableURL = URL(fileURLWithPath: "/usr/sbin/pkgutil")
        check.arguments = ["--check-signature", downloaded.path]
        try check.run()
        check.waitUntilExit()
        precondition(check.terminationStatus == 0)
        print("Verified download, bad checksum rejection and existing file preservation")
    }
}
