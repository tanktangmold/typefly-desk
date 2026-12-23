import CoreGraphics
import Foundation

/// A small, local sample. Never send or store an extra screenshot.
struct CADPatch {
    let side: Int
    let rgba: [UInt8]
    init?(_ shot: GuideShot, center: CGPoint, radius: Int) {
        let frame = shot.screenFrame
        guard frame.width > 0, frame.height > 0, radius > 0, radius <= 128 else { return nil }
        let sx = CGFloat(shot.image.width) / frame.width
        let sy = CGFloat(shot.image.height) / frame.height
        let n = radius * 2 + 1
        let rect = CGRect(x: ((center.x - CGFloat(radius))*sx).rounded(),
                          y: ((center.y - CGFloat(radius))*sy).rounded(),
                          width: (CGFloat(n)*sx).rounded(), height: (CGFloat(n)*sy).rounded())
        guard CGRect(x:0,y:0,width:shot.image.width,height:shot.image.height).contains(rect),
              let crop = shot.image.cropping(to:rect),
              let c = CGContext(data:nil,width:n,height:n,bitsPerComponent:8,bytesPerRow:n*4,
                                space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue),
              let base = c.data else {return nil}
        c.interpolationQuality = .medium
        c.draw(crop,in:CGRect(x:0,y:0,width:n,height:n))
        side = n
        rgba = Array(UnsafeBufferPointer(start:base.assumingMemoryBound(to:UInt8.self),count:n*n*4))
    }
    func changed(_ newer: Self) -> Int {
        guard side == newer.side else {return Int.max}
        var n = 0
        for i in stride(from:0,to:rgba.count,by:4) {
            if (0..<3).contains(where:{abs(Int(rgba[i+$0])-Int(newer.rgba[i+$0])) > 36}) {n += 1}
        }
        return n
    }
    // Require a small, neutral square at the proposed point, not just white grid pixels.
    var handle: Bool {
        guard side == 21 else {return false}
        func gray(_ x:Int,_ y:Int) -> Int {
            let i = (y*side+x)*4
            let a = Int(rgba[i]), b = Int(rgba[i+1]), c = Int(rgba[i+2])
            return max(a,b,c)-min(a,b,c) <= 68 ? (a+b+c)/3 : -1
        }
        func dark(_ x:Int,_ y:Int) -> Bool { (0...125).contains(gray(x,y)) }
        for y in 8...12 {
            for x in 8...12 {
                for r in 3...6 {
                    var edges = [0,0,0,0]
                    for k in (1-r)..<r {
                        if dark(x+k,y-r) { edges[0] += 1 }
                        if dark(x+k,y+r) { edges[1] += 1 }
                        if dark(x-r,y+k) { edges[2] += 1 }
                        if dark(x+r,y+k) { edges[3] += 1 }
                    }
                    if edges.allSatisfy({ $0 >= 2*r-3 }), gray(x,y) >= 0,
                       [gray(x-r-2,y),gray(x+r+2,y),gray(x,y-r-2),gray(x,y+r+2)].filter({ !(0...125).contains($0) }).count >= 2 {return true}
                }
            }
        }
        return false
    }
    /// Color silhouette, ignoring gray selection decorations and the faint grid.
    func silhouetteDelta(_ next:Self) -> (added:Int,removed:Int) {
        guard side == next.side else {return (0,0)}
        func solid(_ a:[UInt8],_ i:Int)->Bool {
            let r = Int(a[i]), g = Int(a[i+1]), b = Int(a[i+2])
            return max(r,g,b)-min(r,g,b)>65 && min(r,g,b)<150
        }
        var add=0,remove=0
        for i in stride(from:0,to:rgba.count,by:4) {
            let was=solid(rgba,i), now=solid(next.rgba,i)
            if was && !now {remove+=1}
            if !was && now {add+=1}
        }
        return (add,remove)
    }
}

struct CADObservation {
    let source: CADPatch
    let destination: CADPatch
    init?(_ shot:GuideShot, frame:CGRect, a:CGPoint,b:CGPoint) {
        let offset = CGPoint(x:frame.minX-shot.screenFrame.minX,y:shot.screenFrame.maxY-frame.maxY)
        func local(_ p:CGPoint)->CGPoint { CGPoint(x:p.x+offset.x,y:p.y+offset.y) }
        guard let start = CADPatch(shot,center:local(a),radius:10),
              let end = CADPatch(shot,center:local(b),radius:46) else {return nil}
        source=start
        destination=end
    }
    func current(_ other:Self) -> Bool {
        source.changed(other.source) <= 16 && destination.changed(other.destination) <= 90
    }
}

// Identify matching light square corners in a single screenshot. These are
// hints only. The selected point is checked again against the fresh frame.
enum CADCorners {
    static func locate(_ shot:GuideShot,frame:CGRect)->[CGPoint] {
        let w=Int(frame.width),h=Int(frame.height)
        guard w>450,h>340,w<=8192,h<=8192,shot.screenFrame.contains(frame),
              let c=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue),let data=c.data else {return []}
        c.draw(shot.image,in:shot.screenFrame.offsetBy(dx:-frame.minX,dy:-frame.minY))
        let b=data.assumingMemoryBound(to:UInt8.self)
        func gray(_ x:Int,_ y:Int)->Int {
            let i=(y*w+x)*4
            let r=Int(b[i]),g=Int(b[i+1]),v=Int(b[i+2])
            return max(r,g,v)-min(r,g,v)<52 ? (r+g+v)/3 : -1
        }
        func dark(_ x:Int,_ y:Int)->Bool { (0...125).contains(gray(x,y)) }
        var points=[CGPoint]()
        for y in 285..<(h-32) {
            for x in 110..<(w-280) {
                let middle=gray(x,y)
                guard (130...240).contains(middle), gray(x-1,y)>115,gray(x+1,y)>115 else {continue}
                for r in 3...6 {
                    guard dark(x-r,y),dark(x+r,y),dark(x,y-r),dark(x,y+r) else {continue}
                    var count=0
                    for k in (1-r)..<r {
                        if dark(x-r,y+k){count+=1}
                        if dark(x+r,y+k){count+=1}
                        if dark(x+k,y-r){count+=1}
                        if dark(x+k,y+r){count+=1}
                    }
                    guard count>=4*(2*r-2) else {continue}
                    let point=CGPoint(x:x,y:y)
                    if !points.contains(where:{hypot($0.x-point.x,$0.y-point.y)<7}) {points.append(point)}
                    if points.count>32 {return []}
                    break
                }
            }
        }
        return points.filter { p in points.contains(where:{ abs($0.x-p.x)>=16 && abs($0.y-p.y)<=10 }) }
    }
    static func hints(_ shot:GuideShot,frame:CGRect,detected:[CGPoint]?=nil)->String? {
        let pts=detected ?? locate(shot,frame:frame)
        guard !pts.isEmpty else {return nil}
        let coords=pts.prefix(8).map { p -> String in
            let x=(p.x+frame.minX-shot.screenFrame.minX)*shot.aiSize.width/shot.screenFrame.width
            let y=(p.y+shot.screenFrame.maxY-frame.maxY)*shot.aiSize.height/shot.screenFrame.height
            return "(\(Int(x.rounded())),\(Int(y.rounded())))"
        }
        return "Possible square resize handles in current screenshot pixels: "+coords.joined(separator:", ")+". Check the selected object visually. Use a corner with text 手柄, never a rotation or height control."
    }
}
