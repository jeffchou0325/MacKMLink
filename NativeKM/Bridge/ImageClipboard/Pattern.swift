// Asymmetric synthetic desktop: dark title bar, colored controls, sidebar, text lines,
// top-right notch and a different bottom band. Vary RGB for per-pixel comparison.
func screenshot(_ w: Int, _ h: Int) throws -> Raster {
    var pixels = [UInt8](repeating:255, count:w*h*4)
    for y in 0..<h {
        for x in 0..<w {
            let i = (y*w+x)*4
            let color: (UInt8,UInt8,UInt8)
            if y < 32 {
                if y > 10 && y < 22 && x >= 10 && x < 64 {
                    color = [(240,60,50),(255,190,10),(10,220,85)][(x-10)/18]
                } else { color = (22,39,75) }
            } else if x < w/5 { color = (30,110,175) }
            else if y >= h-9 { color = (255,100,53) }
            else if x >= w-13 && y < 51 { color = (13,200,99) }
            else if y % 24 < 6 && x < w*3/4 { color = (20,37,57) }
            else { color = (UInt8(x%256), UInt8(y%256), UInt8((x+y)%256)) }
            pixels[i] = color.0
            pixels[i+1] = color.1
            pixels[i+2] = color.2
        }
    }
    return try Raster(w,h,pixels)
}
