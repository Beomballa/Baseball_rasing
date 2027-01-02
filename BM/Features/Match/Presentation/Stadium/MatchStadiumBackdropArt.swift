import SpriteKit
import UIKit
import SwiftUI

@MainActor enum StadiumTurfArt {
    static func name(stadium: StadiumIdentity, camera: StadiumSceneDress.Camera) -> String? {
        let surface: String
        switch stadium.key {
        case "hs-ref-014": surface = "stone"
        case "hs-ref-024": surface = "harbor"
        default:
            switch stadium.pro?.club.id {
            case "kbo-3": surface = "dome"
            case "mlb-0": surface = "pacific"
            default: return nil
            }
        }
        let angle: String
        switch camera {
        case .batter: angle = "batter"
        case .pitcher: angle = "pitcher"
        case .field: angle = "field"
        }
        return "stadium-turf-v187-\(surface)-\(angle)"
    }

    static func image(stadium: StadiumIdentity, camera: StadiumSceneDress.Camera) -> UIImage? {
        let pixelSize: CGSize
        switch camera {
        case .batter: pixelSize = CGSize(width: 1254, height: 1254)
        case .pitcher: pixelSize = CGSize(width: 1219, height: 1290)
        case .field: pixelSize = InplayStadiumArt.size
        }
        guard let name = name(stadium: stadium, camera: camera),
              let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "MatchArt"),
              let image = UIImage(contentsOfFile: url.path), image.size == pixelSize else { return nil }
        return image
    }
}

/// Recolors existing grass in each camera perspective while keeping the painted diamond and markings.
@MainActor enum StadiumExpandedTurf {
    private struct PatternAxis {
        let lateral: Double
        let depth: Double

        func row(lateralScale: Double, depth: Double, width: Int, bandWidth: Int) -> PatternRow {
            let units = Double(1 << 15) / Double(bandWidth)
            let step = lateral * lateralScale
            return PatternRow(
                origin: Int((self.depth * depth - Double(width) * step / 2) * units),
                step: Int((step * units).rounded())
            )
        }
    }

    private struct PatternRow {
        let origin: Int
        let step: Int

        func lightBand(at x: Int) -> Bool {
            // Align each mowing edge to four source pixels to match the surrounding artwork.
            ((origin + step * (x & ~3)) >> 15) & 1 == 0
        }
    }

