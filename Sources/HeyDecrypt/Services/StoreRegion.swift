import Foundation

/// App Store regions used for search, pricing and browsing.
enum StoreRegion {
    static let codes: [String] = """
    AE AF AG AI AL AM AO AR AT AU AZ BA BB BD BE BF BG BH BJ BM BN BO BR BS BT BW BY BZ CA CD CG CH CI CL CM CN CO \
    CR CV CY CZ DE DK DM DO DZ EC EE EG ES FI FJ FM FR GA GB GD GE GH GM GR GT GW GY HK HN HR HU ID IE IL IN IQ \
    IS IT JM JO JP KE KG KH KN KR KW KY KZ LA LB LC LI LK LR LT LU LV LY MA MD ME MG MK ML MM MN MO MR MS MT MU MV \
    MW MX MY MZ NA NE NG NI NL NO NP NR NZ OM PA PE PG PH PK PL PT PW PY QA RO RS RU RW SA SB SC SE SG SI SK SL \
    SN SR ST SV SZ TC TD TH TJ TM TN TO TR TT TW TZ UA UG US UY UZ VC VE VG VN VU XK YE ZA ZM ZW
    """.split(separator: " ").map(String.init)

    private static let validCodes = Set(codes)

    static func normalize(_ raw: String) -> String? {
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return validCodes.contains(code) ? code : nil
    }

    static func name(_ code: String) -> String {
        let upper = code.uppercased()
        let localized = Locale.current.localizedString(forRegionCode: upper) ?? upper
        return localized
    }

    static func flag(_ code: String) -> String {
        code.uppercased().unicodeScalars.compactMap { UnicodeScalar(127_397 + $0.value) }.map(String.init).joined()
    }

    static func sortedCodes() -> [String] {
        codes.sorted {
            let left = name($0)
            let right = name($1)
            let order = left.localizedStandardCompare(right)
            return order == .orderedSame ? $0 < $1 : order == .orderedAscending
        }
    }
}
