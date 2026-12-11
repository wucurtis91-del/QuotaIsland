import Foundation

/// Bounded, in-memory diagnostics. Show just the short session identifier so the
/// history is usable even with conversation snippets turned off.
struct SessionEvent: Identifiable {
    let id = UUID()
    let date: Date
    let agent: AgentKind
    let suffix: String
    let message: String
}
