import AppKit
import ImageIO

/// Finds or draws the pictures on the shelf. Everything comes from files already on this Mac:
/// Steam's artwork cache, the game's own files, or the icon inside the .exe.
enum Artwork {
    static func load(_ url: URL, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func cover(for game: Game, custom: String?, places: Places) -> CGImage? {
        if let custom, let image = load(URL(fileURLWithPath: custom), maxPixels: 900) { return image }
        if game.id == "victoria2-gfm", let image = flavorModCover(places) { return image }
        if let image = steam(["library_600x900.jpg", "library_capsule.jpg"], game, places, 900) { return image }
        let icon = game.kind == .steamGame ? nil : ProgramIcon.largest(in: places.program(of: game))
        return drawnCover(title: game.title, icon: icon, colors: game.kind == .steam ? (0x2A475E, 0x141A22) : nil)
    }

    /// The wide picture behind the selected game, if there is one.
    static func hero(for game: Game, places: Places) -> CGImage? {
        if game.id == "victoria2-gfm" {
            // Menzel's "Iron Rolling Mill", one of the mod's loading screens. The backup has it in
            // its original size.
            let name = "load_6.dds"
            for folder in ["backups/GFM-loadingscreens", "game/Victoria 2/mod/GFM/gfx/loadingscreens"] {
                if let image = load(places.base.appending(path: "\(folder)/\(name)"), maxPixels: 2400) {
                    return withoutWhiteBars(image)
                }
            }
        }
        return steam(["library_hero.jpg"], game, places, 2400)
    }

    static func logo(for game: Game, places: Places) -> CGImage? {
        steam(["logo.png"], game, places, 1000)
    }

    // MARK: Steam's cache

    private static func steam(_ names: [String], _ game: Game, _ places: Places, _ maxPixels: Int) -> CGImage? {
        guard let id = game.steamID else { return nil }
        let folder = places.steamRoot.appending(path: "appcache/librarycache/\(id)")
        // Newer games keep each picture in a folder of its own.
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { return nil }
        let all = files.compactMap { $0 as? URL }
        for name in names {
            if let url = all.first(where: { $0.lastPathComponent == name }), let image = load(url, maxPixels: maxPixels) {
                return image
            }
        }
        return nil
    }

    // MARK: Drawing

    private static let coverSize = CGSize(width: 600, height: 900)

    /// Delacroix's "Liberty Leading the People", another of the mod's loading screens, with the
    /// game's logo.
    private static func flavorModCover(_ places: Places) -> CGImage? {
        var painting: CGImage?
        for folder in ["backups/GFM-loadingscreens", "game/Victoria 2/mod/GFM/gfx/loadingscreens"] where painting == nil {
            painting = load(places.base.appending(path: "\(folder)/load_2.dds"), maxPixels: 2400)
        }
        guard let art = painting.map(withoutWhiteBars) else { return nil }
        let height = CGFloat(art.height), width = height * 2 / 3
        let left = min(max(0, CGFloat(art.width) * 0.545 - width / 2), CGFloat(art.width) - width)
        guard let crop = art.cropping(to: CGRect(x: left, y: 0, width: width, height: height)) else { return nil }

        return draw(coverSize) { context in
            let all = CGRect(origin: .zero, size: coverSize)
            context.draw(crop, in: all)
            shade(context, in: CGRect(x: 0, y: 0, width: coverSize.width, height: 420), from: 0.82, to: 0)
            var victoria = Game(id: "", title: "")
            victoria.steamID = "42960"
            if let logo = logo(for: victoria, places: places) {
                let w = coverSize.width * 0.8, h = w * CGFloat(logo.height) / CGFloat(logo.width)
                context.draw(logo, in: CGRect(x: (coverSize.width - w) / 2, y: 60 - h * 0.12, width: w, height: h))
            }
        }
    }

    private static let palette: [(Int, Int)] = [
        (0x35566B, 0x18262F), (0x6B4230, 0x2C1A12), (0x54683F, 0x222B19),
        (0x64456A, 0x281B2B), (0x86572F, 0x352112), (0x2F6663, 0x132A29),
    ]

    private static func drawnCover(title: String, icon: CGImage?, colors: (Int, Int)?) -> CGImage? {
        let seed = title.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFFFF }
        let (top, bottom) = colors ?? palette[seed % palette.count]
        return draw(coverSize) { context in
            let gradient = CGGradient(colorsSpace: nil, colors: [color(bottom), color(top)] as CFArray, locations: nil)!
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: coverSize.height), options: [])
            if let icon {
                // Small icons stay small: blown up, they turn to mush.
                let side = min(300, max(96, CGFloat(icon.width) * 2))
                context.interpolationQuality = .high
                context.setShadow(offset: CGSize(width: 0, height: -10), blur: 30, color: CGColor(gray: 0, alpha: 0.45))
                context.draw(icon, in: CGRect(x: (coverSize.width - side) / 2, y: (coverSize.height - side) / 2, width: side, height: side))
            } else {
                let initial = title.prefix(1).uppercased() as NSString
                let font = NSFont.systemFont(ofSize: 260, weight: .semibold)
                let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white.withAlphaComponent(0.85)]
                let size = initial.size(withAttributes: attributes)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
                initial.draw(at: CGPoint(x: (coverSize.width - size.width) / 2, y: (coverSize.height - size.height) / 2), withAttributes: attributes)
                NSGraphicsContext.restoreGraphicsState()
            }
        }
    }

    private static func draw(_ size: CGSize, _ body: (CGContext) -> Void) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        body(context)
        return context.makeImage()
    }

    private static func color(_ hex: Int) -> CGColor {
        CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    private static func shade(_ context: CGContext, in rect: CGRect, from bottom: CGFloat, to top: CGFloat) {
        let colors = [CGColor(gray: 0, alpha: bottom), CGColor(gray: 0, alpha: top)] as CFArray
        let gradient = CGGradient(colorsSpace: nil, colors: colors, locations: nil)!
        context.saveGState()
        context.clip(to: rect)
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: rect.minY), end: CGPoint(x: 0, y: rect.maxY), options: [])
        context.restoreGState()
    }

    /// The mod's paintings sit between white bars that make them square.
    private static func withoutWhiteBars(_ image: CGImage) -> CGImage {
        let columns = 24, rows = image.height
        var pixels = [UInt8](repeating: 0, count: columns * rows)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: columns,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: columns, height: rows))
            return true
        }
        guard drawn else { return image }
        let isBar = { (row: Int) in pixels[row * columns ..< (row + 1) * columns].allSatisfy { $0 > 243 } }
        guard let first = (0 ..< rows).first(where: { !isBar($0) }), let last = (0 ..< rows).last(where: { !isBar($0) }),
              last - first > rows / 4 else { return image }
        let inset = first == 0 && last == rows - 1 ? 0 : max(2, rows / 300)
        return image.cropping(to: CGRect(x: 0, y: first + inset, width: image.width, height: last - first - 2 * inset)) ?? image
    }
}

