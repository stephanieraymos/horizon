import XCTest
import UIKit
@testable import Horizon

/// horizon#2 leftovers: an RLS refusal (2xx, zero rows) is not a successful
/// write, and sign-out leaves no image of the previous account in any cache.
final class AccountCleanupTests: XCTestCase {
    func testAWriteThatCameBackWithNoRowsIsARefusal() {
        XCTAssertThrowsError(try WrittenRows.require([WrittenRow]())) { error in
            XCTAssertTrue(error is WriteRefused)
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
        XCTAssertNoThrow(try WrittenRows.require([WrittenRow(id: UUID())]))
    }

    func testARefusalCanKeepItsOwnWording() {
        XCTAssertThrowsError(try WrittenRows.require([WrittenRow](), refusal: ExpenseWriteRefused())) { error in
            XCTAssertTrue(error is ExpenseWriteRefused)
        }
    }

    func testPurgeEmptiesTheMemoryAndDiskCaches() throws {
        let key = NSURL(string: "trip-docs:///test/purge-\(UUID().uuidString).jpg")!
        let image = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { ctx in
            UIColor.red.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
        HorizonImageLoader.memory.setObject(image, forKey: key)
        let file = HorizonImageLoader.diskURL(forPath: "test/purge-\(UUID().uuidString).jpg")
        try XCTUnwrap(image.jpegData(compressionQuality: 0.5)).write(to: file)
        let before = HorizonImageLoader.purgeCount

        HorizonImageLoader.purgeForAccountChange()

        XCTAssertNil(HorizonImageLoader.memory.object(forKey: key), "the old account's photo stayed in memory")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "the old account's photo stayed on disk")
        XCTAssertEqual(HorizonImageLoader.purgeCount, before + 1,
                       "a fetch already on the wire must be able to see the purge happened")
    }
}
