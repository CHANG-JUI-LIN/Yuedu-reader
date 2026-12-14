import Foundation

struct ImportedTTSSource: Identifiable, Codable, Equatable {
    let id: String
    let name: String
    let urlTemplate: String
    let headers: [String: String]
    let loginUi: String?
    let loginUrl: String?
    let loginCheckJs: String?
    /// Legado `HttpTTS.jsLib`: shared helper functions the `url` rule may call. Upstream
    /// injects it into the scope of every rule evaluation (`BaseSource.evalJS`), which is why
    /// nothing else needs to be executed to make those helpers exist.
    let jsLib: String?
    let contentType: String?
    let concurrentRate: String?
    /// Legado `HttpTTS.lastUpdateTime`: the author-declared update stamp, in milliseconds.
    /// Used only to tell 「更新」 from 「已有」 in the import confirmation list. `0` means the
    /// JSON declared none — see `TTSSourceJSONParser` for what it substitutes there.
    let lastUpdateTime: Int64

    init(
        name: String,
        urlTemplate: String,
        sourceID: String? = nil,
        headers: [String: String] = [:],
        loginUi: String? = nil,
        loginUrl: String? = nil,
        loginCheckJs: String? = nil,
        jsLib: String? = nil,
        contentType: String? = nil,
        concurrentRate: String? = nil,
        lastUpdateTime: Int64 = 0
    ) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = trimmedName.isEmpty ? "TTS" : trimmedName
        self.urlTemplate = trimmedURL
        self.headers = headers
        self.loginUi = loginUi
        self.loginUrl = loginUrl
        self.loginCheckJs = loginCheckJs
        self.jsLib = jsLib
        self.contentType = contentType
        self.concurrentRate = concurrentRate
        self.lastUpdateTime = lastUpdateTime
        let stableID = sourceID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = stableID?.isEmpty == false ? stableID! : "\(self.name)|\(trimmedURL)"
    }

    enum CodingKeys: String, CodingKey {
        case id, name, urlTemplate, headers
        case loginUi, loginUrl, loginCheckJs, jsLib, contentType, concurrentRate
        case lastUpdateTime
    }

    /// Hand-written so a field added after release stays readable. The persisted form is one
    /// `[ImportedTTSSource]` blob decoded with `try?`, so a single missing key would throw and
    /// take *every* imported voice source with it — the synthesised decoder requires each
    /// non-optional key to be present, including ones older builds never wrote.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        urlTemplate = try container.decode(String.self, forKey: .urlTemplate)
        headers = try container.decodeIfPresent([String: String].self, forKey: .headers) ?? [:]
        loginUi = try container.decodeIfPresent(String.self, forKey: .loginUi)
        loginUrl = try container.decodeIfPresent(String.self, forKey: .loginUrl)
        loginCheckJs = try container.decodeIfPresent(String.self, forKey: .loginCheckJs)
        jsLib = try container.decodeIfPresent(String.self, forKey: .jsLib)
        contentType = try container.decodeIfPresent(String.self, forKey: .contentType)
        concurrentRate = try container.decodeIfPresent(String.self, forKey: .concurrentRate)
        // Absent in anything stored before the import confirmation list shipped. `0` reads as
        // "no declared stamp", which is exactly what those records are.
        lastUpdateTime = try container.decodeIfPresent(Int64.self, forKey: .lastUpdateTime) ?? 0
    }
}
