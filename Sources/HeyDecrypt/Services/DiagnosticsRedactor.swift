import Foundation

/// Removes account credentials and personal identifiers from diagnostics before
/// they are stored, displayed, copied, or shared.
enum DiagnosticsRedactor {
    private static let rules: [(NSRegularExpression, String)] = {
        let specs: [(String, String)] = [
            // Header / cookie values.
            ("(?im)((?:set-)?cookie\\s*[:=]\\s*)[^\\n]+", "$1‹redacted›"),
            ("(?im)(authorization\\s*[:=]\\s*(?:bearer\\s+)?)\\S+", "$1‹redacted›"),
            ("(?i)(x-session-id\\s*[:=]\\s*)[^\\s,;]{4,}", "$1‹redacted›"),
            ("(?i)(x-session-digest\\s*[:=]\\s*)[^\\s,;]{4,}", "$1‹redacted›"),
            ("(?i)(x-apple-amd-m\\s*[:=]\\s*)\\S+", "$1‹redacted›"),
            ("(?i)(x-token\\s*[:=]\\s*)[^\\s,;]{4,}", "$1‹redacted›"),

            // Key/value and JSON secrets.
            ("(?i)([\"']?(?:password|passwd|pwd|passcode|secret|token|access_token|refresh_token|id_token|api_key|apikey|authcode|auth_code|verificationcode|verification_code|verificationCode|otp|appleid|apple_id|email|dsid|adsid|sessionid|session_id|session)[\"']?\\s*[:=]\\s*[\"']?)[^\"'\\s,;&}]+", "$1‹redacted›"),

            // Credentials embedded in URLs.
            ("(?i)(https?://)[^/@\\s:]+:[^/@\\s]+@", "$1‹redacted›@"),
            ("(?i)([?&](?:accessKey|signature|expires|policy|token|key|sig|auth|password|account|dsid|session|sessionId|code)=)[^&\\s\"']+", "$1‹redacted›"),
            ("(?i)((?:\\b|&)(?:password|passwd|pwd|token|access_token|refresh_token|auth|authcode|otp|verificationcode|email|dsid|adsid|account|sessionid)=)[^&\\s\"']+", "$1‹redacted›"),

            // Tokens and identifiers.
            ("\\beyJ[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}\\b", "‹jwt›"),
            ("(?i)(mt-tkn-|mz_at0-|mz_at_mau-|mz_at_ssl-)\\d{5,}(\\d{4})\\b", "$1…$2"),
            ("(?i)(adsid\\s*[:=]\\s*)\\d{4,}", "$1‹redacted›"),
            ("(?i)(dsId\\s*=\\s*)\\d{5,}(\\d{4})\\b", "$1…$2"),
            ("(?i)(\"?dpInfo\"?\\s*[:=]\\s*\"?)[A-Za-z0-9+/=_-]{8,}", "$1‹redacted›"),
            ("(?i)(\"?sinf\"?\\s*[:=]\\s*\"?)[A-Za-z0-9+/=<>_-]{12,}", "$1‹redacted›"),
            ("[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}", "‹email›"),
            ("(/accounts/)[0-9a-fA-F-]{8,}", "$1‹account›"),
            ("(/Shared/AppGroup/)[0-9A-Fa-f-]{8,}", "$1‹container›"),
            ("(?i)(vendor\\s*=\\s*)[0-9a-f]{12,}", "$1‹redacted›"),
            ("(?i)(identity\\s+)\\d{5,}(\\d{4}):[0-9a-f]{16,}", "$1…$2:‹udid›")
        ]
        return specs.compactMap { pattern, template in
            (try? NSRegularExpression(pattern: pattern)).map { ($0, template) }
        }
    }()

    static func redact(_ text: String) -> String {
        var output = TFRedaction.clean(text)
        for (regex, template) in rules {
            let range = NSRange(output.startIndex..., in: output)
            output = regex.stringByReplacingMatches(in: output, range: range, withTemplate: template)
        }
        if output.count > 2_000_000 {
            output = String(output.prefix(2_000_000))
        }
        return output
    }
}
