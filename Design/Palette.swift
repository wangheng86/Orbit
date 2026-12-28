import AppKit
let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:2160,pixelsHigh:880,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:bitmap)
NSGraphicsContext.current!.cgContext.scaleBy(x:2,y:2)
func rgb(_ v:Int)->NSColor {NSColor(srgbRed:Double(v>>16)/255,green:Double(v>>8&255)/255,blue:Double(v&255)/255,alpha:1)}
let bg=rgb(0x11151e)
bg.setFill()
NSRect(x:0,y:0,width:1080,height:440).fill()
func oklch(_ l:Double,_ chroma:Double,_ h:Double)->NSColor {
    var c=chroma
    while true {
        let a=c*cos(h*Double.pi/180),b=c*sin(h*Double.pi/180)
        let x=pow(l+0.3963377774*a+0.2158037573*b,3)
        let y=pow(l-0.1055613458*a-0.0638541728*b,3)
        let z=pow(l-0.0894841775*a-1.291485548*b,3)
        let v=[4.0767416621*x-3.3077115913*y+0.2309699292*z,-1.2684380046*x+2.6097574011*y-0.3413193965*z,-0.0041960863*x-0.7034186147*y+1.707614701*z]
        if v.allSatisfy({$0>=0 && $0<=1}) {
            let s=v.map{$0<=0.0031308 ? 12.92*$0 : 1.055*pow($0,1/2.4)-0.055}
            return NSColor(srgbRed:s[0],green:s[1],blue:s[2],alpha:1)
        }
        c *= 0.96
    }
}
func text(_ t:String,_ x:Double,_ y:Double,_ size:Double,_ color:NSColor){
    let attr:[NSAttributedString.Key:Any]=[.font:NSFont.systemFont(ofSize:size,weight:.medium),.foregroundColor:color]
    (t as NSString).draw(at:NSPoint(x:x-(t as NSString).size(withAttributes:attr).width/2,y:y),withAttributes:attr)
}
let pal=[0x23cbb4,0x409cff,0x9475ff,0xf373ac,0xff9a5b,0xf5ca55,0xa7d962,0x70d6ff,0x49bbda]
for mode in 0...2 {
    let x=180.0+Double(mode)*360
    let origin=NSPoint(x:x,y:210)
    text(["A   当前配色","B   分支色系","C   相邻色系"][mode],x,390,18,.white)
    text(["固定色板 · 明暗交替","跨色相分组 · 层级渐亮","蓝绿到紫 · 层级渐亮"][mode],x,20,13,rgb(0xa5b5c9))
    text("348 GB",x,201,16,.white)
    func draw(_ start:Double,_ length:Double,_ depth:Int,_ branch:Int,_ idx:Int,_ seed:Int) {
        let leaf=depth==3 || (depth>0 && seed%4==0)
        var color=rgb(leaf ? 0x93a3bb : pal[branch%9])
        if mode==0 {
            let f=Double(idx%3)*0.09+Double(depth)*0.043
            color=color.blended(withFraction:depth==0 ? 0 : f,of:idx%2==0 ? .white : bg)!
        } else {
            let hues:[Double]=mode==1 ? [177,259,329,55,139,294,212,22,93,158] : [175,216,258,300,192,236,280,165,225,280]
            let l=0.69+0.053*Double(depth)+(depth==0 ? 0 : [0.02,-0.045,0.04,-0.01][idx%4])
            let h=hues[branch]+(depth==0 ? 0 : [-7.0,8.0,0.0,4.0][idx%4])
            color=leaf ? oklch(0.65+0.045*Double(idx%3),0.032,245) : oklch(l,0.145-Double(depth)*0.014,h)
        }
        let r=45.0+Double(depth)*28
        let path=NSBezierPath()
        path.appendArc(withCenter:origin,radius:r+28,startAngle:90-start,endAngle:90-start-length,clockwise:true)
        path.appendArc(withCenter:origin,radius:r,startAngle:90-start-length,endAngle:90-start)
        path.close();color.setFill();path.fill();bg.setStroke();path.lineWidth=1.4;path.stroke()
        if leaf || length<7 {return}
        var pos=start
        for (i,f) in (seed%2==0 ? [0.55,0.28,0.17] : [0.68,0.32]).enumerated(){
            draw(pos,length*f,depth+1,branch,i,seed*3+i+1);pos+=length*f
        }
    }
    var pos=0.0
    for (i,a) in [110.0,74,51,38,28,20,16,11,7,5].enumerated(){draw(pos,a,0,i,i,i);pos+=a}
}
try bitmap.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"Design/Palette.png"))