    static func overlay(for source: UIImage, camera: StadiumSceneDress.Camera,
                        appearance: StadiumVenueAppearance, venue: StadiumBackdrop) -> UIImage? {
        guard let image = source.cgImage, let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let width = image.width
        let height = image.height
        let stride = width * 4
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let original = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                       bytesPerRow: stride, space: colorSpace, bitmapInfo: bitmapInfo),
              let overlay = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: stride, space: colorSpace, bitmapInfo: bitmapInfo),
              let sourceData = original.data?.assumingMemoryBound(to: UInt8.self),
              let targetData = overlay.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        original.setBlendMode(.copy)
        original.draw(image, in: bounds)

        let seam: Int
        switch camera {
        case .field: seam = Int(venue.height)
        case .batter: seam = Int(Double(height) * 280 / 1254)
        case .pitcher: seam = Int(Double(height) * 487 / 1290)
        }
        let firstRow = grassStart(before: min(seam, height), pixels: sourceData, width: width)
        let primary: PatternAxis
        var crossing: PatternAxis?
        switch appearance.direction {
        case .horizontal: primary = PatternAxis(lateral: 0, depth: 1)
        case .vertical: primary = PatternAxis(lateral: 1, depth: 0)
        case .diagonal: primary = PatternAxis(lateral: 0.8, depth: 0.36)
        case .crosshatch:
            primary = PatternAxis(lateral: 0.72, depth: 0.46)
            crossing = PatternAxis(lateral: 0.72, depth: -0.46)
        }
        let red = (appearance.baseColor >> 16) & 255
        let green = (appearance.baseColor >> 8) & 255
        let blue = appearance.baseColor & 255
        for y in firstRow..<height {
            let (lateralScale, depth) = projection(camera: camera, y: y, width: width, height: height)
            let band = primary.row(lateralScale: lateralScale, depth: depth, width: width,
                                   bandWidth: appearance.bandWidth)
            let crossedBand = crossing?.row(lateralScale: lateralScale, depth: depth, width: width,
                                            bandWidth: appearance.bandWidth)
            let input = sourceData.advanced(by: y * stride)
            let output = targetData.advanced(by: y * stride)
            for x in 0..<width {
                let offset = x * 4
                let r = Int(input[offset])
                let g = Int(input[offset + 1])
                let b = Int(input[offset + 2])
                let strength = g - max(r, b) - 12
                guard strength > 0, input[offset + 3] == 255 else { continue }
                let alpha = min(255, strength * 16)
                let light = band.lightBand(at: x) != (crossedBand?.lightBand(at: x) ?? false)
                let sourceLight = (74 * g + 15 * r + 11 * b - 12200) * 42 / 10000
                let shade = sourceLight + (light ? appearance.contrast : -appearance.contrast)
                output[offset] = component(red + shade * 87 / 100, alpha: alpha)
                output[offset + 1] = component(green + shade, alpha: alpha)
                output[offset + 2] = component(blue + shade * 73 / 100, alpha: alpha)
                output[offset + 3] = UInt8(alpha)
            }
        }
        guard let result = overlay.makeImage() else { return nil }
        return UIImage(cgImage: result, scale: source.scale, orientation: .up)
    }

    private static func grassStart(before seam: Int, pixels: UnsafePointer<UInt8>, width: Int) -> Int {
        // Some stands end in a track or railing. Look for a sustained, broad stretch of grass near the seam.
        var start = seam
        var run = 0
        for y in (max(0, seam - 100)..<seam).reversed() {
            var greenColumns = 0
            for column in 1...32 {
                let offset = (y * width + column * width / 33) * 4
                let r = Int(pixels[offset])
                let g = Int(pixels[offset + 1])
                let b = Int(pixels[offset + 2])
                if g >= 73, g - max(r, b) >= 21 { greenColumns += 1 }
            }
            if greenColumns >= 25 {
                run += 1
                if run >= 3 { start = y }
            } else {
                if start != seam { break }
                run = 0
            }
        }
        return start
    }

    private static func projection(camera: StadiumSceneDress.Camera, y: Int,
                                   width: Int, height: Int) -> (lateralScale: Double, depth: Double) {
        if camera == .field {
            let progress = max(0, Double(y - 338) / 1090)
            return (1 / (0.49 + 0.53 * progress), 1660 * progress / (0.40 + 0.62 * progress))
        }
        let normalized = Double(y) / Double(height)
        let progress = camera == .batter ? max(0, (normalized - 0.22) / 0.50) : max(0, (normalized - 0.35) / 0.65)
        let lateral = 690 / (Double(width) * (0.48 + 0.56 * progress))
        let depth = 910 * progress / (0.42 + 0.65 * progress)
        // Pitching looks toward home plate, reversing both axes of the diamond.
        return camera == .pitcher ? (-lateral, 990 - depth) : (lateral, depth)
    }

    private static func component(_ value: Int, alpha: Int) -> UInt8 {
        UInt8((max(0, min(255, value)) * alpha + 127) / 255)
    }
}

