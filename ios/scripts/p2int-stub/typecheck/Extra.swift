import Foundation

// Typecheck-only stubs for AIScenarioTests.swift (no XCTest/UIKit/AppIntents on Windows).

protocol ObservableObject: AnyObject {}
@propertyWrapper struct Published<Value> {
    var wrappedValue: Value
    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}
enum CutoutOutcome: Sendable {
    case done(pngData: Data, dominantPresetColor: String?)
    case fallback
}
protocol CutoutEngine: Sendable {
    func cutout(imageURL: URL) async -> CutoutOutcome
}
struct FallbackCutoutEngine: CutoutEngine {
    func cutout(imageURL: URL) async -> CutoutOutcome { .fallback }
}
enum CutoutEngineFactory {
    static func make() -> CutoutEngine { FallbackCutoutEngine() }
}

struct CaptureRollbackFailure: Error, Equatable {
    var residuals: [String]
}

@MainActor
struct CaptureService {
    struct FaultInjection: Equatable {
        enum Step: Equatable { case stage, insert }
        var step: Step
        var index: Int
    }
}

@MainActor
enum AICaptureTestHooks {
    static var fault: CaptureService.FaultInjection?
}

extension AIFailure {
    static func map(_ error: Error) -> Self {
        if let failure = error as? Self { return failure }
        guard let failure = error as? AppFailure else { return .storage }
        switch failure {
        case .conflict, .invalid: return Self("invalid_parameter", failure.message)
        case .exists: return Self("already_exists", failure.message)
        case .notFound: return .missing
        case .network, .vision: return .vision
        case .storage: return .storage
        }
    }
}

