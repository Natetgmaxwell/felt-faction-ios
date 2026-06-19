import Foundation
import Supabase

/// The single, shared Supabase client. Created once at app launch
/// and reused for all database / auth / storage calls.
///
/// The URL and anon key come from a `Supabase.xcconfig` file that
/// is bundled as a resource and read at runtime (see
/// `BuildConfig` + `XcconfigParser`). The service-role key never
/// lives in the app — it lives only in Supabase Edge Functions.
enum AppSupabase {
    static let client: SupabaseClient = {
        guard let url = URL(string: BuildConfig.supabaseURL) else {
            fatalError("Invalid SUPABASE_URL: \(BuildConfig.supabaseURL)")
        }
        return SupabaseClient(
            supabaseURL: url,
            supabaseKey: BuildConfig.supabaseAnonKey,
            // 2026-06-19: 4603 fix. The supabase-swift
            // AuthClient (v2.x) emits a "FeltFaction - 4603"
            // warning on every app launch by default:
            //   "Initial session emitted after attempting
            //    to refresh the local stored session.
            //    This is incorrect behavior and will be
            //    fixed in the next major release since
            //    it's a breaking change."
            //
            // The opt-in is `emitLocalSessionAsInitialSession:
            // true` — once set, the local session is
            // always emitted (regardless of validity or
            // expiration), and the iOS app needs to
            // check `session.isExpired` itself.
            //
            // Why opt in: the prior behavior was
            // "silently sign the user out if their
            // stored session is expired" — FeltFaction
            // uses session refresh in the background,
            // and an expired-but-stored session is
            // the common case (member opens the app
            // days after their last visit). The new
            // behavior matches what the user's
            // OnboardingView already does (it
            // separately checks `currentMember` on
            // app launch + has a "Sign in" path for
            // expired sessions).
            //
            // PR reference:
            //   https://github.com/supabase/supabase-swift/pull/822
            options: SupabaseClientOptions(
                auth: .init(
                    emitLocalSessionAsInitialSession: true
                )
            )
        )
    }()
}

/// Build-time configuration. Reads the Supabase URL and anon key
/// from the bundled `Supabase.xcconfig` file at runtime.
///
/// **Why data-file instead of Info.plist?**
/// The xcconfig → Info.plist flow requires the xcconfig to be wired
/// as the build configuration's `baseConfigurationReference` in
/// the pbxproj. XcodeGen's `configs:` key in `project.yml` is
/// supposed to do this, but in practice it silently fails to
/// generate the `baseConfigurationReference` — the pbxproj has
/// zero entries for the xcconfig, so `$(SUPABASE_ANON_KEY)` in
/// Info.plist resolves to empty at build time.
///
/// The data-file approach is more reliable: the xcconfig is
/// bundled as a resource, read at runtime, parsed. No build
/// configuration wiring required. The anon key is the *public*
/// key (safe to ship in the bundle).
enum BuildConfig {
    /// The Supabase project URL.
    static let supabaseURL: String = {
        guard let value = XcconfigParser.value(for: "SUPABASE_URL"),
              !value.isEmpty
        else {
            fatalError("""
                SUPABASE_URL missing or empty. Check that
                Supabase.xcconfig is bundled with the app and
                contains SUPABASE_URL = https://...
                """)
        }
        return value
    }()

    /// The Supabase anon (public) key. Safe to ship — RLS is
    /// what keeps the data private.
    static let supabaseAnonKey: String = {
        guard let value = XcconfigParser.value(for: "SUPABASE_ANON_KEY"),
              !value.isEmpty
        else {
            fatalError("""
                SUPABASE_ANON_KEY missing or empty. Check that
                Supabase.xcconfig is bundled with the app and
                contains SUPABASE_ANON_KEY = eyJ...
                See Supabase.xcconfig.example for the template.
                """)
        }
        return value
    }()
}

/// Parses a `.xcconfig` file at runtime. Supports:
/// - `KEY = value`
/// - `KEY = "quoted value"`
/// - `//` and `#` comments
/// - Empty lines
///
/// The parser is deliberately minimal — the xcconfig is the only
/// place the Supabase credentials live, and we only need the two
/// keys.
enum XcconfigParser {
    /// Read the value for a key from the bundled `Supabase.xcconfig`.
    /// Returns nil if the file is missing, the key is missing, or
    /// the value is empty.
    static func value(for key: String) -> String? {
        guard let url = Bundle.main.url(forResource: "Supabase", withExtension: "xcconfig"),
              let content = try? String(contentsOf: url, encoding: .utf8)
        else {
            return nil
        }
        return parse(content: content, key: key)
    }

    /// Parse an xcconfig string for a specific key. Exposed for
    /// testing.
    static func parse(content: String, key: String) -> String? {
        for rawLine in content.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            // Skip empty lines and comments
            if line.isEmpty { continue }
            if line.hasPrefix("//") { continue }
            if line.hasPrefix("#") { continue }
            // Find the first `=`
            guard let equalsIdx = line.firstIndex(of: "=") else { continue }
            let lineKey = line[..<equalsIdx]
                .trimmingCharacters(in: .whitespaces)
            if lineKey != key { continue }
            let rawValue = line[line.index(after: equalsIdx)...]
                .trimmingCharacters(in: .whitespaces)
            // Strip surrounding quotes
            let unquoted: String
            if rawValue.hasPrefix("\"") && rawValue.hasSuffix("\"") && rawValue.count >= 2 {
                unquoted = String(rawValue.dropFirst().dropLast())
            } else {
                unquoted = rawValue
            }
            return unquoted.isEmpty ? nil : unquoted
        }
        return nil
    }
}