/// Composites the venue and turf into the fixed pitching and batting backgrounds.
@MainActor enum MatchStadiumBackdropArt {
    final class Artwork {
        let image: UIImage
        init(_ image: UIImage) { self.image = image }
        lazy var texture: SKTexture = {
            let texture = SKTexture(image: image); texture.filteringMode = .nearest; return texture
        }()
    }
    private static let cache: NSCache<NSString, Artwork> = {
        let cache = NSCache<NSString, Artwork>(); cache.totalCostLimit = 24 * 1024 * 1024; cache.countLimit = 6
        return cache
    }()
    private static let umpire: UIImage? = {
        guard let url = Bundle.main.url(forResource: "umpire-isolated-v166", withExtension: "png", subdirectory: "MatchArt"),
              let source = UIImage(contentsOfFile: url.path)?.cgImage else { return nil }
        let w = source.width, h = source.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let c = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info) else { return false }
            c.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h)); return true
        }
        guard drawn else { return nil }
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h { for x in 0..<w where pixels[(y * w + x) * 4 + 3] > 32 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        } }
        guard maxX >= minX, maxY >= minY,
              let crop = source.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)) else { return nil }
        return UIImage(cgImage: crop)
    }()

    #if DEBUG
    static func resetCacheForValidation() {cache.removeAllObjects()}
    #endif
    static func art(stadium: StadiumIdentity, role: PlayerRole, separateUmpire: Bool = false) -> Artwork? {
        guard let venue = stadium.backdrop else { return nil }
        let key = "\(role.rawValue):\(stadium.key):\(venue.imageName):\(separateUmpire)" as NSString
        if let art = cache.object(forKey: key) { return art }
        guard let original = MatchArt.image(role == .batter ? "batter-field-v52" : "pitcher-field-v52"),
              let upper = InplayStadiumArt.upperArt(venue, stadium: stadium)?.image else { return nil }
        if role == .pitcher && umpire == nil { return nil }
        let camera: StadiumSceneDress.Camera = role == .pitcher ? .pitcher : .batter
        let bundledTurf = StadiumTurfArt.image(stadium: stadium, camera: camera)
        let appearance = bundledTurf == nil ? stadium.expandedAppearance : nil
        let size = original.size
        let bounds = CGRect(origin: .zero, size: size)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true; format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let context = renderer.cgContext; context.interpolationQuality = .none
            original.draw(in: bounds)
            if role == .pitcher, let source = original.cgImage {
                // Copy the same horizontal background rows; never touch the plate lines at y >= 675.
                let patch = CGRect(x: 485, y: 290, width: 255, height: 360)
                if let sample = source.cropping(to: CGRect(x: 810, y: 290, width: 255, height: 360)) {
                    UIImage(cgImage: sample).draw(in: patch)
                }
            }
            let cutoff = size.height * (role == .pitcher ? 487.0 / 1290.0 : 280.0 / 1254.0)
            let viewport = CGRect(x: 0, y: 0, width: size.width, height: cutoff)
            context.saveGState(); context.clip(to: viewport)
            let scale = max(viewport.width / upper.size.width, viewport.height / upper.size.height)
            let projected = CGSize(width: upper.size.width * scale, height: upper.size.height * scale)
            upper.draw(in: CGRect(x: (viewport.width - projected.width) / 2,
                                  y: (viewport.height - projected.height) / 2,
                                  width: projected.width, height: projected.height))
            context.restoreGState()
            if let bundledTurf {
                bundledTurf.draw(in: bounds)
            } else if let appearance, let composite = context.makeImage() {
                StadiumExpandedTurf.overlay(for: UIImage(cgImage: composite), camera: camera,
                                            appearance: appearance, venue: venue)?.draw(in: bounds)
            }
            if role == .pitcher, !separateUmpire, let umpire {
                let box = CGRect(x: 490, y: 295, width: 240, height: 350)
                let scale = min(box.width / umpire.size.width, box.height / umpire.size.height)
                let target = CGSize(width: umpire.size.width * scale, height: umpire.size.height * scale)
                umpire.draw(in: CGRect(x: box.midX - target.width / 2, y: box.maxY - target.height,
                                      width: target.width, height: target.height))
            }
        }
        let result = Artwork(image)
        cache.setObject(result, forKey: key, cost: Int(size.width * size.height) * 8)
        return result
    }
}

/// 배경 캐시와 분리해 상단 경기 정보와 같은 표시 시점의 값만 전달한다.
struct StadiumBoardContent: Equatable {
    let homeID:String,awayID:String,homeName:String,awayName:String
    let homeScore:Int,awayScore:Int,half:Int,balls:Int,strikes:Int,outs:Int
    var completed=false
    var inningText:String {completed ? "경기 종료":"\(half/2+1)회 \(half.isMultiple(of:2) ? "초":"말")"}
    var situationText:String {"B\(balls) S\(strikes) O\(outs)"}
    var description:String {"\(homeName) \(homeScore), \(awayName) \(awayScore), \(inningText), \(balls)볼 \(strikes)스트라이크 \(outs)아웃"}
}

