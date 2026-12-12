import SwiftUI

/// 134×88 pt burst stage. All characters come from their installed packs.
/// Props and paths snap to a 2 pt grid, including during coordinated motion.
enum ProjectMoments {
    static func draw(_ p:Painter,moment:IslandMoment,age:Double,reduceMotion:Bool,
                     pack:(AgentKind)->CompiledPack? = MascotPacks.pack) -> Bool {
        let t = reduceMotion ? 3.45 : max(0,age)
        let gold = Color(red:0.98,green:0.78,blue:0.46)
        let paper = Color(red:0.95,green:0.95,blue:0.98)
        let ink = Color(red:0.19,green:0.22,blue:0.32)
        func pixel(_ x:Double,_ y:Double,_ w:Int,_ h:Int,_ color:Color) {
            p.rect(2*x.rounded(),2*y.rounded(),Double(2*w),Double(2*h),color)
        }
        func phase(_ v:Double) -> Double { max(0,min(1,v)) }
        func arc(_ v:Double) -> Double { 4*phase(v)*(1-phase(v)) }
        func actor(_ a:AgentKind,_ x:Double,_ y:Double,_ gaze:String = "front",_ cell:CGFloat = 3) {
            guard let data = pack(a) else { return }
            let pose = data.eyes[gaze] ?? data.stand
            p.packPose(data,pose:pose,homeX:(x*2).rounded(),baseY:(y*2).rounded(),cell:cell,flipX:false,alpha:1)
        }
        func note(_ x:Double,_ y:Double,_ color:Color) {
            pixel(x-4,y-5,8,10,paper)
            pixel(x-4,y-5,8,2,color)
            pixel(x-2,y-2,5,1,ink)
            pixel(x-2,y,3,1,ink)
            pixel(x-2,y+2,4,1,color)
        }
        func shine(_ x:Double,_ y:Double,_ color:Color) {
            pixel(x-1,y,3,1,color);pixel(x,y-1,1,3,color);pixel(x,y,1,1,.white)
        }
        func lane(_ i:Int,_ n:Int)->Double { 33 + (Double(i)-Double(n-1)*0.5)*(n==3 ? 21 : 27) }
        switch moment {
        case .briefing(let agents):
            let count = min(3,agents.count)
            for (i,agent) in agents.prefix(3).enumerated() {
                let x = lane(i,count), beat = t-Double(i)*0.28
                let bounce = arc(beat/0.45)*4 + arc((beat-1.75)/0.4)*2
                actor(agent,x,40-bounce,beat<1.2 ? "up":"front")
                let y = 7 + 8*(1-phase(beat/0.4)) + sin(beat*4)
                note(x,y,agent.accent)
                if (0.38...1.18).contains(beat) { shine(x+7,y-2,gold) }
                pixel(x-5,41,11,1,agent.accent.opacity(0.32))
            }
        case .collision(let agents):
            guard agents.count >= 2 else { return false }
            let wave = t < 2.7 ? 2*sin(t*8) : 0
            let reach = phase(t*3)
            let x = 33 + wave
            let lx = 11+reach*4+wave, rx = 55-reach*4+wave
            actor(agents[0],lx,36,"right")
            actor(agents[1],rx,36,"left")
            pixel(lx+7,30,7,2,agents[0].accent)
            pixel(rx-13,30,7,2,agents[1].accent)
            note(x,28,gold)
            pixel(x-6,29,3,3,agents[0].accent)
            pixel(x+4,29,3,3,agents[1].accent)
            let y = 8 - arc((t.truncatingRemainder(dividingBy:1.2))/0.7)*3
            pixel(32,y,3,7,gold); pixel(32,y+9,3,2,gold)
            if t < 2.7 {
                let spread = 2*abs(wave)
                pixel(23-spread,14,3,1,paper);pixel(41+spread,14,3,1,paper)
                pixel(25-spread,11,2,1,paper);pixel(40+spread,11,2,1,paper)
            }
        case .ensemble(let agents):
            let n = min(3,agents.count)
            let poseAt = Double(n)*0.68 + 0.4
            for (i,a) in agents.prefix(3).enumerated() {
                let x = lane(i,n), beat = t - Double(i)*0.68
                let jump = arc(beat/0.48)*4 + arc((t-poseAt-Double(i)*0.09)/0.62)*4
                actor(a,x,30-jump, t > poseAt ? "front" : (x < 33 ? "right" : x > 33 ? "left" : "down"))
                if (0..<0.76).contains(beat) {
                    let u = phase(beat/0.73)
                    note(x+(33-x)*u,22+14*u-16*arc(u),a.accent)
                }
            }
            // Drawer rim covers the descending papers. The lid clicks into
            // place after the last delivery, then the group poses for a photo.
            pixel(23,34,21,8,Color(red:0.32,green:0.34,blue:0.50))
            pixel(23,34,21,2,gold)
            for (i,a) in agents.prefix(3).enumerated() where t > 0.6+Double(i)*0.68 {
                pixel(26+Double(i)*6,38,3,2,a.accent)
            }
            if t >= poseAt-0.3 {
                let close = phase((t-poseAt+0.3)/0.3)
                pixel(22,28+5*close,23,2,gold);pixel(22,27+5*close,23,1,paper)
                let flash = phase((t-poseAt)/0.65)
                for i in 0..<n {
                    let x = lane(i,n)
                    if t > poseAt+0.08 { shine(x+4*sin(4*t+Double(i)),8-4*flash,agents[i].accent) }
                }
            }
        case .safeMode,.context,.quota: return false
        }
        return true
    }
}