typealias CGFloat = Double
struct CGSize {
    var width: CGFloat
    var height: CGFloat
    init(width: CGFloat, height: CGFloat) { self.width = width; self.height = height }
}
struct CGRect {
    var x: CGFloat
    var y: CGFloat
    var width: CGFloat
    var height: CGFloat
    init(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
}
struct CGColorSpace {}
func CGColorSpaceCreateDeviceRGB() -> CGColorSpace { CGColorSpace() }
enum CGImageAlphaInfo: UInt32 { case premultipliedLast = 1 }
struct CGBitmapInfo: OptionSet {
    let rawValue: UInt32
    static let byteOrder32Big = CGBitmapInfo(rawValue: 1 << 12)
}
final class CGContext {
    init?(data: UnsafeMutableRawPointer?, width: Int, height: Int, bitsPerComponent: Int,
          bytesPerRow: Int, space: CGColorSpace, bitmapInfo: UInt32) {}
    func draw(_ image: CGImage, in rect: CGRect) {}
}
struct CGImage {
    var width: Int
    var height: Int
    func cropping(to rect: CGRect) -> CGImage? { self }
}
final class UIColor {
    static let white = UIColor()
    init() {}
    init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {}
    func setFill() {}
}
final class UIImage {
    var cgImage: CGImage?
    init?(data: Data) { cgImage = CGImage(width: 1, height: 1) }
}
final class UIGraphicsImageRendererFormat {
    var scale: CGFloat = 1
    var opaque: Bool = false
    init() {}
}
final class UIGraphicsImageRendererContext {
    func fill(_ rect: CGRect) {}
}
final class UIGraphicsImageRenderer {
    init(size: CGSize, format: UIGraphicsImageRendererFormat) {}
    func jpegData(withCompressionQuality quality: CGFloat, actions: (UIGraphicsImageRendererContext) -> Void) -> Data {
        actions(UIGraphicsImageRendererContext())
        return Data()
    }
}

struct UTType { static let jpeg = UTType() }
struct IntentFile {
    var data: Data
    var filename: String
    init(data: Data, filename: String, type: UTType? = nil) {
        self.data = data
        self.filename = filename
    }
}

class XCTestCase { init() {} }
struct XCTSkip: Error { init(_ message: String = "") {} }
struct XCTestFailure: Error {}
func XCTFail(_ message: String = "", file: StaticString = #filePath, line: UInt = #line) {}
func XCTAssertTrue(_ expression: @autoclosure () throws -> Bool, _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {}
func XCTAssertFalse(_ expression: @autoclosure () throws -> Bool, _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {}
func XCTAssertEqual<T: Equatable>(_ e1: @autoclosure () throws -> T, _ e2: @autoclosure () throws -> T, _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {}
func XCTAssertNotEqual<T: Equatable>(_ e1: @autoclosure () throws -> T, _ e2: @autoclosure () throws -> T, _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {}
func XCTAssertLessThan<T: Comparable>(_ e1: @autoclosure () throws -> T, _ e2: @autoclosure () throws -> T, _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {}
func XCTAssertLessThanOrEqual<T: Comparable>(_ e1: @autoclosure () throws -> T, _ e2: @autoclosure () throws -> T, _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {}
func XCTAssertGreaterThan<T: Comparable>(_ e1: @autoclosure () throws -> T, _ e2: @autoclosure () throws -> T, _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {}
func XCTAssertGreaterThanOrEqual<T: Comparable>(_ e1: @autoclosure () throws -> T, _ e2: @autoclosure () throws -> T, _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {}
func XCTAssertNil<T>(_ expression: @autoclosure () throws -> T?, _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {}
func XCTAssertNotNil<T>(_ expression: @autoclosure () throws -> T?, _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {}
func XCTAssertThrowsError<T>(_ expression: @autoclosure () throws -> T, _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line, _ errorHandler: (_ error: Error) -> Void = { _ in }) {}
func XCTUnwrap<T>(_ expression: @autoclosure () throws -> T?, _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) throws -> T {
    guard let value = try expression() else { throw XCTestFailure() }
    return value
}

enum VisionTestResult: Equatable, Sendable { case ok, failed, unsupported }

enum SeasonOption: String { case summer, spring_autumn, winter }
enum LayerOption: String { case outer, mid, inner, bottom, shoes, bag, accessory }
enum OutfitOption: String { case minimal, theme }
enum TripOption: String { case minimal, versatile, theme }
enum ImageKindOption: String { case garment, look }
enum ImageSizeOption: String { case thumb, preview }

struct StubResult<T> { var value: T? }

struct OOTDListWardrobeIntent {
    var layer: LayerOption?
    var colorGroup: String?
    var query: String?
    var limit: Int?
    var offset: Int?
    @MainActor func perform() async throws -> StubResult<String> { StubResult(value: nil) }
}
struct OOTDListLooksIntent {
    var season: SeasonOption?
    var onlyComplete: Bool?
    var limit: Int?
    var offset: Int?
    @MainActor func perform() async throws -> StubResult<String> { StubResult(value: nil) }
}
struct OOTDGetLookIntent {
    var lookId: String = ""
    @MainActor func perform() async throws -> StubResult<String> { StubResult(value: nil) }
}
struct OOTDRecommendOutfitIntent {
    var season: SeasonOption?
    var limit: Int?
    var tendency: OutfitOption?
    var themeColor: String?
    @MainActor func perform() async throws -> StubResult<String> { StubResult(value: nil) }
}
struct OOTDPlanTripIntent {
    var season: SeasonOption?
    var nights: Int = 1
    var lookIds: [String]?
    var tendency: TripOption?
    var themeColor: String?
    @MainActor func perform() async throws -> StubResult<String> { StubResult(value: nil) }
}
struct OOTDFindSimilarIntent {
    var itemIds: [String] = []
    @MainActor func perform() async throws -> StubResult<String> { StubResult(value: nil) }
}
struct OOTDListTrashIntent {
    @MainActor func perform() async throws -> StubResult<String> { StubResult(value: nil) }
}
struct OOTDGetImageIntent {
    var kind: ImageKindOption = .garment
    var id: String = ""
    var size: ImageSizeOption?
    @MainActor func perform() async throws -> StubResult<IntentFile> { StubResult(value: nil) }
}
struct OOTDSaveInspirationIntent {
    var image: IntentFile = IntentFile(data: Data(), filename: "")
    var season: SeasonOption?
    @MainActor func perform() async throws -> StubResult<String> { StubResult(value: nil) }
}
struct OOTDSaveWardrobeItemIntent {
    var image: IntentFile = IntentFile(data: Data(), filename: "")
    var split: Bool?
    var fit: String?
    var layer: LayerOption?
    @MainActor func perform() async throws -> StubResult<String> { StubResult(value: nil) }
}
struct OOTDDeleteWardrobeItemsIntent {
    var itemIds: [String] = []
    @MainActor func perform() async throws -> StubResult<String> { StubResult(value: nil) }
}
struct OOTDRestoreTrashItemIntent {
    var id: String = ""
    @MainActor func perform() async throws -> StubResult<String> { StubResult(value: nil) }
}

@MainActor
final class AppStore {
    static let shared = AppStore()
    var injected: LocalStore?
    private var cached: LocalStore?
    private var location = 0
    private let media: MediaStore
    init(media: MediaStore? = nil) {
        self.media = media ?? MediaStore(root: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ootd-stub"))
    }
    init(temporaryRoot: URL, openMedia: @escaping @MainActor () throws -> MediaStore) {
        self.media = (try? openMedia()) ?? MediaStore(root: temporaryRoot)
    }
    var usingFallbackMemory: Bool { injected == nil && location == 1 }
    var isPersistentStore: Bool { injected != nil || location == 0 }
    func resolved() -> LocalStore? {
        if let injected { return injected }
        if let cached { return cached }
        var isDir: ObjCBool = false
        let blocked = FileManager.default.fileExists(atPath: media.storeURL.path, isDirectory: &isDir) && isDir.boolValue
        let store = LocalStore(media: media)
        cached = store
        location = blocked ? 1 : 0
        return store
    }
    func resetForTesting() { injected = nil; cached = nil; location = 0 }
}

@MainActor
enum AIServiceProvider {
    static var app = AppStore.shared
    static var vision: (LocalSettings) -> VisionService? = { _ in nil }
    static var callBudget: Duration = .seconds(12)
    static var totalBudget: Duration = .seconds(25)
    static var enqueued = [String]()
    static func enqueue(_ id: String, store: LocalStore) { enqueued.append(id) }
    static func service(write: Bool) throws -> AIService {
        guard let store = app.resolved(), app.isPersistentStore else { throw AIFailure.storage }
        if write && !store.settings.aiWriteEnabled { throw AIFailure("write_disabled", "x") }
        if !write && !store.settings.aiReadEnabled { throw AIFailure("read_disabled", "x") }
        return AIService(store: store, settings: store.settings)
    }
}

@MainActor
struct AIService {
    let store: LocalStore
    let settings: LocalSettings
    typealias Response = (AIObject, String)
    func itemJSON(_ item: WardrobeItem) -> AIObject {
        ["id": item.id, "title": item.title, "styleType": item.styleType, "colorName": item.colorName,
         "colorHex": item.colorHex, "colorGroup": ColorEngine.group(ColorValue(colorName: item.colorName,
                                                                            colorHex: item.colorHex,
                                                                            mappedPresetColor: item.mappedPresetColor)),
         "layers": item.layers, "fit": item.fit]
    }
    func listWardrobe(layer: String?, colorGroup: String?, query: String?, limit: Int?, offset: Int?) throws -> Response { ([:], "") }
    func listLooks(season: String?, onlyComplete: Bool?, limit: Int?, offset: Int?) throws -> Response { ([:], "") }
    func recommendOutfit(season: String?, limit: Int?, tendency: String?, themeColor: String?) throws -> Response { ([:], "") }
    func planTrip(season: String?, nights: Int, lookIds: [String]?, tendency: String?, themeColor: String?) throws -> Response { ([:], "") }
    func image(kind: String, id: String, size: String?) throws -> Data { Data() }
    func saveInspiration(_ input: Data, season: String?) async throws -> Response { ([:], "") }
    func saveWardrobeItem(_ input: Data, split: Bool?, fit: String?, layer: String?) async throws -> Response { ([:], "") }
}

struct IntentFixtureVision: VisionService {
    var kind: ClassifyKind = .look
    var delay: Duration = .zero
    var partial = false
    func classify(imageData: Data) async -> ClassifyKind { kind }
    func recognizeSingle(imageData: Data) async -> RecognizedGarment? {
        RecognizedGarment(styleType: "衬衫", fit: "常规", colorName: "白色", colorHex: "#fbfaf7", layers: ["inner"])
    }
    func recognizeLook(imageData: Data) async -> RecognizedLook? {
        RecognizedLook(season: nil, slots: ["outer", "inner"].map {
            RecognizedSlot(layer: $0, styleType: "衬衫", fit: "常规", colorName: "白色", colorHex: "#fbfaf7")
        })
    }
    func recognizeMulti(imageData: Data) async -> [RecognizedPiece]? {
        ["outer", "inner", "bottom"].enumerated().map { i, layer in
            RecognizedPiece(layers: [layer], styleType: partial && i == 1 ? "" : "单品", fit: "常规",
                            colorName: "白色", colorHex: "#fbfaf7",
                            bbox: partial && i == 2 ? [] : [Double(i) / 3, 0, 0.3, 1])
        }
    }
    func testConnection() async -> VisionTestResult { .unsupported }
}

@MainActor
func withAI(_ body: @MainActor (LocalStore, IntentFile) async throws -> Void) async throws {
    let media = MediaStore(root: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString))
    let previousApp = AIServiceProvider.app
    let previousVision = AIServiceProvider.vision
    defer {
        AIServiceProvider.app = previousApp
        AIServiceProvider.vision = previousVision
        AIServiceProvider.callBudget = .seconds(12)
        AIServiceProvider.totalBudget = .seconds(25)
    }
    let store = LocalStore(media: media)
    AIServiceProvider.app = AppStore(media: media)
    AIServiceProvider.app.injected = store
    AIServiceProvider.vision = { _ in IntentFixtureVision() }
    try await body(store, IntentFile(data: Data(), filename: "fixture.jpg", type: .jpeg))
}

@MainActor
func switches(_ store: LocalStore, read: Bool = true, write: Bool = true) {
    store.settings.aiReadEnabled = read
    store.settings.aiWriteEnabled = write
    store.settings.season = "winter"
}

func response(_ value: String?, error: String? = nil, file: StaticString = #filePath, line: UInt = #line) throws -> AIObject {
    guard let text = value else { throw XCTestFailure() }
    guard let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? AIObject else { throw XCTestFailure() }
    if error != nil { return object }
    return object["data"] as? AIObject ?? [:]
}

func rows(_ data: AIObject, _ key: String) throws -> [AIObject] {
    guard let rows = data[key] as? [AIObject] else { throw XCTestFailure() }
    return rows
}

@MainActor
func mediaFiles(_ store: LocalStore) throws -> [String] {
    try FileManager.default.subpathsOfDirectory(atPath: store.media.mediaRoot.path).sorted()
}
