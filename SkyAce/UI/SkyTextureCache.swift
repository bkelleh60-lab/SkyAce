import SpriteKit
import UIKit

/// SKY-86: shared cache for textures the app draws in code, so the same image
/// is not re-rendered on every scene presentation or iPad rotation.
///
/// This only caches existing drawing. It adds no artwork. Main-thread use only,
/// like the scenes and nodes that call it.
enum SkyTextureCache {

    // MARK: - Particle dots

    private static var particleDots: [String: SKTexture] = [:]

    /// A white filled ellipse of the given size, used as an emitter particle
    /// and tinted by the emitter's `particleColor`. Rendered once per size for
    /// the life of the app. These are a few points across, so they are never
    /// evicted.
    static func particleDot(size: CGSize) -> SKTexture {
        let key = sizeKey(size)
        if let cached = particleDots[key] { return cached }
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            ctx.cgContext.setFillColor(UIColor.white.cgColor)
            ctx.cgContext.fillEllipse(in: CGRect(origin: .zero, size: size))
        }
        let texture = SKTexture(image: image)
        particleDots[key] = texture
        return texture
    }

    // MARK: - Full-screen backgrounds

    /// Most background textures kept at once. Each one is a full-screen bitmap
    /// at screen scale (roughly 14 MB on a large iPhone, 22 MB on a 12.9-inch
    /// iPad), and the cache keeps them alive after their scene is gone. Two is
    /// enough for one background in both orientations, or for re-presenting the
    /// same scene. The least recently used entry is dropped first.
    static let maxBackgroundEntries = 2

    private static var backgrounds: [String: SKTexture] = [:]
    private static var backgroundOrder: [String] = []

    /// Returns the cached background for `key` at `size`, or builds it with
    /// `make` and caches it. `key` must identify everything about the image
    /// other than its size (which gradient, which colors).
    static func background(key: String, size: CGSize, make: () -> SKTexture) -> SKTexture {
        let fullKey = key + "|" + sizeKey(size)
        if let cached = backgrounds[fullKey] {
            // A hit counts as a use, so the entry moves to the back of the
            // eviction order and the least recently used one is dropped first.
            backgroundOrder.removeAll { $0 == fullKey }
            backgroundOrder.append(fullKey)
            return cached
        }
        let texture = make()
        backgrounds[fullKey] = texture
        backgroundOrder.append(fullKey)
        while backgroundOrder.count > maxBackgroundEntries {
            backgrounds[backgroundOrder.removeFirst()] = nil
        }
        return texture
    }

    /// A stable string for a color, for use in a `background` key.
    static func colorKey(_ color: UIColor) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else {
            return "\(color.cgColor.components ?? [])"
        }
        return "\(r),\(g),\(b),\(a)"
    }

    /// Empties both caches. Used by tests.
    static func removeAll() {
        particleDots.removeAll()
        backgrounds.removeAll()
        backgroundOrder.removeAll()
    }

    private static func sizeKey(_ size: CGSize) -> String {
        "\(size.width)x\(size.height)"
    }
}
