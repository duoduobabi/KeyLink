import Foundation

/// 配置持久化：存在 Application Support/KeyLink/config.json
/// 只静默保存用户对每条规则的开关，以及开机自启等设置；不向用户暴露配置文件本身。
final class ConfigStore {
    private let fileURL: URL
    private var cached: AppConfig

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = appSupport.appendingPathComponent("KeyLink", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("config.json")
        let loaded = Self.load(from: fileURL)
        cached = loaded.map(Self.migrate) ?? AppConfig(rules: Presets.rules)
        save() // 首次运行写出默认配置（含迁移结果）
    }

    var config: AppConfig { cached }

    func update(_ newConfig: AppConfig) {
        cached = newConfig
        save()
    }

    /// 升级迁移：预设是规则技术定义的唯一来源（键码/修饰键/动作/文案），
    /// 配置里只保留用户对每条规则的 enabled 开关。
    /// 这样修正预设里的规则（例如 alt-grave 从 keyCombo 改为 heldKeyCombo）后，
    /// 老配置启动时会自动同步新定义，无需用户手动重置配置。
    /// 副作用：配置中不在预设里的规则会被丢弃——本项目目前没有自定义规则 UI，安全。
    private static func migrate(_ config: AppConfig) -> AppConfig {
        var result = config
        result.rules = Presets.rules.map { preset in
            var rule = preset
            if let saved = config.rules.first(where: { $0.id == preset.id }) {
                rule.enabled = saved.enabled
            }
            return rule
        }
        return result
    }

    private func save() {
        guard let data = try? JSONEncoder.pretty.encode(cached) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    private static func load(from url: URL) -> AppConfig? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(AppConfig.self, from: data)
    }
}

extension JSONEncoder {
    static let pretty: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()
}
