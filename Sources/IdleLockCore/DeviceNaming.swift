import Foundation
import UniformTypeIdentifiers

/// What to call a device on screen: its product when Lock Anyway can tell, with the name it broadcasts
/// underneath. Broadcast names are often codes or a person's name for the device, while the product says
/// what the thing is.
public struct DeviceLabel: Equatable {
    public var title: String
    /// The broadcast name, and the raw model code when only the product family is known. Nil when the title
    /// already is the broadcast name.
    public var subtitle: String?

    public init(title: String, subtitle: String? = nil) {
        self.title = title
        self.subtitle = subtitle
    }
}

public enum DeviceNaming {
    /// Labels a device from what it broadcasts. An Apple model code wins, then a known product code in the
    /// name, then the maker before names that are only codes, such as "Samsung T24"; otherwise the name stays
    /// the title.
    public static func label(name: String?, model: String?, companyID: UInt16? = nil, appleType: UInt8? = nil) -> DeviceLabel {
        let name = name?.trimmingCharacters(in: .whitespaces).nonEmpty
        if let model = model?.trimmingCharacters(in: .whitespaces).nonEmpty {
            if let product = appleProductName(forModel: model) {
                return DeviceLabel(title: product, subtitle: subtitle(name, besides: product))
            }
            if let family = appleFamily(forModel: model) {
                return DeviceLabel(title: family, subtitle: [name, model].compactMap { $0 }.joined(separator: " \u{00B7} "))
            }
        }
        guard let name else {
            return DeviceLabel(title: model ?? DeviceKindClassifier.unnamedTitle(companyID: companyID, appleType: appleType))
        }
        if let product = productName(fromName: name, companyID: companyID) {
            return DeviceLabel(title: product.title, subtitle: product.subtitle ?? subtitle(name, besides: product.title))
        }
        if looksLikeCode(name), let maker = DeviceKindClassifier.maker(companyID: companyID), maker != "Apple" {
            return DeviceLabel(title: "\(maker) \(name)")
        }
        return DeviceLabel(title: name)
    }

    /// The marketing name macOS uses in Finder for an Apple model code, such as "iPhone 15 Pro Max" for
    /// "iPhone16,2". Nil for codes this version of macOS doesn't know.
    public static func appleProductName(forModel model: String) -> String? {
        cacheLock.lock()
        if let cached = productCache[model] {
            cacheLock.unlock()
            return cached.name
        }
        cacheLock.unlock()

        var name: String?
        if let type = UTType(tag: model, tagClass: UTTagClass(rawValue: "com.apple.device-model-code"), conformingTo: nil),
           !type.isDynamic,
           let description = type.localizedDescription?.nonEmpty,
           description != model {
            name = description
        }
        cacheLock.lock()
        productCache[model] = CachedName(name: name)
        cacheLock.unlock()
        return name
    }

    /// "iPhone" for "iPhone99,1": the family of an Apple model code macOS doesn't know yet.
    static func appleFamily(forModel model: String) -> String? {
        let families: [(prefix: String, title: String)] = [
            ("iphone", "iPhone"), ("ipad", "iPad"), ("watch", "Apple Watch"), ("macbook", "Mac"), ("imac", "Mac"),
            ("macmini", "Mac"), ("macpro", "Mac"), ("mac", "Mac"), ("audioaccessory", "HomePod"), ("appletv", "Apple TV")
        ]
        let lower = model.lowercased()
        guard lower.contains(where: \.isNumber) || families.contains(where: { lower == $0.prefix }) else {
            return nil
        }
        return families.first { lower.hasPrefix($0.prefix) }?.title
    }

    /// Product codes some makers put in the broadcast name.
    static func productName(fromName name: String, companyID: UInt16?) -> DeviceLabel? {
        let upper = name.uppercased()
        // Govee sensors and plugs: "GVH5075_6E2B" or "GVH50831D36" is model H5075 or H5083.
        if upper.hasPrefix("GVH"), let code = firstMatch(#"^GVH(\d{4})"#, in: upper) {
            return DeviceLabel(title: "Govee H\(code)")
        }
        if upper.hasPrefix("IHOMENT_"), let code = firstMatch(#"^IHOMENT_(H\d{4})"#, in: upper) {
            return DeviceLabel(title: "Govee \(code)")
        }
        if upper.hasPrefix("GOVEE_"), let code = firstMatch(#"^GOVEE_(H[0-9A-F]{4})"#, in: upper) {
            return DeviceLabel(title: "Govee \(code)")
        }
        // Sonos speakers broadcast their model code and a device suffix: "S39 B4BE LE".
        if companyID == 0x05A7 || firstMatch(#"^(S\d{1,2}) [0-9A-F]{4} LE$"#, in: upper) != nil {
            return DeviceLabel(title: "Sonos speaker")
        }
        // TVs announce themselves with a bracketed tag: "[TV] Samsung 7 Series (55)", "[LG] webOS TV".
        if name.hasPrefix("[TV] ") {
            return DeviceLabel(title: String(name.dropFirst(5)), subtitle: "TV")
        }
        if name.hasPrefix("[LG] ") {
            return DeviceLabel(title: "LG " + name.dropFirst(5))
        }
        // GoPro cameras broadcast "GoPro" and the last digits of their serial number.
        if firstMatch(#"^GOPRO (\d{4})$"#, in: upper) != nil {
            return DeviceLabel(title: "GoPro camera")
        }
        return nil
    }

    /// "S39 B4BE LE" and "GVH50831D36" are codes; "LIFT", "MX Master 3", and "Mathieu’s AirPods" are not.
    static func looksLikeCode(_ name: String) -> Bool {
        name.rangeOfCharacter(from: .lowercaseLetters) == nil && name.rangeOfCharacter(from: .decimalDigits) != nil
    }

    private static func subtitle(_ name: String?, besides title: String) -> String? {
        guard let name, name.caseInsensitiveCompare(title) != .orderedSame else {
            return nil
        }
        return name
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else {
            return nil
        }
        let range = match.numberOfRanges > 1 ? match.range(at: 1) : match.range
        return Range(range, in: text).map { String(text[$0]) }
    }

    private struct CachedName {
        var name: String?
    }

    private static let cacheLock = NSLock()
    private static var productCache: [String: CachedName] = [:]
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}

