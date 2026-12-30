import Foundation

/// 复用本机旧后端的识图能力：地址解析、同源校验与重定向拒绝都交给 `APIClient`，
/// 这里只负责 multipart 与草稿轮询，任何失败都回落，不向上抛。
struct LocalServerVisionClient: VisionService, Sendable {
    private let address: String

    init?(address: String) {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard APIClient(trimmed) != nil else { return nil }
        self.address = trimmed
    }

    private var client: APIClient? { APIClient(address) }

    func testConnection() async -> VisionTestResult {
        guard let client = self.client else { return .failed }
        do {
            let health = try await client.health()
            return health.compatible ? .ok : .unsupported
        } catch {
            return .failed
        }
    }

    func classify(imageData: Data) async -> ClassifyKind {
        guard let object = await send("media/classify", imageData: imageData, timeout: 12),
              let kind = object["kind"] as? String else { return .unknown }
        return ClassifyKind(rawValue: kind) ?? .unknown
    }

    func recognizeSingle(imageData: Data) async -> RecognizedGarment? {
        guard let created = await send("wardrobe/analyze", imageData: imageData, timeout: 30),
              let draft = await settled(created, timeout: 30),
              let suggestion = draft["suggestion"] as? [String: Any] else { return nil }
        return sanitizeGarment(suggestion, keepPartial: false)
    }

    func recognizeLook(imageData: Data) async -> RecognizedLook? {
        guard let created = await send("looks/analyze", imageData: imageData, timeout: 30),
              let draft = await settled(created, timeout: 30),
              let suggestion = draft["suggestion"] as? [String: Any] else { return nil }
        return sanitizeLook(suggestion, keepPartial: false)
    }

    /// 旧后端没有多件拆解的兼容接口，直接给 nil，调用方转手动编辑且不丢图。
    func recognizeMulti(imageData: Data) async -> [RecognizedPiece]? {
        nil
    }

    // MARK: - 内部

    /// 建图接口：字段名固定为 file，只收 2xx 的 JSON 对象。
    private func send(_ path: String, imageData: Data, timeout: TimeInterval) async -> [String: Any]? {
        guard let client = self.client else { return nil }
        let boundary = "OOTD-" + UUID().uuidString
        let body = LocalServerVisionClient.multipart(imageData, boundary: boundary)
        guard let data = try? await client.request(path,
                                                   "POST",
                                                   body: body,
                                                   contentType: "multipart/form-data; boundary=" + boundary,
                                                   timeout: timeout) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// 建图接口立即返回草稿；`recognizing` 仍在跑时按 400ms 轮询到出结果或超时。
    private func settled(_ created: [String: Any], timeout: TimeInterval) async -> [String: Any]? {
        if created["recognizing"] as? Bool != true { return created }
        guard let id = created["draftId"] as? String, !id.isEmpty else { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if Task.isCancelled { return nil }
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard let draft = await fetchDraft(id) else { return nil }
            if draft["recognizing"] as? Bool != true { return draft }
        }
        return nil
    }

    private func fetchDraft(_ id: String) async -> [String: Any]? {
        guard let client = self.client,
              id.range(of: #"^[a-z0-9-]{1,64}$"#, options: .regularExpression) != nil else {
            return nil
        }
        guard let data = try? await client.request("drafts/" + id, "GET", timeout: 12) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func multipart(_ data: Data, boundary: String) -> Data {
        var body = Data()
        body.append(Data(("--" + boundary + "\r\n").utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"image.jpg\"\r\n".utf8))
        body.append(Data("Content-Type: image/jpeg\r\n\r\n".utf8))
        body.append(data)
        body.append(Data(("\r\n--" + boundary + "--\r\n").utf8))
        return body
    }
}