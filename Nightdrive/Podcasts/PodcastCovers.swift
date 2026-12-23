import ImageIO
import UIKit
import UniformTypeIdentifiers

/// The podcasts' pictures on this device: made small (Apple asks for 3000 × 3000, a row shows 54 points) and kept, so they
/// show with no network too. The page has them from the app (`/api/podcasts/cover?of=ADDRESS`), never from the podcast's
/// host, as its Content-Security-Policy has it.
actor PodcastCovers {
    static let shared = PodcastCovers()
    static let side = 640                               // pixels: Now playing's on a phone
    private static let again: TimeInterval = 6 * 3600   // before one that failed is asked for again
    private var coming: [String: Task<Data?, Never>] = [:]
    private var failed: [String: Date] = [:]

    private static let folder: URL = {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Podcast covers", isDirectory: true)
    }()

    /// The picture as a JPEG, or nil when there is none to show
    func cover(_ address: String, local: Bool) async -> Data? {
        let file = Self.folder.appendingPathComponent(PodcastAddress.hash(address) + ".jpg")
        if let kept = HubFolder.read(file) { return kept }
        if let at = failed[address], Date().timeIntervalSince(at) < Self.again { return nil }
        if let task = coming[address] { return await task.value }
        let task = Task<Data?, Never> {
            do {
                let data = try await PodcastNet.data(address, limit: PodcastNet.pictureMax, local: local)
                guard let small = Self.small(data) else { return Data() }
                try? HubFolder.write(file, small)
                return small
            } catch {
                return PodcastNet.problem(error).offline ? nil : Data()
            }
        }
        coming[address] = task
        let got = await task.value
        coming[address] = nil
        if got?.isEmpty == true { failed[address] = Date() }     // not a picture: nil is no network, asked for again
        return got?.isEmpty == true ? nil : got
    }

    private static func small(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let to = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(to, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(to) ? out as Data : nil
    }
}
