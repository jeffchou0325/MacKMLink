import AppKit
func c(_ n:Int)->NSColor {NSColor(srgbRed:CGFloat(n>>16)/255,green:CGFloat((n>>8)&255)/255,blue:CGFloat(n&255)/255,alpha:1)}
func box(_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat,_ r:CGFloat)->NSBezierPath {
    NSBezierPath(roundedRect:NSRect(x:x,y:y,width:w,height:h),xRadius:r,yRadius:r)
}
for side in [16,32,128,256,512] {
 for factor in [1,2] {
    let n=side*factor
    let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:n,pixelsHigh:n,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    let ctx=NSGraphicsContext(bitmapImageRep:bitmap)!
    NSGraphicsContext.current=ctx
    let s=CGFloat(n)/1024
    ctx.cgContext.scaleBy(x:s,y:s)
    let base=box(100,100,824,824,188)
    NSGraphicsContext.saveGraphicsState()
    let shadow=NSShadow();shadow.shadowBlurRadius=23*s;shadow.shadowOffset=NSSize(width:0,height:-12*s);shadow.shadowColor=c(0x072044).withAlphaComponent(0.36);shadow.set()
    c(0x1936ac).setFill();base.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors:[c(0x29bfe9),c(0x2662e5),c(0x202391)])!.draw(in:base,angle:-67)
    NSColor.white.withAlphaComponent(0.3).setStroke();base.lineWidth=5;base.stroke()
    let keyboard=box(206,416,612,328,62)
    c(0x102971).withAlphaComponent(0.5).setFill();box(206,395,612,328,62).fill()
    NSGradient(starting:.white,ending:c(0xd7eaff))!.draw(in:keyboard,angle:-90)
    c(0x1944a4).setFill()
    for i in 0..<6 {for j in 0..<2 {box(CGFloat(250+90*i),CGFloat(640-85*j),73,59,14).fill()}}
    box(250,469,74,58,14).fill();box(340,469,343,58,14).fill();box(700,469,74,58,14).fill()
    let pointer=NSBezierPath()
    pointer.move(to:NSPoint(x:493,y:583))
    for (x,y) in [(811,423),(691,383),(771,256),(684,202),(605,333),(521,238)] {pointer.line(to:NSPoint(x:x,y:y))}
    pointer.close();pointer.lineJoinStyle = .round
    c(0x102664).setStroke();pointer.lineWidth=64;pointer.stroke()
    c(0x44f9dc).setStroke();pointer.lineWidth=18;pointer.stroke()
    NSGradient(starting:c(0x10e2c9),ending:c(0xbafff6))!.draw(in:pointer,angle:90)
    NSGraphicsContext.current=nil
    let suffix=factor==2 ? "@2x" : ""
    let name="NativeKM.iconset/icon_\(side)x\(side)\(suffix).png"
    try bitmap.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:name))
 }
}
