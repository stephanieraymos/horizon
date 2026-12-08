import Foundation
import Supabase

// Horizon shares the family backend with TheGlade and Orbit.
// Project ref: ihvljgwfslxorxsorzpi. The publishable key is client-safe by design.
#if DEBUG
// DEBUG counts every request it sends (`PerfProbe.session`, horizon#2); Release
// uses the default `URLSession.shared` exactly as before.
let supabase = SupabaseClient(
    supabaseURL: URL(string: "https://ihvljgwfslxorxsorzpi.supabase.co")!,
    supabaseKey: "sb_publishable_R7d36YikY9beUIolCZt0Fw_4agU2MLz",
    options: SupabaseClientOptions(global: .init(session: PerfProbe.session))
)
#else
let supabase = SupabaseClient(
    supabaseURL: URL(string: "https://ihvljgwfslxorxsorzpi.supabase.co")!,
    supabaseKey: "sb_publishable_R7d36YikY9beUIolCZt0Fw_4agU2MLz"
)
#endif
