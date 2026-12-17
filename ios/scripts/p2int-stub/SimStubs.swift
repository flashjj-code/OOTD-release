import Foundation

struct WardrobeItem {
    var id: String
    var styleType: String
    var fit: String
    var layers: [String]
    var colorName: String
    var colorHex: String
    var mappedPresetColor: String?
}

struct RecognizedGarment {
    var styleType: String
    var fit: String
    var colorName: String
    var colorHex: String
    var layers: [String]
}
