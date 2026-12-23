import Apti
import CoreText
import Foundation
#if canImport(UIKit)
import UIKit
typealias PlatformFont = UIFont
typealias PlatformColor = UIColor
#else
import AppKit
typealias PlatformFont = NSFont
typealias PlatformColor = NSColor
#endif

/// The fonts of one flow: its own files, the app's fonts and the system's.
final class FlowFontBook {
    /// The flow's font files by family.
    let files: [String: CTFontDescriptor]
    /// The families the app ships.
    let appFamilies: Set<String>

    init(fonts: [FlowDocument.FontEntry] = [], files: [String: URL] = [:]) {
        var descriptors: [String: CTFontDescriptor] = [:]
        for font in fonts where font.source == "apti" {
            // Read from the file and never registered: the app's own fonts stay as they are.
            guard let url = font.asset.flatMap({ files[$0] }),
                  let descriptor = (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor])?.first
            else { continue }
            descriptors[font.family] = descriptor
        }
        self.files = descriptors
        appFamilies = Set(fonts.filter { $0.source == "app" }.map(\.family))
    }

    func font(_ type: FlowType) -> PlatformFont {
        let size = CGFloat(max(type.size, 1))
        if let family = type.family {
            if let descriptor = files[family] {
                return CTFontCreateWithFontDescriptor(Self.weighted(descriptor, type.weight), size, nil) as PlatformFont
            }
            if appFamilies.contains(family), let font = Self.appFont(family, weight: type.weight, size: size) {
                return font
            }
        }
        return PlatformFont.systemFont(ofSize: size, weight: Self.weight(type.weight))
    }

    static func weight(_ weight: Int) -> PlatformFont.Weight {
        switch weight {
        case ..<150: return .ultraLight
        case ..<250: return .thin
        case ..<350: return .light
        case ..<450: return .regular
        case ..<550: return .medium
        case ..<650: return .semibold
        case ..<750: return .bold
        case ..<850: return .heavy
        default: return .black
        }
    }
}

private extension FlowFontBook {
    /// The `wght` axis of a variable font. A file with one weight ignores it.
    static func weighted(_ descriptor: CTFontDescriptor, _ weight: Int) -> CTFontDescriptor {
        let axis = 0x7767_6874
        return CTFontDescriptorCreateCopyWithVariation(descriptor, axis as CFNumber, CGFloat(weight))
    }

    /// By the name of a face, or by a family and the weight nearest to the one asked for.
    static func appFont(_ name: String, weight: Int, size: CGFloat) -> PlatformFont? {
        let traits = [kCTFontWeightTrait: Self.weight(weight).rawValue] as CFDictionary
        let attributes = [kCTFontFamilyNameAttribute: name, kCTFontTraitsAttribute: traits] as CFDictionary
        let wanted = CTFontDescriptorCreateWithAttributes(attributes)
        let keys = Set([kCTFontFamilyNameAttribute]) as CFSet
        if let match = CTFontDescriptorCreateMatchingFontDescriptor(wanted, keys) {
            return CTFontCreateWithFontDescriptor(match, size, nil) as PlatformFont
        }
        return PlatformFont(name: name, size: size)
    }
}