/// Reads the biggest icon out of a Windows program. The file is not trusted: every read is
/// checked against its size, and anything odd just means no icon.
enum ProgramIcon {
    static func largest(in program: URL) -> CGImage? {
        guard let data = try? Data(contentsOf: program, options: .mappedIfSafe) else { return nil }
        return Reader(data: data).largestIcon()
    }

    private struct Reader {
        let data: Data

        func u16(_ at: Int) -> Int? {
            guard at >= 0, at + 2 <= data.count else { return nil }
            return Int(data[at]) | Int(data[at + 1]) << 8
        }

        func u32(_ at: Int) -> Int? {
            guard let low = u16(at), let high = u16(at + 2) else { return nil }
            return low | high << 16
        }

        func largestIcon() -> CGImage? {
            guard u16(0) == 0x5A4D, let pe = u32(0x3C), u32(pe) == 0x4550,
                  let sectionCount = u16(pe + 6), sectionCount <= 96, let optionalSize = u16(pe + 20),
                  let magic = u16(pe + 24) else { return nil }
            let directories = pe + 24 + (magic == 0x20B ? 112 : 96)
            guard let resourceAddress = u32(directories + 16), resourceAddress != 0 else { return nil }

            let table = pe + 24 + optionalSize
            func offset(_ address: Int) -> Int? {
                for i in 0 ..< sectionCount {
                    let s = table + i * 40
                    guard let size = u32(s + 8), let start = u32(s + 12), let raw = u32(s + 16), let file = u32(s + 20) else { return nil }
                    if address >= start, address < start + max(size, raw) { return file + address - start }
                }
                return nil
            }
            guard let root = offset(resourceAddress) else { return nil }

            /// The entries of one level of the resource tree: number, and where it leads.
            func entries(_ at: Int) -> [(id: Int, target: Int, isFolder: Bool)] {
                guard let named = u16(at + 12), let numbered = u16(at + 14), named + numbered <= 4096 else { return [] }
                return (0 ..< named + numbered).compactMap { i in
                    guard let id = u32(at + 16 + i * 8), let target = u32(at + 20 + i * 8) else { return nil }
                    return (id, root + target & 0x7FFF_FFFF, target & 0x8000_0000 != 0)
                }
            }
            /// Follows the first language down to the bytes themselves.
            func content(_ entry: (id: Int, target: Int, isFolder: Bool)) -> Data? {
                var entry = entry
                for _ in 0 ..< 3 where entry.isFolder {
                    guard let next = entries(entry.target).first else { return nil }
                    entry = next
                }
                guard !entry.isFolder, let address = u32(entry.target), let size = u32(entry.target + 4), size < 4_000_000,
                      let start = offset(address), start >= 0, start + size <= data.count else { return nil }
                return data.subdata(in: start ..< start + size)
            }

            let types = entries(root)
            guard let groups = types.first(where: { $0.id == 14 && $0.isFolder }),
                  let icons = types.first(where: { $0.id == 3 && $0.isFolder }),
                  let first = entries(groups.target).first, let group = content(first) else { return nil }
            let list = Reader(data: group)
            guard let count = list.u16(4), count <= 64 else { return nil }
            let best = (0 ..< count).compactMap { i -> (width: Int, depth: Int, id: Int, head: Data)? in
                let e = 6 + i * 14
                guard e + 14 <= group.count, let depth = list.u16(e + 6), let id = list.u16(e + 12) else { return nil }
                return (group[e] == 0 ? 256 : Int(group[e]), depth, id, group.subdata(in: e ..< e + 12))
            }.max { ($0.width, $0.depth) < ($1.width, $1.depth) }
            guard let best, let entry = entries(icons.target).first(where: { $0.id == best.id }),
                  let picture = content(entry) else { return nil }

            // Wrap the picture in a one-icon .ico file, which macOS can read.
            var file = Data([0, 0, 1, 0, 1, 0])
            file.append(best.head)
            file.append(contentsOf: [22, 0, 0, 0])
            file.append(picture)
            guard let source = CGImageSourceCreateWithData(file as CFData, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
    }
}