@MainActor extension MatchStadiumBackdropArt {
    struct BoardFace {
        let imageSize:CGSize
        let pixels:CGRect
        let mask:UIImage
        let slots:[CGRect]
        let headerHeight:CGFloat
        /// 원화의 좌상단 좌표를 현재 장면과 좌투의 실제 배경 반전에 맞춘다.
        func sceneRect(_ rect:CGRect,in size:CGSize,mirrored:Bool) -> CGRect {
            let raw=rect.offsetBy(dx:pixels.minX,dy:pixels.minY)
            let x=raw.minX/imageSize.width*size.width,w=raw.width/imageSize.width*size.width
            return CGRect(x:mirrored ? size.width-x-w:x,y:size.height-raw.maxY/imageSize.height*size.height,width:w,height:raw.height/imageSize.height*size.height)
        }
    }
    /// 전광판도 구장 상단 그림과 같은 확대·중앙 정렬·클리핑을 적용한다.
    static func boardFace(stadium:StadiumIdentity,role:PlayerRole) -> BoardFace? {
        guard let venue=stadium.backdrop,let upper=InplayStadiumArt.upperArt(venue,stadium:stadium)?.image,
              let original=MatchArt.image(role == .batter ? "batter-field-v52":"pitcher-field-v52") else {return nil}
        let size=original.size,cutoff=size.height*(role == .pitcher ? 487.0/1290.0:280.0/1254.0)
        let viewport=CGRect(x:0,y:0,width:size.width,height:cutoff)
        let scale=max(viewport.width/upper.size.width,viewport.height/upper.size.height)
        let origin=CGPoint(x:(viewport.width-upper.size.width*scale)/2,y:(viewport.height-upper.size.height*scale)/2)
        let raw=CGRect(x:venue.board.minX/1024*upper.size.width,y:venue.board.minY/venue.height*upper.size.height,
                       width:venue.board.width/1024*upper.size.width,height:venue.board.height/venue.height*upper.size.height)
        let face=CGRect(x:origin.x+raw.minX*scale,y:origin.y+raw.minY*scale,width:raw.width*scale,height:raw.height*scale).intersection(viewport).integral.intersection(viewport.integral)
        guard !face.isNull,face.width>0,face.height>0 else {return nil}
        let format=UIGraphicsImageRendererFormat();format.scale=1;format.opaque=false;format.preferredRange = .standard
        let mask=UIGraphicsImageRenderer(size:face.size,format:format).image {renderer in
            UIColor.white.setFill();renderer.cgContext.fill(CGRect(origin:.zero,size:face.size))
            if role == .pitcher,let umpire {
                let box=CGRect(x:490,y:295,width:240,height:350)
                let factor=min(box.width/umpire.size.width,box.height/umpire.size.height)
                let target=CGSize(width:umpire.size.width*factor,height:umpire.size.height*factor)
                let position=CGRect(x:box.midX-target.width/2-face.minX,y:box.maxY-target.height-face.minY,width:target.width,height:target.height)
                // 심판 뒤의 글자는 그리지 않는다. 심판 그림을 덮거나 이동하지 않는다.
                umpire.draw(in:position,blendMode:.destinationOut,alpha:1)
            }
        }
        guard let cg=mask.cgImage else {return nil}
        var values=[UInt8](repeating:0,count:cg.width*cg.height*4)
        values.withUnsafeMutableBytes {buffer in
            let info=CGImageAlphaInfo.premultipliedLast.rawValue|CGBitmapInfo.byteOrder32Big.rawValue
            let context=CGContext(data:buffer.baseAddress,width:cg.width,height:cg.height,bitsPerComponent:8,bytesPerRow:cg.width*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:info)!
            context.draw(cg,in:CGRect(x:0,y:0,width:cg.width,height:cg.height))
        }
        let pixelScale=320/size.width
        let reserve=face.height*pixelScale>=23 && face.width*pixelScale>=62 ? Int(ceil(10/pixelScale)):0
        let headerClear=reserve>0 && (0..<min(reserve,cg.height)).allSatisfy {y in (0..<cg.width).allSatisfy {x in values[(y*cg.width+x)*4+3]>=250}}
        let header=headerClear ? reserve:0
        let left=boardVisibleRect(values,width:cg.width,height:cg.height,columns:0..<(cg.width/2),firstRow:header)
        let right=boardVisibleRect(values,width:cg.width,height:cg.height,columns:(cg.width/2)..<cg.width,firstRow:header)
        return BoardFace(imageSize:size,pixels:face,mask:mask,slots:[left,right],headerHeight:CGFloat(header))
    }
    /// 좌우에서 실제로 보이는 가장 큰 직사각형을 찾아 심판 뒤에 숫자를 놓지 않는다.
    private static func boardVisibleRect(_ pixels:[UInt8],width:Int,height:Int,columns:Range<Int>,firstRow:Int) -> CGRect {
        var heights=[Int](repeating:0,count:columns.count),best=CGRect.zero,bestArea=0
        for y in firstRow..<height {
            for (i,x) in columns.enumerated() {heights[i]=pixels[(y*width+x)*4+3]>=250 ? heights[i]+1:0}
            var stack:[Int]=[]
            for i in 0...heights.count {
                let current=i==heights.count ? 0:heights[i]
                while let last=stack.last,heights[last]>current {
                    _=stack.removeLast();let left=(stack.last ?? -1)+1,area=(i-left)*heights[last]
                    if area>bestArea {bestArea=area;best=CGRect(x:columns.lowerBound+left,y:y-heights[last]+1,width:i-left,height:heights[last])}
                }
                stack.append(i)
            }
        }
        return best
    }
}

