import CoreGraphics
enum AgentKind { case claude, codex, antigravity }
enum PalContent: Equatable { case stand(eyeDX: CGFloat, eyeDY: CGFloat); case frozenStand }
struct PalLook { var agent: AgentKind; var content: PalContent; var flipX: Bool; var outlined: Bool }
struct PalFrame { var pos: CGPoint; var cell: CGFloat; var sx: CGFloat; var sy: CGFloat; var look: PalLook
    var rotation: CGFloat; var pivotTop: Bool; var opacity: CGFloat; var snapCell: Bool }
struct ClipFrame { var content: PalContent }
enum StageSpriteCache {
    static func stageClip(for: AgentKind, path: String) -> Int? { nil }
    static func clipDuration(for: AgentKind, path: String) -> Double? { nil }
    static func clipContent(for: AgentKind, path: String, elapsed: Double) -> ClipFrame? { nil }
}
public enum Ease { case easeOut, easeInOut
    public func apply(_ t: CGFloat) -> CGFloat { let x = max(0, min(1, t)); switch self { case .easeOut: return 1 - (1 - x) * (1 - x); case .easeInOut: return x * x * (3 - 2 * x) } } }
