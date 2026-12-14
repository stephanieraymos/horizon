import SwiftUI
import os

/// Image loading for Horizon. EVERY remote image MUST go through this — never
/// use bare `AsyncImage`, which keeps no disk cache and re-downloads on each
/// appearance/scroll. That pattern is what blew through Supabase egress in the
/// sibling app.
///
/// Two cache layers: an in-memory `NSCache` (same URL rendered twice = zero
/// network) and the shared on-disk `URLCache` configured at app launch
/// (`returnCacheDataElseLoad`, so a previously fetched object never re-egresses).
///
/// IMPORTANT: pass a STABLE url. Supabase *signed* URLs carry a rotating token,
/// so a fresh signed URL every render defeats both caches. A stored public URL
/// into the private `fam-memories` bucket is fine to pass: it is only an
/// identifier, and the loaders sign it and cache the bytes by bucket + path.
enum HorizonImageLoader {
    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.urlCache = URLCache.shared
        return URLSession(configuration: config)
    }()

    // NSCache is internally thread-safe; the type just isn't marked Sendable.
    nonisolated(unsafe) static let memory: NSCache<NSURL, UIImage> = {
        let c = NSCache<NSURL, UIImage>()
        c.countLimit = 300
        return c
    }()

    /// Call once at app launch to give the shared disk cache real capacity
    /// (the default is far too small to hold photos across sessions).
    static func configureSharedCache() {
        URLCache.shared = URLCache(memoryCapacity: 50_000_000,   // 50 MB
                                   diskCapacity: 500_000_000,    // 500 MB
                                   directory: nil)
    }

    /// Loads a cover image (http URL or private Storage path) as a UIImage via
    /// the same caches the cached-image views use. For focal-point framing where
    /// the raw pixels are needed.
    static func loadCover(_ cover: String) async -> UIImage? {
        if let ref = StorageObjectRef.famMemories(cover) {
            // A family photo used as a cover: that bucket is private, so sign it.
            return await cachedStorageImage(path: ref.path, bucket: ref.bucket,
                                            version: StorageObjectRef.versionTag(cover))
        } else if cover.hasPrefix("http") {
            guard let url = URL(string: cover) else { return nil }
            if let c = memory.object(forKey: url as NSURL) { return c }
            let startedAt = purgeCount
            guard let (data, _) = try? await session.data(from: url), let ui = UIImage(data: data) else { return nil }
            guard purgeCount == startedAt else { return nil }
            memory.setObject(ui, forKey: url as NSURL)
            return ui
        } else {
            return await cachedStorageImage(path: cover)
        }
    }

    // MARK: Account change

    /// Bumped by every purge. A fetch that started before a purge must not put the
    /// old account's image back into a cache after it.
    private static let purges = OSAllocatedUnfairLock(initialState: 0)
    static var purgeCount: Int { purges.withLock { $0 } }

    /// Sign-out or a different account (`RootView.resetForAccountChange`, horizon#2):
    /// no cache may keep the previous account's photos, which are private Storage
    /// objects. Empties the memory cache, the path-keyed disk cache and the shared
    /// URL cache (http covers), and forgets in-flight joins.
    static func purgeForAccountChange() {
        purges.withLock { $0 += 1 }
        memory.removeAllObjects()
        let fm = FileManager.default
        if let files = try? fm.contentsOfDirectory(at: diskDir, includingPropertiesForKeys: nil) {
            for file in files { try? fm.removeItem(at: file) }
        }
        URLCache.shared.removeAllCachedResponses()
        Task { await InFlightLoads.shared.forgetAll() }
    }

    // MARK: Private-object disk cache (keyed by stable storage path)

    private static let diskDir: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("horizon-img", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// Internal (not private) so tests can check a purge empties it.
    static func diskURL(forPath path: String) -> URL {
        diskDir.appendingPathComponent(path.replacingOccurrences(of: "/", with: "_"))
    }

    /// Memory → disk → network fetch for a private Storage object, keyed by its
    /// stable bucket + PATH (signed URLs rotate, so we never key on the URL).
    /// Result: one network fetch per object across app launches, not once per
    /// launch — the egress win. iOS purges the Caches dir under storage pressure.
    ///
    /// `bucket` defaults to `trip-docs`, whose keys and disk files are unchanged.
    /// `version` is a stored URL's `?t=` tag; it joins the key so an object
    /// re-uploaded at the same path is fetched again.
    static func cachedStorageImage(path: String, bucket: String = StorageService.bucket,
                                   version: String? = nil) async -> UIImage? {
        let isTripDocs = bucket == StorageService.bucket && version == nil
        let safeVersion = version.flatMap { $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) }
        let keyString: String
        if isTripDocs {
            keyString = "trip-docs:///\(path)"
        } else {
            // Parsed paths are percent-decoded; re-encode so the key is a valid URL.
            let encodedPath = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
            let tag = safeVersion.map { "?t=\($0)" } ?? ""
            keyString = "\(bucket):///\(encodedPath)\(tag)"
        }
        guard let key = NSURL(string: keyString) else { return nil }
        if let mem = memory.object(forKey: key) { return mem }
        let file = isTripDocs
            ? diskURL(forPath: path)
            : diskURL(forPath: "\(bucket)/\(path)" + (safeVersion.map { "_t\($0)" } ?? ""))
        // Several views asking for the same cover at once (the banner, Adjust
        // Cover's preview and its own measuring load) share ONE signed URL and
        // ONE download instead of each paying egress for it.
        return await InFlightLoads.shared.load(key.absoluteString ?? path) {
            await fetchStorageImage(path: path, bucket: bucket, key: key, file: file)
        }
    }

    private static func fetchStorageImage(path: String, bucket: String, key: NSURL,
                                          file: URL) async -> UIImage? {
        if let mem = memory.object(forKey: key) { return mem }
        if let data = try? Data(contentsOf: file), let ui = UIImage(data: data) {
            memory.setObject(ui, forKey: key)
            return ui
        }
        let startedAt = purgeCount
        do {
            let url = try await StorageService.signedURL(bucket: bucket, path: path)
            let (data, _) = try await session.data(from: url)
            guard let ui = UIImage(data: data) else { return nil }
            // A purge landed while this was on the wire: the image belongs to the
            // account that just left, so it is neither cached nor shown.
            guard purgeCount == startedAt else { return nil }
            memory.setObject(ui, forKey: key)
            try? data.write(to: file, options: .atomic)
            return ui
        } catch { return nil }
    }
}

