import Foundation

/// The names of countries and cities in the phone's own language, from Natural Earth (public domain) and the system.
struct LocalNames: Sendable {
    /// Two letters, "zht" for traditional Chinese.
    let language: String
    private let locale: Locale
    private let countries: [String: String]
    private let cities: [String: String]

    /// Nil where the names would be English anyway. `preferred` is like "es-MX".
    init?(_ table: Data, preferred: String) {
        let parts = preferred.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
        guard let first = parts.first?.lowercased(), first != "en" else { return nil }
        let traditional = first == "zh" && !parts.contains("Hans") && (parts.contains("Hant") || parts.contains("TW") || parts.contains("HK") || parts.contains("MO"))
        language = traditional ? "zht" : first
        locale = Locale(identifier: preferred)
        var countries: [String: String] = [:], cities: [String: String] = [:]
        let lines = String(decoding: table, as: UTF8.self).split(separator: "\n")
        // Without a column for it, countries still have the system's names.
        if let head = lines.first, let k = head.split(separator: "\t", omittingEmptySubsequences: false).firstIndex(of: Substring(traditional ? "zht" : first)) {
            for line in lines.dropFirst() {
                let c = line.split(separator: "\t", omittingEmptySubsequences: false)
                guard c.count > k, !c[k].isEmpty, let kind = c[0].first else { continue }
                let name = String(c[0].dropFirst())
                if kind == "c" { countries[name] = countries[name] ?? String(c[k]) } else { cities[name] = cities[name] ?? String(c[k]) }
            }
        }
        self.countries = countries
        self.cities = cities
    }

    /// The system's names are the short ones people use: "China" rather than "People's Republic of China".
    func country(_ name: String, code: String) -> String {
        if code.count == 2, let own = locale.localizedString(forRegionCode: code), !own.isEmpty, own != code { return own }
        return countries[name] ?? name
    }

    func city(_ name: String) -> String { cities[name] ?? name }

    func places(_ p: PlaceNames, _ map: CountryMap) -> PlaceNames {
        let codes = Dictionary(map.countries.map { ($0.name, $0.code) }, uniquingKeysWith: { a, _ in a })
        return p.renamed { $0.isCountry ? country($0.name, code: codes[$0.name] ?? "") : city($0.name) }
    }
}
