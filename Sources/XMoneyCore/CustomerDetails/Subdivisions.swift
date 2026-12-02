import Foundation
import OSLog

package struct Subdivision: Equatable, Sendable {
    package let name: String
    package let aliases: [String]
}

package enum Subdivisions {
    private struct Stored: Decodable {
        let name: String
        let aliases: [String]?
    }

    private static let logger = Logger(subsystem: "com.xmoney.paymentsheet", category: "customer-details")

    private static let byCountry: [String: [Subdivision]] = load()

    /// Reads the table once. Call from a background task to keep the first form build off the main thread.
    package static func warmUp() {
        _ = byCountry
    }

    /// False when the bundled table could not be read. Region is then not collected, so Pay is not blocked.
    package static func hasRegions(countryCode: String) -> Bool {
        !list(countryCode: countryCode).isEmpty
    }

    package static func list(countryCode: String) -> [Subdivision] {
        let code = countryCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return byCountry[code] ?? []
    }

    package static func find(countryCode: String, value: String) -> Subdivision? {
        let needle = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return nil }
        let lower = needle.lowercased()
        for entry in list(countryCode: countryCode) {
            if entry.name.lowercased() == lower { return entry }
            if entry.aliases.contains(where: { $0.lowercased() == lower }) { return entry }
        }
        return nil
    }

    package static func regionName(countryCode: String, administrativeArea: String) -> String? {
        find(countryCode: countryCode, value: administrativeArea)?.name
    }

    package static func isSelectionComplete(countryCode: String, regionValue: String) -> Bool {
        regionName(countryCode: countryCode, administrativeArea: regionValue) != nil
    }

    private static func load() -> [String: [Subdivision]] {
        decode(url: CoreAssets.bundle.url(forResource: "subdivisions", withExtension: "json")) { message in
            logger.error("\(message, privacy: .public)")
            assertionFailure(message)
        }
    }

    /// A missing or undecodable table is reported through `onFailure` and yields no regions.
    static func decode(url: URL?, onFailure: (String) -> Void) -> [String: [Subdivision]] {
        guard let url else {
            onFailure("subdivisions.json is missing from the XMoneyCore bundle. Regions are not collected.")
            return [:]
        }
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: [Stored]].self, from: data) else {
            onFailure("subdivisions.json could not be decoded. Regions are not collected.")
            return [:]
        }
        var result: [String: [Subdivision]] = [:]
        for (code, entries) in decoded {
            result[code] = entries.map { Subdivision(name: $0.name, aliases: $0.aliases ?? []) }
        }
        return result
    }
}