/// 구장 그림은 그대로 두고, 전광판의 실제 가시 영역 안에서만 기록을 갱신한다.
@MainActor final class StadiumLiveScoreboardNode: SKNode {
    @MainActor private final class TeamNodes {
        let logo=SKSpriteNode(),name=SKLabelNode(fontNamed:"AppleSDGothicNeo-Bold"),score=SKLabelNode(fontNamed:"Menlo-Bold")
    }
    private let crop=SKCropNode(),header=SKLabelNode(fontNamed:"Menlo-Bold")
    private let home=TeamNodes(),away=TeamNodes()
    private let face:MatchStadiumBackdropArt.BoardFace
    private let sceneSize:CGSize,mirrored:Bool
    private(set) var content:StadiumBoardContent?
    private static let logos:NSCache<NSString,SKTexture> = {let c=NSCache<NSString,SKTexture>();c.countLimit=12;return c}()
    init(face:MatchStadiumBackdropArt.BoardFace,size:CGSize,mirrored:Bool) {
        self.face=face;self.sceneSize=size;self.mirrored=mirrored;super.init()
        name="liveStadiumScoreboard";zPosition=0.2;isHidden=true
        let mask=SKSpriteNode(texture:SKTexture(image:face.mask))
        let bounds=face.sceneRect(CGRect(origin:.zero,size:face.pixels.size),in:size,mirrored:mirrored)
        mask.size=bounds.size;mask.position=CGPoint(x:bounds.midX,y:bounds.midY);mask.xScale=mirrored ? -1:1
        crop.maskNode=mask;addChild(crop);crop.addChild(header);header.name="stadiumBoardContext"
        for (key,team) in [("home",home),("away",away)] {
            team.logo.name="stadiumBoardLogo-"+key;team.name.name="stadiumBoardName-"+key;team.score.name="stadiumBoardScore-"+key
            team.name.fontColor=UIColor(GameTheme.paper);team.score.fontColor=UIColor(GameTheme.gold)
            crop.addChild(team.logo);crop.addChild(team.name);crop.addChild(team.score)
        }
        header.fontColor=UIColor(GameTheme.paper)
    }
    required init?(coder:NSCoder) {fatalError("init(coder:) has not been implemented")}
    func setContent(_ next:StadiumBoardContent?) {
        guard content != next else {return};let previous=content;content=next;isHidden=next == nil
        guard let next else {return}
        let slots=face.slots.map {face.sceneRect($0,in:sceneSize,mirrored:mirrored)}.sorted {$0.minX<$1.minX}
        update(home,id:next.homeID,name:next.homeName,score:next.homeScore,rect:slots[0],reload:previous?.homeID != next.homeID)
        update(away,id:next.awayID,name:next.awayName,score:next.awayScore,rect:slots[1],reload:previous?.awayID != next.awayID)
        header.isHidden=face.headerHeight==0
        if !header.isHidden {
            let rect=face.sceneRect(CGRect(x:0,y:0,width:face.pixels.width,height:face.headerHeight),in:sceneSize,mirrored:mirrored).insetBy(dx:1,dy:0.3)
            header.text=next.inningText+"  "+next.situationText;header.fontSize=7
            if header.frame.width>rect.width {header.text=next.inningText}
            place(header,in:rect,font:7)
        }
    }
    private func update(_ team:TeamNodes,id:String,name:String,score:Int,rect:CGRect,reload:Bool) {
        let box=rect.insetBy(dx:rect.width<20 ? 0:0.6,dy:rect.height<12 ? 0:0.3)
        if reload {team.logo.texture=Self.logo(id);team.logo.texture?.filteringMode = .nearest}
        team.logo.isHidden=team.logo.texture == nil;team.name.isHidden=true;team.score.text=String(score)
        if box.height>=22 || (box.height>=16 && box.width<28) {
            let side=min(box.width,box.width<28 ? min(8,box.height*0.35):min(12,box.height*0.45))
            team.logo.size=CGSize(width:side,height:side);team.logo.position=CGPoint(x:box.midX,y:box.maxY-side/2)
            let scoreBox=CGRect(x:box.minX,y:box.minY,width:box.width,height:box.height-side-0.5)
            place(team.score,in:scoreBox,font:12)
        } else {
            let side=min(9,box.height,box.width*0.25)
            team.logo.size=CGSize(width:side,height:side);team.logo.position=CGPoint(x:box.minX+side/2,y:box.midY)
            let scoreBox=CGRect(x:box.minX+side+1,y:box.minY,width:box.width-side-1,height:box.height)
            place(team.score,in:scoreBox,font:12)
        }
        // 학교·구단명은 읽을 수 있는 폭이 있을 때만 추가한다. 전체 이름은 기존 HUD에도 유지한다.
        if box.height>=29 {
            team.name.text=name;team.name.fontSize=6.5
            if team.name.frame.width<=box.width {
                team.name.isHidden=false
                let middle=CGRect(x:box.minX,y:box.midY-3.5,width:box.width,height:7)
                place(team.name,in:middle,font:6.5)
                place(team.score,in:CGRect(x:box.minX,y:box.minY,width:box.width,height:max(8,box.height/2-4)),font:12)
            }
        }
    }
    private func place(_ text:SKLabelNode,in rect:CGRect,font:CGFloat) {
        let target=rect.insetBy(dx:rect.width<20 ? 0:0.5,dy:rect.height<11 ? 0:0.5)
        text.position = .zero;text.fontSize=font
        // 도트 글꼴의 정수 픽셀 반올림까지 실제 글자 경계로 확인한다.
        for _ in 0..<4 {
            while text.fontSize>1 && (text.frame.width>target.width || text.frame.height>target.height) {text.fontSize-=0.25}
            text.position = .zero
            let fitted=text.frame;text.position=CGPoint(x:target.midX-fitted.midX,y:target.midY-fitted.midY)
            let actual=text.frame
            if actual.width>target.width || actual.height>target.height {text.fontSize-=0.25;continue}
            text.position.x+=max(0,target.minX-actual.minX)-max(0,actual.maxX-target.maxX)
            text.position.y+=max(0,target.minY-actual.minY)-max(0,actual.maxY-target.maxY)
            break
        }
    }

    private static func logo(_ id:String) -> SKTexture? {
        if let image=logos.object(forKey:id as NSString) {return image}
        let image:UIImage?
        if let club=ClubIdentity.resolve(teamID:id) {image=UIImage(named:club.asset)}
        else if let school=SchoolCatalog.bundled.first(where:{$0.id==id}) {
            let renderer=ImageRenderer(content:SchoolCrest(school:school).frame(width:32,height:32).environment(\.displayScale,1));renderer.scale=1;image=renderer.uiImage
        } else {image=nil}
        guard let image else {return nil}
        let format=UIGraphicsImageRendererFormat();format.scale=1;format.opaque=false
        let small=UIGraphicsImageRenderer(size:CGSize(width:32,height:32),format:format).image {c in c.cgContext.interpolationQuality = .none;image.draw(in:CGRect(x:0,y:0,width:32,height:32))}
        let texture=SKTexture(image:small);texture.filteringMode = .nearest;logos.setObject(texture,forKey:id as NSString);return texture
    }
}
