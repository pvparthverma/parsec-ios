import CryptoKit
import Observation
import UIKit

/// The last thing seen on each computer, shown in the list.
///
/// These are pictures of somebody's desktop, so they're encrypted while the
/// device is locked, left out of backups, and deleted on sign-out.
@MainActor @Observable
final class PreviewStore {
    struct Preview {
        let image: UIImage
        let date: Date
    }

    private static let width: CGFloat = 800

    private var previews: [String: Preview] = [:]
    @ObservationIgnored private var checked: Set<String> = []
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let context = CIContext(options: [.cacheIntermediates: false])

    init() {
        var folder = URL.applicationSupportDirectory.appending(path: "Previews", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        self.folder = folder
    }

    func preview(for computerID: String) -> Preview? { previews[computerID] }

    func load(_ computerID: String) async {
        guard checked.insert(computerID).inserted, previews[computerID] == nil else { return }
        let url = file(for: computerID)
        let loaded = await Task.detached { () -> (UIImage, Date)? in
            guard let data = try? Data(contentsOf: url), let image = UIImage(data: data)?.preparingForDisplay() else { return nil }
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return (image, date ?? .now)
        }.value
        if let loaded, previews[computerID] == nil { previews[computerID] = Preview(image: loaded.0, date: loaded.1) }
    }

    func save(_ picture: CVPixelBuffer, for computerID: String) {
        let source = CIImage(cvPixelBuffer: picture)
        guard source.extent.width > 0 else { return }
        let scale = min(1, Self.width / source.extent.width)
        let small = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let rendered = context.createCGImage(small, from: small.extent.integral) else { return }
        let image = UIImage(cgImage: rendered)
        previews[computerID] = Preview(image: image, date: .now)
        let url = file(for: computerID)
        Task.detached(priority: .utility) {
            try? image.jpegData(compressionQuality: 0.8)?.write(to: url, options: [.atomic, .completeFileProtection])
        }
    }

    func remove(_ computerID: String) {
        previews[computerID] = nil
        try? FileManager.default.removeItem(at: file(for: computerID))
    }

    func removeAll() {
        previews.removeAll()
        checked.removeAll()
        for url in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Hashed, so a server-provided ID can't choose where the file goes.
    private func file(for computerID: String) -> URL {
        let name = SHA256.hash(data: Data(computerID.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: name + ".jpg")
    }
}
