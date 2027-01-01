import Foundation

// A Foundation-only process: never create NSApplication or load Sapphire code.
func argument(_ name: String) -> String? {
    guard let index = CommandLine.arguments.firstIndex(of: name),
          index + 1 < CommandLine.arguments.count else { return nil }
    return CommandLine.arguments[index + 1]
}

let product: Bundle
if let path = argument("--app") {
    guard let bundle = Bundle(path: path) else {
        fputs("Cannot read product bundle: \(path)\n", stderr)
        exit(2)
    }
    product = bundle
} else {
    product = .main
}
let expectedLanguage = argument("--expected-language") ?? "en"
/// Expected value for the language this process is asked to verify.
func pick(_ english: String, _ simplified: String, _ traditional: String) -> String {
    switch expectedLanguage {
    case "zh-Hans": simplified
    case "zh-Hant": traditional
    default: english
    }
}
/// Every language the product ships compiled resources for.
let shippedLanguages = ["en", "zh-Hans", "zh-Hant", "de", "es", "fr", "it", "ja", "ko", "pt-BR", "ru", "tr", "nl", "pl", "uk", "sv", "da", "nb", "fi", "cs", "el", "hu", "ro", "ca", "hr", "sk", "id", "vi", "th", "hi"]
var checks: [[String: Any]] = []
func check(_ name: String, _ actual: String, _ expected: String, scope: String) {
    checks.append([
        "name": name, "scope": scope, "actual": actual,
        "expected": expected, "passed": actual == expected
    ])
}

check("General", String(localized: "General", bundle: product),
      pick("General", "通用", "一般"), scope: "product")
check("Search settings", String(localized: "Search settings", bundle: product),
      pick("Search settings", "搜索设置", "搜尋設定"), scope: "product")
check("Quit", String(localized: "Quit", bundle: product),
      pick("Quit", "退出", "結束"), scope: "product")
check("NSCameraUsageDescription",
      product.object(forInfoDictionaryKey: "NSCameraUsageDescription") as? String ?? "<missing>",
      pick("Sapphire uses the camera for the Mirror widget so you can see yourself in the notch.",
           "Sapphire 使用摄像头提供镜子小组件，让你能在刘海区域看到自己。",
           "Sapphire 使用相機提供「鏡子」小工具，讓你可以在瀏海區域中看到自己。"),
      scope: "product")

check("missing-key-default",
      String(localized: "fixture.absent", defaultValue: "English fallback",
             table: "ProbeFixtures", bundle: .main),
      "English fallback", scope: "fixture")
check("missing-Chinese-translation",
      String(localized: "fixture.untranslated", defaultValue: "English-only fixture",
             table: "ProbeFixtures", bundle: .main),
      "English-only fixture", scope: "fixture")

for count: Int64 in [0, 1, 2, 1000] {
    // Grouping follows the region, not the language: the unsupported-language scenario runs in Iceland.
    let thousand = switch Locale.current.region?.identifier {
    case "FR": "1\u{202F}000"
    case "IS": "1.000"
    default: "1,000"
    }
    let number = count == 1000 ? thousand : String(count)
    let expected = pick("\(number) \(count == 1 ? "item" : "items")", "\(number)个项目", "\(number)個項目")
    check("NFiles-\(count)",
          String(localized: "NFiles", defaultValue: "\(count) files", bundle: product),
          pick("\(number) files", "\(number) 个文件", "\(number) 個檔案"),
          scope: "product")
    check("focus-history-sessions-\(count)",
          String(localized: "\(String(count)) sessions", bundle: product),
          pick("\(count) sessions", "\(count) 次专注", "\(count) 次專注"),
          scope: "product")
    check("plural-interpolation-\(count)",
          String(localized: "fixture.count", defaultValue: "\(count) items",
                 table: "ProbeFixtures", bundle: .main),
          expected, scope: "fixture")
    let format = NSLocalizedString("fixture.count", tableName: "ProbeFixtures",
                                   bundle: .main, value: "%lld items", comment: "")
    check("plural-NSLocalizedString-\(count)",
          String.localizedStringWithFormat(format, count), expected, scope: "fixture")
}

