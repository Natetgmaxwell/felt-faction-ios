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
        guard let url = URL(string: BuildConfig.supabaseURL) else {
            fatalError("Invalid SUPABASE_URL: \(BuildConfig.supabaseURL)")
        }
        return SupabaseClient(
            supabaseURL: url,
            supabaseKey: BuildConfig.supabaseAnonKey
        )
    }()
}