/// Joins concurrent loads of the same storage object (bucket + path) onto one task.
private actor InFlightLoads {
    static let shared = InFlightLoads()
    private var tasks: [String: Task<UIImage?, Never>] = [:]

    func load(_ path: String, _ work: @escaping @Sendable () async -> UIImage?) async -> UIImage? {
        if let running = tasks[path] { return await running.value }
        let task = Task { await work() }
        tasks[path] = task
        let image = await task.value
        if tasks[path] == task { tasks[path] = nil }
        return image
    }

    /// After a purge a new load must not join a fetch made for the old account.
    func forgetAll() { tasks.removeAll() }
}

/// Cover image rendered aspect-fill, positioned to a focal point (0..1) so the
/// banner can be re-framed without re-cropping the source.
struct AdjustableCoverImage<Placeholder: View>: View {
    let cover: String?
    var focus: UnitPoint = .center
    @ViewBuilder var placeholder: () -> Placeholder

    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geo in
            if let image {
                let l = Self.layout(imageSize: image.size, frame: geo.size, focus: focus)
                Image(uiImage: image).resizable()
                    .frame(width: l.size.width, height: l.size.height)
                    .offset(x: l.offset.x, y: l.offset.y)
                    // `layout` measures its offset from a CENTRED image, but a
                    // GeometryReader pins its child top-leading — so every cover
                    // was half its overflow off: focus 0.5 showed the top edge,
                    // anything below 0.5 opened a blank gap, and the bottom of the
                    // photo was unreachable (found 2026-09-14, dated from July).
                    // A frame the size of the reader centres the oversized image.
                    .frame(width: geo.size.width, height: geo.size.height)
            } else {
                placeholder()
            }
        }
        .clipped()
        .task(id: cover) {
            image = nil
            if let c = cover?.nilIfBlank { image = await HorizonImageLoader.loadCover(c) }
        }
    }

    /// Aspect-fill size + offset that places `focus` at the frame's center.
    static func layout(imageSize: CGSize, frame: CGSize, focus: UnitPoint)
        -> (size: CGSize, offset: CGPoint) {
        guard imageSize.width > 0, imageSize.height > 0, frame.width > 0, frame.height > 0 else {
            return (frame, .zero)
        }
        let scale = max(frame.width / imageSize.width, frame.height / imageSize.height)
        let scaled = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        let overflow = CGSize(width: scaled.width - frame.width, height: scaled.height - frame.height)
        // focus 0 → show the leading/top edge; 0.5 → centered; 1 → trailing/bottom.
        let offX = (0.5 - focus.x) * overflow.width
        let offY = (0.5 - focus.y) * overflow.height
        return (scaled, CGPoint(x: offX, y: offY))
    }
}

struct CachedRemoteImage<Placeholder: View>: View {
    let url: URL?
    private let placeholder: () -> Placeholder

    @State private var image: UIImage?

    init(url: URL?, @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.url = url
        self.placeholder = placeholder
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable()
            } else {
                placeholder()
            }
        }
        .task(id: url) { await load() }
    }

    private func load() async {
        guard let url else { image = nil; return }
        // A stored public URL into the private family photo bucket (mood board
        // photos, member avatars): sign it and cache by bucket + path, never by
        // the rotating signed URL. Other buckets and external URLs load as before.
        if let ref = StorageObjectRef.famMemories(url.absoluteString) {
            let ui = await HorizonImageLoader.cachedStorageImage(
                path: ref.path, bucket: ref.bucket,
                version: StorageObjectRef.versionTag(url.absoluteString))
            if !Task.isCancelled, let ui { image = ui }
            return
        }
        if let cached = HorizonImageLoader.memory.object(forKey: url as NSURL) {
            image = cached; return
        }
        let startedAt = HorizonImageLoader.purgeCount
        do {
            let (data, _) = try await HorizonImageLoader.session.data(from: url)
            guard !Task.isCancelled, HorizonImageLoader.purgeCount == startedAt,
                  let ui = UIImage(data: data) else { return }
            HorizonImageLoader.memory.setObject(ui, forKey: url as NSURL)
            image = ui
        } catch {
            // Leave placeholder showing; a transient failure shouldn't crash the row.
        }
    }
}

extension CachedRemoteImage where Placeholder == Color {
    /// Convenience with a plain neutral placeholder.
    init(url: URL?) {
        self.init(url: url) { Color.secondary.opacity(0.12) }
    }
}