let name = "项目 100% %@ 🧪 General"
let count: Int64 = 2
check("two-argument-reorder-and-verbatim-name",
      String(localized: "fixture.destination", defaultValue: "Move \(count) items to \(name)",
             table: "ProbeFixtures", bundle: .main),
      pick("Move \(count) items to \(name)", "移到\(name)：\(count)个项目", "移到\(name)：\(count)個項目"),
      scope: "fixture")

let archiveName = "报告 100% %@ 🧪 .zip"
check("archive-file-name-verbatim",
      String(localized: "Extracting \(archiveName)…", bundle: product),
      pick("Extracting \(archiveName)…", "正在解压 \(archiveName)…", "正在解壓縮 \(archiveName)…"),
      scope: "product")
let step = 2, total = 7
check("step-two-parameter-order",
      String(localized: "Step \(step) of \(total)", bundle: product),
      pick("Step 2 of 7", "第 2 步，共 7 步", "第 2 步，共 7 步"), scope: "product")
check("weather-semantic-key-default",
      String(localized: "weather.condition.clear", defaultValue: "Clear", bundle: product),
      pick("Clear", "晴", "晴"), scope: "product")

let speakerName = "客厅 100% %@ 🎵 General"
check("spotify-transferred-device-name-verbatim",
      String(localized: "Playback moved to \(speakerName).", bundle: product),
      pick("Playback moved to \(speakerName).", "已切换到 \(speakerName) 播放。", "已將播放移至 \(speakerName)。"),
      scope: "product")
let playbackError = "HTTP 429: %@ / 100% 🔒"
check("spotify-switch-error-detail-verbatim",
      String(localized: "Couldn’t switch device: \(playbackError)", bundle: product),
      pick("Couldn’t switch device: \(playbackError)", "无法切换设备：\(playbackError)", "無法切換裝置：\(playbackError)"),
      scope: "product")

check("selected-product-language", product.preferredLocalizations.first ?? "<missing>",
      expectedLanguage, scope: "product")
check("selected-fixture-language", Bundle.main.preferredLocalizations.first ?? "<missing>",
      expectedLanguage, scope: "fixture")
check("requested-region", Locale.current.region?.identifier ?? "<missing>",
      Locale(identifier: argument("-AppleLocale") ?? "").region?.identifier ?? "<missing>",
      scope: "process")

func resources(_ bundle: Bundle, table: String) -> [String: String] {
    var paths: [String: String] = [:]
    for language in shippedLanguages {
        for ext in ["strings", "stringsdict"] {
            let key = "\(language)/\(table).\(ext)"
            if let root = bundle.resourceURL {
                let path = root.appendingPathComponent("\(language).lproj/\(table).\(ext)").path
                if FileManager.default.fileExists(atPath: path) { paths[key] = path }
            }
        }
    }
    return paths
}

let productResources = resources(product, table: "Localizable")
let infoResources = resources(product, table: "InfoPlist")
for language in shippedLanguages {
    check("compiled-Localizable-\(language)",
          String(productResources.keys.contains { $0.hasPrefix("\(language)/") }),
          "true", scope: "product")
    check("compiled-InfoPlist-\(language)",
          String(infoResources["\(language)/InfoPlist.strings"] != nil),
          "true", scope: "product")
}
let passed = checks.allSatisfy { $0["passed"] as? Bool == true }
let result: [String: Any] = [
    "passed": passed, "checks": checks,
    "arguments": Array(CommandLine.arguments.dropFirst()),
    "preferredLanguages": Locale.preferredLanguages,
    "locale": Locale.current.identifier,
    "productBundle": product.bundleURL.path,
    "productLocalizations": product.localizations,
    "productPreferredLocalizations": product.preferredLocalizations,
    "productDevelopmentLocalization": product.developmentLocalization ?? "<missing>",
    "productResources": productResources, "infoPlistResources": infoResources,
    "fixtureBundle": Bundle.main.bundleURL.path,
    "fixtureResources": resources(.main, table: "ProbeFixtures")
]
let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
FileHandle.standardOutput.write(data)
FileHandle.standardOutput.write(Data("\n".utf8))
exit(passed ? 0 : 1)
