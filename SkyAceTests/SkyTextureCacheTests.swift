import XCTest
import SpriteKit
@testable import SkyAce

/// SKY-86: generated textures are built once and reused.
final class SkyTextureCacheTests: XCTestCase {

    private let size = CGSize(width: 8, height: 8)

    override func setUp() {
        super.setUp()
        SkyTextureCache.removeAll()
    }

    override func tearDown() {
        SkyTextureCache.removeAll()
        super.tearDown()
    }

    private func makeTexture() -> SKTexture {
        SkyTextureCache.particleDot(size: CGSize(width: 2, height: 2))
    }

    func testParticleDotIsReusedForTheSameSize() {
        let first = SkyTextureCache.particleDot(size: size)
        let second = SkyTextureCache.particleDot(size: size)
        XCTAssertTrue(first === second)
    }

    func testParticleDotDiffersBySize() {
        let small = SkyTextureCache.particleDot(size: size)
        let wide = SkyTextureCache.particleDot(size: CGSize(width: 12, height: 6))
        XCTAssertFalse(small === wide)
    }

    func testBackgroundIsBuiltOncePerKeyAndSize() {
        var builds = 0
        let make: () -> SKTexture = { builds += 1; return self.makeTexture() }
        let first = SkyTextureCache.background(key: "sky", size: size, make: make)
        let second = SkyTextureCache.background(key: "sky", size: size, make: make)
        XCTAssertTrue(first === second)
        XCTAssertEqual(builds, 1)
    }

    func testBackgroundIsRebuiltForADifferentSizeOrKey() {
        var builds = 0
        let make: () -> SKTexture = { builds += 1; return self.makeTexture() }
        _ = SkyTextureCache.background(key: "sky", size: size, make: make)
        _ = SkyTextureCache.background(key: "sky", size: CGSize(width: 16, height: 8), make: make)
        _ = SkyTextureCache.background(key: "dusk", size: size, make: make)
        XCTAssertEqual(builds, 3)
    }

    func testRotatingBackToASeenSizeDoesNotRebuild() {
        var builds = 0
        let make: () -> SKTexture = { builds += 1; return self.makeTexture() }
        let portrait = CGSize(width: 8, height: 16)
        let landscape = CGSize(width: 16, height: 8)
        _ = SkyTextureCache.background(key: "sky", size: portrait, make: make)
        _ = SkyTextureCache.background(key: "sky", size: landscape, make: make)
        _ = SkyTextureCache.background(key: "sky", size: portrait, make: make)
        XCTAssertEqual(builds, 2)
    }

    func testOldestBackgroundIsDroppedPastTheLimit() {
        var builds = 0
        let make: () -> SKTexture = { builds += 1; return self.makeTexture() }
        let limit = SkyTextureCache.maxBackgroundEntries
        for index in 0...limit {
            _ = SkyTextureCache.background(key: "bg\(index)", size: size, make: make)
        }
        XCTAssertEqual(builds, limit + 1)

        // The newest entry is still cached; the first one was dropped.
        _ = SkyTextureCache.background(key: "bg\(limit)", size: size, make: make)
        XCTAssertEqual(builds, limit + 1)
        _ = SkyTextureCache.background(key: "bg0", size: size, make: make)
        XCTAssertEqual(builds, limit + 2)
    }

    func testACacheHitProtectsTheEntryFromTheNextEviction() {
        var builds = 0
        let make: () -> SKTexture = { builds += 1; return self.makeTexture() }
        let portrait = CGSize(width: 8, height: 16)
        let landscape = CGSize(width: 16, height: 8)
        _ = SkyTextureCache.background(key: "city", size: portrait, make: make)
        _ = SkyTextureCache.background(key: "menu", size: portrait, make: make)
        _ = SkyTextureCache.background(key: "city", size: portrait, make: make)
        _ = SkyTextureCache.background(key: "city", size: landscape, make: make)
        XCTAssertEqual(builds, 3)

        // The menu background was the least recently used, so it was dropped
        // and the city portrait one is still cached.
        _ = SkyTextureCache.background(key: "city", size: portrait, make: make)
        XCTAssertEqual(builds, 3)
        _ = SkyTextureCache.background(key: "menu", size: portrait, make: make)
        XCTAssertEqual(builds, 4)
    }

    func testColorKeySeparatesDifferentColors() {
        XCTAssertEqual(SkyTextureCache.colorKey(.red), SkyTextureCache.colorKey(.red))
        XCTAssertNotEqual(SkyTextureCache.colorKey(.red), SkyTextureCache.colorKey(.blue))
    }
}
