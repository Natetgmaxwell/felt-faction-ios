import Foundation
import Supabase

/// The single, shared Supabase client. Created once at app launch
/// and reused for all database / auth / storage calls.
///
/// The URL and anon key come from `Bundle.main.infoDictionary`
/// (configured in Info.plist, populated at build time). The
/// service-role key never lives in the app — it lives only in
/// Supabase Edge Functions.
enum AppSupabase {
    static let client: SupabaseClient = {
        guard let urlString = Bundle.main.object(forInfoDictionaryKey: "SUPABASE_URL") as? String,
              let url = URL(string: urlString),
              let anonKey = Bundle.main.object(forInfoDictionaryKey: "SUPABASE_ANON_KEY") as? String
        else {
            fatalError("""
                Supabase URL or anon key missing from Info.plist.
                Add SUPABASE_URL and SUPABASE_ANON_KEY to FeltFaction/Resources/Info.plist
                before running the app.
                """)
        }
        return SupabaseClient(
            supabaseURL: url,
            supabaseKey: anonKey
        )
    }()
}
