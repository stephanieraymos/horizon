import Foundation

/// `Date >=` and `<=` compile to back-deployment thunks that call a WEAK Foundation
/// symbol; on the iOS 27.2 beta simulator that symbol is missing and the call jumps
/// to address 0 (SIGSEGV at launch, via CountdownBuilder and the widget publisher).
/// `<`, `>` and `==` are ordinary strong symbols (checked with `nm` on the app
/// binary), so app code compares dates through these instead of `>=` / `<=`.
/// Generic code (`ClosedRange.contains`, `max`, sorting) runs inside the OS's own
/// Foundation and is not affected.
extension Date {
    /// `self >= other`, without the back-deployed operator.
    func isOnOrAfter(_ other: Date) -> Bool { !(self < other) }
    /// `self <= other`, without the back-deployed operator.
    func isOnOrBefore(_ other: Date) -> Bool { !(other < self) }
}
