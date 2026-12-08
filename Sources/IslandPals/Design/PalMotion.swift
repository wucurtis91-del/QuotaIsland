import SwiftUI

enum PalMotion {
    static let lensLead  = Animation.spring(response: 0.26, dampingFraction: 0.84)
    static let lensTrail = Animation.spring(response: 0.46, dampingFraction: 0.70)
    static let page      = Animation.easeOut(duration: 0.22)
    static let morph     = Animation.spring(response: 0.36, dampingFraction: 0.80)
}
