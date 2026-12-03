import Foundation

public enum L10n {
    private static let bundle = Bundle.main.url(forResource: "Yume_YumeCore", withExtension: "bundle")
        .flatMap(Bundle.init(url:)) ?? .module

    public static func text(_ key: String.LocalizationValue) -> String {
        String(localized: key, bundle: bundle)
    }
}
