import XCTest
@testable import Horizon

/// Family photos are read from stored public URLs and signed once the
/// `fam-memories` bucket is private. Only that bucket is signed.
final class StorageObjectRefTests: XCTestCase {
    private let base = "https://example.supabase.co/storage/v1"

    func testAPublicFamilyPhotoURLParsesToBucketAndPath() {
        let ref = StorageObjectRef.famMemories("\(base)/object/public/fam-memories/fam/mem/photo.jpg")
        XCTAssertEqual(ref, StorageObjectRef(bucket: "fam-memories", path: "fam/mem/photo.jpg"))
    }

    func testSignedAndRenderURLsNameTheSameObject() {
        let signed = StorageObjectRef.parse(url: "\(base)/object/sign/fam-memories/a/b.jpg?token=xyz")
        let render = StorageObjectRef.parse(url: "\(base)/render/image/public/fam-memories/a/b.jpg?width=200")
        XCTAssertEqual(signed, StorageObjectRef(bucket: "fam-memories", path: "a/b.jpg"))
        XCTAssertEqual(render, signed)
    }

    func testOtherBucketsAndExternalImagesAreNotSigned() {
        XCTAssertNil(StorageObjectRef.famMemories("\(base)/object/public/org-logos/acme.png"))
        XCTAssertNil(StorageObjectRef.famMemories("https://image.tmdb.org/t/p/w200/poster.jpg"))
        XCTAssertNil(StorageObjectRef.famMemories("fam/covers/trip.jpg"))
    }

    func testPercentEscapesAreDecodedAndTheVersionTagIsRead() {
        let url = "\(base)/object/public/fam-memories/fam/my%20photo.jpg?t=1700000000"
        XCTAssertEqual(StorageObjectRef.famMemories(url)?.path, "fam/my photo.jpg")
        XCTAssertEqual(StorageObjectRef.versionTag(url), "1700000000")
        XCTAssertNil(StorageObjectRef.versionTag("\(base)/object/public/fam-memories/fam/a.jpg"))
    }
}
