import Foundation

/// National phone rules from `phone-validation.utils.js`.
/// One leading 0 is dropped only when 6–15 digits remain. A leading `+` is
/// not formatting, so a pasted international number stays invalid.
package enum PhoneNumber {
    package static let minDigits = 6

    private static func isASCIIDigit(_ character: Character) -> Bool {
        character.isASCII && character.isNumber
    }
    package static let maxDigits = 15

    package static func normalizeNationalDigits(_ nationalInput: String) -> String {
        let withoutFormatting = nationalInput.replacingOccurrences(
            of: "[\\s\\-().]",
            with: "",
            options: .regularExpression
        )
        return withoutFormatting.filter(Self.isASCIIDigit)
    }

    /// Italian numbers include the leading 0 in the international form (`+39 06 ...`), so it is never a trunk prefix.
    package static let countriesKeepingTrunkZero: Set<String> = ["IT", "SM", "VA"]

    package static func keepsTrunkZero(countryCode: String?) -> Bool {
        guard let countryCode else { return false }
        return countriesKeepingTrunkZero.contains(countryCode.uppercased())
    }

    /// Drops one leading 0 only when 6–15 digits remain, unless the country keeps it.
    package static func formatNationalForPayload(_ digits: String, keepsTrunkZero: Bool = false) -> String {
        guard !digits.isEmpty else { return "" }
        guard !keepsTrunkZero, digits.hasPrefix("0") else { return digits }
        let stripped = String(digits.dropFirst())
        if stripped.count >= minDigits && stripped.count <= maxDigits {
            return stripped
        }
        return digits
    }

    package static func isNationalValid(_ nationalInput: String) -> Bool {
        let trimmed = nationalInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let withoutFormatting = trimmed.replacingOccurrences(
            of: "[\\s\\-().]",
            with: "",
            options: .regularExpression
        )
        guard withoutFormatting.allSatisfy(Self.isASCIIDigit), !withoutFormatting.isEmpty else { return false }
        return withoutFormatting.count >= minDigits && withoutFormatting.count <= maxDigits
    }

    /// `+{dial}{national}`. Empty when either part is missing.
    package static func payload(dialCode: String?, nationalInput: String, countryCode: String? = nil) -> String {
        guard let dialCode, !dialCode.isEmpty else { return "" }
        let national = formatNationalForPayload(
            normalizeNationalDigits(nationalInput),
            keepsTrunkZero: keepsTrunkZero(countryCode: countryCode)
        )
        guard !national.isEmpty else { return "" }
        return "+\(dialCode)\(national)"
    }

    /// Wallet contacts carry whatever the shopper typed: `+40 722 123 456`, `0040 722…`, or a national `(415) 555-1212`.
    /// International numbers are kept as `+digits`. A national number takes `defaultCountry`'s dial code.
    /// Returns nil when the number cannot be placed in a country.
    package static func e164(wallet raw: String, defaultCountry: String) -> (e164: String, country: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let digits = normalizeNationalDigits(trimmed)
        guard !digits.isEmpty else { return nil }
        let region = defaultCountry.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()

        if trimmed.hasPrefix("+") || trimmed.hasPrefix("00") {
            let international = trimmed.hasPrefix("+") ? digits : String(digits.dropFirst(2))
            guard let parsed = CustomerDetailsResolver.parsePhone("+" + international, preferredCountryCode: region) else {
                return nil
            }
            return ("+" + international, parsed.country)
        }
        guard let country = Countries.byCode(region) else { return nil }
        let result = payload(dialCode: country.dialCode, nationalInput: digits, countryCode: country.code)
        return result.isEmpty ? nil : (result, country.code)
    }
}
