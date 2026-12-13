import Foundation

/// A Storage object named by bucket and path, read from a stored string.
///
/// Rows written by the family apps keep the FULL PUBLIC URL of a photo
/// (`https://<ref>.supabase.co/storage/v1/object/public/fam-memories/<path>`).
/// That URL only loads while the bucket is public. Once `fam-memories` is
/// private the same object has to be fetched with a signed URL, which needs the
/// bucket and the path. So readers parse the stored string into a ref and sign
/// that; the stored string itself is now just an identifier and is never
/// rewritten.
///
/// Mirrors `StorageObjectRef` in the shared StorageImageKit package (Horizon
/// does not depend on that package, so the parsing lives here).
struct StorageObjectRef: Hashable, Sendable {
    let bucket: String
    let path: String

    /// The URL route segments a Storage object can sit under. A signed URL
    /// (`/object/sign/`) and a render URL (`/render/image/public/`) name the same
    /// object as a public one.
    private static let routes = [
        "/storage/v1/object/public/",
        "/storage/v1/object/sign/",
        "/storage/v1/object/authenticated/",
        "/storage/v1/object/",
        "/storage/v1/render/image/public/",
        "/storage/v1/render/image/sign/",
        "/storage/v1/render/image/authenticated/",
    ]

    /// Parses a Supabase Storage URL (public, signed, authenticated or render)
    /// into its bucket and path. Drops the query (`?t=`, `?token=`) and decodes
    /// percent-escapes. Nil for anything that is not a Storage URL, such as an
    /// external image or a bare path.
    static func parse(url string: String) -> StorageObjectRef? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return nil
        }
        // percentEncodedPath keeps "%2F" inside a segment from turning into a separator early.
        let rawPath = comps.percentEncodedPath
        for route in routes {
            guard let range = rawPath.range(of: route) else { continue }
            let rest = rawPath[range.upperBound...]
            guard let slash = rest.firstIndex(of: "/") else { return nil }
            let bucket = String(rest[..<slash])
            let encodedPath = String(rest[rest.index(after: slash)...])
            let path = encodedPath.removingPercentEncoding ?? encodedPath
            guard !bucket.isEmpty, !path.isEmpty else { return nil }
            // "/storage/v1/object/" also prefixes the routes above; skip its
            // match when the next segment is one of them.
            if route == "/storage/v1/object/", ["public", "sign", "authenticated"].contains(bucket) {
                continue
            }
            return StorageObjectRef(bucket: bucket, path: path)
        }
        return nil
    }

    /// The ref for a stored URL that points into the private `fam-memories`
    /// bucket; nil for any other bucket (org logos and the like stay public) or
    /// an external URL, which load as ordinary remote images.
    static func famMemories(_ stored: String) -> StorageObjectRef? {
        guard let ref = parse(url: stored), ref.bucket == StorageService.famMemoriesBucket else { return nil }
        return ref
    }

    /// The `t` query value apps append to a re-uploaded avatar URL to bust caches.
    /// Folded into the cache key so a replaced avatar does not keep its old bytes.
    static func versionTag(_ stored: String?) -> String? {
        guard let s = stored, let comps = URLComponents(string: s) else { return nil }
        return comps.queryItems?.first(where: { $0.name == "t" })?.value?.nilIfBlank
    }
}
