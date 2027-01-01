import Accelerate
import SwiftUI
import UIKit
import SpriteKit
#if DEBUG
import Darwin
import os
import Metal
import QuartzCore
import ObjectiveC
#endif

#if DEBUG
/// QA opt-in only: read the drawable's actual presentedTime, independently of main-thread callbacks.
final class MatchDrawableProbe:@unchecked Sendable {
    static let shared=MatchDrawableProbe()
    struct Frame:Encodable {let presented:Double;let uptime:Double;let surface:String}
    struct Snapshot:Encodable {let frames:[Frame];let zeroTimes:Int;let layers:Int;let hostOffset:Double;let endHostOffset:Double}
    private let lock=NSLock()
    private final class TrackedLayer {
        weak var value:CAMetalLayer?
        let surface:String
        init(_ layer:CAMetalLayer,surface:String) {value=layer;self.surface=surface}
    }
    private var layers:[ObjectIdentifier:TrackedLayer]=[:]
    private var frames:[Frame]=[],zeroTimes=0,hostOffset=0.0,hooked=false
    private var enabled:Bool {ProcessInfo.processInfo.arguments.contains("-qa-presented-times")}
    @MainActor func register(_ view:SKView,surface:String="arena") {
        guard enabled else {return}
        var found:[CAMetalLayer]=[]
        func visit(_ layer:CALayer) {
            if let metal=layer as? CAMetalLayer {found.append(metal)}
            for child in layer.sublayers ?? [] {visit(child)}
        }
        visit(view.layer)
        lock.lock();layers=layers.filter {$0.value.value != nil}
        for layer in found {layers[ObjectIdentifier(layer)]=TrackedLayer(layer,surface:surface)}
        let install = !hooked;hooked=true;lock.unlock()
        if install,let original=class_getInstanceMethod(CAMetalLayer.self,#selector(CAMetalLayer.nextDrawable)),
           let replacement=class_getInstanceMethod(CAMetalLayer.self,#selector(CAMetalLayer.bmQANextDrawable)) {
            method_exchangeImplementations(original,replacement)
        }
    }
    func tracks(_ layer:CAMetalLayer)->Bool {lock.lock();defer{lock.unlock()};return layers[ObjectIdentifier(layer)]?.value === layer}
    func record(_ time:Double,layer:CAMetalLayer) {
        lock.lock();defer{lock.unlock()}
        if time>0,frames.count<5000 {frames.append(Frame(presented:time,uptime:time+hostOffset,surface:layers[ObjectIdentifier(layer)]?.surface ?? "unknown"))}
        else if time<=0 {zeroTimes+=1}
    }
    @MainActor func reset() {
        lock.lock();defer{lock.unlock()};frames=[];zeroTimes=0
        hostOffset=ProcessInfo.processInfo.systemUptime-CACurrentMediaTime()
    }
    @MainActor func snapshot()->Snapshot {
        lock.lock();defer{lock.unlock()}
        return Snapshot(frames:frames,zeroTimes:zeroTimes,layers:layers.values.filter {$0.value != nil}.count,hostOffset:hostOffset,
                        endHostOffset:ProcessInfo.processInfo.systemUptime-CACurrentMediaTime())
    }
}
private extension CAMetalLayer {
    @objc dynamic func bmQANextDrawable()->(any CAMetalDrawable)? {
        let drawable=bmQANextDrawable()
        let selector=NSSelectorFromString("addPresentedHandler:")
        if let object=drawable as? NSObject,MatchDrawableProbe.shared.tracks(self),object.responds(to:selector) {
            // 일부 SDK의 Drawable 전방 선언을 피하고 같은 공개 ObjC API를 호출한다.
            let handler:@convention(block)(AnyObject)->Void = { value in
                if let number=(value as? NSObject)?.value(forKey:"presentedTime") as? NSNumber {
                    MatchDrawableProbe.shared.record(number.doubleValue,layer:self)
                }
            }
            _ = object.perform(selector,with:handler)
        }
        return drawable
    }
}
#endif

// Presentation geometry never changes the saved pitch, timing window or RNG.
enum MatchArt {
    static let names = ["batter-view-clean", "stadium-clean", "batter-actions", "pitcher-delivery-v2", "catcher-parts",
                        "grip-fastball", "grip-slider", "grip-changeup", "grips-extra", "inplay-stadium-arcade-v1", "inplay-stadium-wide-v240",
                        "batter-field-v52", "pitcher-field-v52", "opponent-pitcher-v52", "opponent-batter-v52",
                        "batter-actions-v75", "pitcher-delivery-v75", "batting-practice-v75", "opponent-batter-v116", BatterTurn.sheet, PlateTake.sideSheet]
    private static let images: [String: UIImage] = Dictionary(uniqueKeysWithValues: names.compactMap { name in
        guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "MatchArt"),
              let image = UIImage(contentsOfFile: url.path) else { return nil }
        return (name, image)
    })
    // Analysis needs only this portrait; opening it must not initialize the full match-art dictionary.
    static let opponentPortrait:UIImage? = {
        guard let url=Bundle.main.url(forResource:"opponent-avatar-v1",withExtension:"png",subdirectory:"MatchArt") else {return nil}
        return UIImage(contentsOfFile:url.path)
    }()
    static func image(_ name: String) -> UIImage? { images[name] }
    static func cell(_ name: String, column: Int, row: Int, columns: Int, rows: Int) -> UIImage? {
        guard let source = image(name)?.cgImage,
              let crop = source.cropping(to: CGRect(x: column * source.width / columns, y: row * source.height / rows,
                                                   width: source.width / columns, height: source.height / rows)) else { return nil }
        return UIImage(cgImage: crop)
    }
}

// Bundled raster presentation only. None of these samples are written to the match ledger.
// Pixel coverage of one source texel. Keep the same levels across devices, camera
// zooms and both renderers. Always reduce from the original, never from a prior level.
enum InplayPixelScale: Int {
    case original = 24, threeQuarters = 18, half = 12, third = 8, quarter = 6, sixth = 4, eighth = 3

    init(coverage: CGFloat) {
        // Retain detail above the display resolution until the final nearest pass.
        // In particular, a catcher's mask can be just one display pixel wide.
        switch coverage {
        case 0.75...: self = .original
        case 0.40...: self = .threeQuarters
        case 0.28...: self = .half
        case 0.19...: self = .third
        case 0.135...: self = .quarter
        case 0.095...: self = .sixth
        default: self = .eighth
        }
    }

    @MainActor static func fieldPixels(size: CGSize, view: SKView?) -> CGFloat {
        guard let view, !view.bounds.isEmpty else { return 3 }
        return view.contentScaleFactor * min(view.bounds.width / size.width, view.bounds.height / size.height)
    }
}

// Apply the dot palette once when building a reduced image. Restore straight
// color first so strengthening an edge cannot leave a dark fringe on grass.
private struct InplayDotPalette {
    static let close = Self(step: 3, contrast: 1.10, hardEdge: false)
    static let distant = Self(step: 12, contrast: 1.145, hardEdge: true)

    let color: [UInt8]
    let opacity: [UInt8]

    private init(step: Double, contrast: Double, hardEdge: Bool) {
        color = (0...255).map { channel in
            let adjusted = (Double(channel) - 108) * contrast + 108
            return UInt8(clamping: Int((adjusted / step).rounded() * step))
        }
        opacity = (0...255).map { alpha in
            if hardEdge { return alpha < 83 ? 0 : 255 }
            return UInt8(clamping: (alpha - 64) * 4)
        }
    }

    func apply(to context: CGContext) -> Bool {
        guard let data = context.data else { return false }
        var source = vImage_Buffer(data: data, height: vImagePixelCount(context.height),
                                   width: vImagePixelCount(context.width), rowBytes: context.bytesPerRow)
        var target = source
        let flags = vImage_Flags(kvImageDoNotTile)
        // Our byte order is RGBA, so opacity is the fourth lookup table.
        return vImageUnpremultiplyData_RGBA8888(&source, &target, flags) == kvImageNoError
            && vImageTableLookUp_ARGB8888(&source, &target, color, color, color, opacity, flags) == kvImageNoError
            && vImagePremultiplyData_RGBA8888(&source, &target, flags) == kvImageNoError
    }
}

@MainActor final class InplaySpritePixels {
    let image: UIImage
    lazy var texture: SKTexture = {
        let value = SKTexture(image: image)
        value.filteringMode = .nearest
        return value
    }()
    private static let cache: NSCache<UIImage, InplaySpritePixels> = {
        let result = NSCache<UIImage, InplaySpritePixels>()
        result.totalCostLimit = 16 * 1024 * 1024
        return result
    }()
    private var levels: [InplayPixelScale: InplaySpritePixels] = [:]

    init(_ image: UIImage) { self.image = image }

    static func source(_ image: UIImage) -> InplaySpritePixels {
        if let hit = cache.object(forKey: image) { return hit }
        let entry = InplaySpritePixels(image)
        if let cg = image.cgImage {
            // Original plus smaller levels and their textures.
            cache.setObject(entry, forKey: image, cost: 4 * cg.bytesPerRow * cg.height)
        }
        return entry
    }

    func sampled(_ level: InplayPixelScale) -> InplaySpritePixels {
        if level == .original { return self }
        if let hit = levels[level] { return hit }
        guard let cg = image.cgImage else { return self }
        let factor = Double(level.rawValue) / Double(InplayPixelScale.original.rawValue)
        let w = max(1, Int((Double(cg.width) * factor).rounded()))
        let h = max(1, Int((Double(cg.height) * factor).rounded()))
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else { return self }
        // One coverage pass protects narrow edges at distance. The last presentation
        // step is always nearest, so magnification never blurs two dots together.
        context.interpolationQuality = .high
        context.setBlendMode(.copy)
        context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let palette = level == .threeQuarters ? InplayDotPalette.close : InplayDotPalette.distant
        guard palette.apply(to: context), let scaled = context.makeImage() else { return self }
        let value = InplaySpritePixels(UIImage(cgImage: scaled))
        levels[level] = value
        return value
    }

    func draw(in context: GraphicsContext, rect: CGRect) {
        let level = InplayPixelScale(coverage: rect.width * context.environment.displayScale / image.size.width)
        context.draw(Image(uiImage: sampled(level).image).interpolation(.none), in: rect)
    }
}

@MainActor enum FieldRasterArt {
    struct Frame: Decodable, Sendable {
        let file: String
        let action: String
        let rect: [Double]
        let pivot: [Double]
        let clipRows: [[Int]]
        let hand: [Double]
        let glove: [Double]
        let sourceLeft: Bool
        let referenceHeight: Double?
        let numberCenter: [Double]?
    }
    struct Sheet: Decodable {let referenceHeight: Double;let frames: [Frame]}
    struct Manifest: Decodable {let kinds: [String:[String:Sheet]]}
    struct Sample {
        let frame:Frame;let weight:Double;let unit:Double;let mirrored:Bool;var rearFacing=false
        var cleatX:Double? = nil
        func bodyOffset(for motion:FieldSpriteMotion) -> CGPoint {
            var offset=motion.bodyOffset
            // The slide is drawn from the toe. The kneeling and standing art is
            // centred between both feet. Keep the leading cleat over the bag.
            if (motion.plantedAfterSlide && motion.breakFrame == nil) || frame.action == "slideRecover" ||
                (frame.file == "runner-slide-v1.png" && (motion.slideFrame ?? 0) >= 12) {
                offset.x -= motion.facing.vector.x * 4.5
            }
            if let stride=motion.runnerStride,let cleatX {
                let support=(cleatX-frame.pivot[0])*unit*(mirrored ? -1:1)
                // Align the lowest authored cleat toward the ground point without snapping the whole body.
                offset.x -= max(-5,min(5,support*0.80))*stride.weight
            }
            // Transfer the pivot to the front cleat on the approach from third.
            // The torso stays on the third-base side even when both feet share home.
            if motion.plateApproach > 0 {
                offset.x += (-6.5 - offset.x) * motion.plateApproach + motion.plateToeReach
            }
            return offset
        }
    }
    static let directions=["n","ne","e","se","s","sw","w","nw"]
    static let manifest: Manifest? = {
        guard let url=Bundle.main.url(forResource:"field-runtime-v1",withExtension:"json",subdirectory:"MatchArt"),
              let data=try? Data(contentsOf:url) else {return nil}
        return try? JSONDecoder().decode(Manifest.self,from:data)
    }()
    private static let throwingSteps: [String: Frame] = {
        guard let url = Bundle.main.url(forResource: "fielder-plant-v1", withExtension: "json", subdirectory: "MatchArt"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: Frame].self, from: data)) ?? [:]
    }()

    private struct IndexedFrame {
        let frame: Frame
        let unit: Double
        let cleatX: Double?
    }

    // Bundled sheets never change. Resolve each authored pose and scale once per sheet, rather than on every timeline sample.
    private static let indexedFrames = manifest?.kinds.mapValues { sheets in
        sheets.mapValues { sheet in
            var widestDefault: Double?
            var widestByHeight: [Double: Double] = [:]
            for frame in sheet.frames {
                let width = frame.rect[2]
                if let height = frame.referenceHeight {
                    widestByHeight[height] = max(widestByHeight[height] ?? width, width)
                } else {
                    widestDefault = max(widestDefault ?? width, width)
                }
            }
            let defaultUnit = min(24 / sheet.referenceHeight, 26 / (widestDefault ?? sheet.referenceHeight))
            var poses: [String: IndexedFrame] = [:]
            for frame in sheet.frames where poses[frame.action] == nil {
                let unit = frame.referenceHeight.map { height in
                    min(24 / height, 26 / (widestByHeight[height] ?? frame.rect[2]))
                } ?? defaultUnit
                let cleat:Double?
                if frame.action == "runA" || frame.action == "runB" {
                    let sole=frame.clipRows.suffix(6).filter {$0.count == 3 && $0[2]>0}
                    let width=sole.reduce(0) {$0+$1[2]}
                    cleat=width>0 ? sole.reduce(0.0) {$0+(Double($1[1])+Double($1[2])/2)*Double($1[2])}/Double(width):nil
                } else {cleat=nil}
                poses[frame.action] = IndexedFrame(frame: frame, unit: unit, cleatX: cleat)
            }
            return poses
        }
    }

    private static let cache: NSCache<NSString,UIImage> = {
        let c=NSCache<NSString,UIImage>();c.totalCostLimit=48*1024*1024
        #if DEBUG
        c.delegate=cacheMetrics
        #endif
        return c
    }()
    #if DEBUG
    static let cacheMetrics=FieldCacheMetrics()
    static func resetCacheForVerification() {cache.removeAllObjects();cacheMetrics.reset()}
    #endif
    static func samples(_ motion:FieldSpriteMotion,kind:String,left:Bool) -> [Sample] {
        if kind == "runner", let sample = FieldingArt.runner(motion) { return [sample] }
        if kind == "fielder", let pose = motion.defense,
           let sample = FieldingArt.sample(pose, left: left, planted: motion.plantedThrow) { return [sample] }
        var turn: FieldFacing?
        if let pose = motion.battery, kind == (pose.catcher ? "catcher" : "fielder") {
            turn = pose.turn(toward: motion.facing)
            if turn == nil, let sample = FieldingArt.sample(pose, left: left) { return [sample] }
        }
        if kind == "fielder", let pose = motion.readiness {
            turn = pose.turn(toward: motion.facing)
            if turn == nil, let sample = FieldingArt.sample(pose, left: left) { return [sample] }
        }
        if kind == "fielder", let pose = motion.pursuit,
           let sample = FieldingArt.sample(pose, facing: motion.facing, left: left) { return [sample] }
        let bagPose = kind == "fielder" ? motion.bagPose : nil
        let platePose = kind == "catcher" ? motion.platePose : nil
        let facing = turn ?? motion.exchange?.bagFacing ?? (bagPose == nil && platePose == nil ? motion.facing : .east)
        let direction = left ? (8 - facing.rawValue) % 8 : facing.rawValue
        guard let sheet=indexedFrames?[kind]?[directions[direction]] else {return []}
        let p=max(0,min(1,motion.progress))
        let caught=motion.airCatch && kind == "fielder" ? "airCatch":motion.chestCatch && kind == "fielder" ? "gather":"catch"
        // One opaque frame. At equal weights the later pose owns the hand / mitt contact.
        var action: String
        switch motion.stage {
        case .ready: action = "ready"
        case .run:
            // Rear views retain the uniform number and the original eight-way art.
            if let pursuit = motion.pursuit { action = pursuit.frame < 5 ? "runB" : "runA" }
            else { action = sin(motion.gait) >= 0 ? "runB" : "runA" }
        case .catchBall: action = p < 0.5 ? "ready" : caught
        case .gather:
            if motion.willThrow { action = p < 0.5 ? caught : "gather" }
            else { action = p < 0.25 ? caught : p < 0.75 ? "gather" : "ready" }
        case .windup: action = p < 0.25 ? "gather" : p < 0.75 ? "windup" : "release"
        case .release: action = "release"
        case .followThrough:
            if kind == "catcher" { action = p < 0.5 ? "release" : "ready" }
            else { action = p < 0.25 ? "release" : p < 0.75 ? "followThrough" : "ready" }
        }
        if kind == "runner" && motion.runnerPose == .slide {
            let phase=motion.reducedArrival ? 0.5:motion.arrivalProgress
            action = phase < 0.24 ? "slideEnter" : phase < 0.82 ? "slideHold" : "slideRecover"
        } else if kind == "fielder" && motion.awaitingTransfer {
            action = "baseReach"
        } else if let platePose {
            action = platePose.rawValue
        } else if let bagPose {
            action = bagPose.rawValue
        } else if kind != "runner" && motion.baseReceive != .none {
            switch motion.receivePose {
            case .reach: action = "baseReach"
            case .secure, .recover: action = "baseSecure"
            case .tag: action = "baseTag"
            }
        }
        if kind == "fielder", let transfer = motion.throwTransfer {
            if motion.stage == .gather { action = transfer.gather(p) }
            if motion.stage == .windup { action = transfer.windup(p, facing: motion.facing) }
        } else if kind == "fielder", motion.relayTransfer {
            if motion.stage == .gather { action = p < 0.5 ? "transferSecure" : "transferExtract" }
            if motion.stage == .windup { action = p < 0.25 ? "transferPlant" : p < 0.75 ? "windup" : "release" }
        }
        if motion.bracing && kind != "runner" { action = "catch" }
        if kind != "runner", motion.errorPose != .none {
            action = motion.errorPose == .spill ? "spill" : motion.errorPose == .reach ? "missReach" :
                motion.errorPose == .scoop ? "scoop" : "scoopSecure"
        }
        if let exchange = motion.exchange { action = exchange.action(motion) }
        if let phase = motion.supportLift, kind == "fielder",
           let sample = FieldingArt.drawing(.lift, phase: phase, direction: direction, kind: kind, left: left) {
            return [sample]
        }
        if let (drawing, phase) = motion.transferFootwork?.drawing ?? motion.groundDrawing,
           kind == "fielder", motion.exchange == nil,
           let sample = FieldingArt.drawing(drawing, phase: phase, direction: direction, kind: kind, left: left) {
            return [sample]
        }
        if motion.defenderStride, (action == "runA" || action == "runB"), kind != "runner" {
            let phase = motion.pursuit.map { Double($0.frame) * .pi / 5 } ?? motion.gait
            if let sample = FieldingArt.drawing(.stride, phase: phase, direction: direction, kind: kind, left: left) {
                return [sample]
            }
        }
        guard let indexed = sheet[action] ?? sheet["ready"] else { return [] }
        var frame = indexed.frame
        if kind == "fielder", motion.plantedThrow || motion.exchange == .returnThrow {
            // Preserve the original scale and both ball anchors while changing the footwork.
            let key = directions[direction] + "-" + action
            // The hop sheet changes only the feet on extract/plant. The pivot stays on the bag until control.
            let step = motion.throwTransfer == .air || motion.transferFootwork == .step
            let hop = step ? throwingSteps["hop-" + key] : nil
            frame = hop ?? throwingSteps[key] ?? frame
        }
        return [Sample(frame: frame, weight: 1, unit: indexed.unit,
                       mirrored: left != frame.sourceLeft, rearFacing: direction == 0,
                       cleatX: kind == "runner" ? indexed.cleatX : nil)]
    }
    static func contact(_ motion:FieldSpriteMotion,kind:String,left:Bool,hand:Bool) -> CGPoint? {
        let frames=samples(motion,kind:kind,left:left);guard !frames.isEmpty else {return nil}
        return frames.reduce(CGPoint.zero) {point,sample in
            let f=sample.frame,a=hand ? f.hand:f.glove
            return CGPoint(x:point.x+(a[0]-f.pivot[0])*sample.unit*sample.weight*(sample.mirrored ? -1:1),
                           y:point.y+(a[1]-f.pivot[1])*sample.unit*sample.weight)
        }
    }
    static func image(_ sample:Sample,kit:Int,skin:Int,hair:Int,number:Int,back:Bool,style:GameUniformStyle?=nil,prepared:Prepared?=nil,cut:Int?=nil) -> UIImage? {
        let request=Request(sample:sample,kit:kit,skin:skin,hair:hair,number:number,back:back,style:style,cut:cut)
        let key=request.key as NSString
        if let result=prepared?.images[request.key] {
            #if DEBUG
            if MatchRenderMetrics.enabled {MatchRenderMetrics.preparedHits+=1}
            #endif
            return result
        }
        #if DEBUG
        if prepared != nil && MatchRenderMetrics.enabled {MatchRenderMetrics.preparedMisses+=1}
        #endif
        if let result=cache.object(forKey:key) {
            #if DEBUG
            cacheMetrics.hit()
            #endif
            return result
        }
        #if DEBUG
        cacheMetrics.miss()
        #endif
        let sheet = request.frame.file == FieldingArt.readyFile ? readySheet : sourceSheet(request.frame.file)
        guard let original = sheet, let result = build(request, original: original) else { return nil }
        remember(result, for: key)
        return result
    }

    // The three background fielders share one sheet across their pitch frames.
    private static let readySheet = sourceSheet(FieldingArt.readyFile)
    private static func sourceSheet(_ file: String) -> CGImage? {
        guard let url = Bundle.main.url(forResource: file, withExtension: nil, subdirectory: "MatchArt") else { return nil }
        return UIImage(contentsOfFile: url.path)?.cgImage
    }

    private static func remember(_ image: UIImage, for key: NSString) {
        guard let pixels = image.cgImage else { return }
        let cost = pixels.bytesPerRow * pixels.height
        #if DEBUG
        cacheMetrics.insert(image, cost: cost)
        #endif
        cache.setObject(image, forKey: key, cost: cost)
    }
    struct Request:Sendable {
        let frame:Frame
        let kit:Int,skin:Int,hair:Int,number:Int
        let back:Bool,mirrored:Bool
        let style:GameUniformStyle?
        let cut: Int?
        let garmentBack: Bool
        let garmentMirrored: Bool
        init(sample:Sample,kit:Int,skin:Int,hair:Int,number:Int,back:Bool,style:GameUniformStyle?=nil,cut:Int?=nil) {
            self.cut=cut
            frame=sample.frame;self.style=style;self.kit=kit;self.skin=skin;self.hair=hair
            self.number=back && sample.rearFacing ? number:0;self.back=back && sample.rearFacing;mirrored=self.back && sample.mirrored
            garmentBack = style?.pro != nil && back
            garmentMirrored = style?.pro != nil && sample.mirrored
        }
        // The on-screen node compares values every tick. Only a changed pose needs
        // the string used by the shared image cache and the preload dictionary.
        struct TextureID: Equatable {
            let file: String
            let rect: [Double]
            let kit, skin, hair, number: Int
            let back, mirrored: Bool
            let style: String
            let cut: Int?
            let garmentBack, garmentMirrored: Bool?

            var key: String {
                let base = "\(file):\(rect):\(kit):\(skin):\(hair):\(number):\(back):\(mirrored):\(style)"
                    + (cut.map { ":cut\($0)" } ?? "")
                guard let garmentBack, let garmentMirrored else { return base }
                return "\(base):\(garmentBack):\(garmentMirrored)"
            }
        }

        var textureID: TextureID {
            TextureID(file: frame.file, rect: frame.rect, kit: kit, skin: skin, hair: hair, number: number,
                      back: back, mirrored: mirrored, style: style?.id ?? "legacy", cut: cut,
                      garmentBack: style?.pro == nil ? nil : garmentBack,
                      garmentMirrored: style?.pro == nil ? nil : garmentMirrored)
        }
        var key: String { textureID.key }
    }
    // Only immutable pixels are shared. The scene, cast and clock belong to the current replay.
    struct Prepared:Sendable {
        let images:[String:UIImage]
        var bytes:Int {images.values.reduce(0) {$0+($1.cgImage.map {$0.bytesPerRow*$0.height} ?? 0)}}
    }
    static func prepare(_ requests:[String:Request]) async -> Prepared? {
        guard !Task.isCancelled else { return nil }
        var ready: [String: UIImage] = [:]
        let missing = requests.filter { key, _ in
            guard let image = cache.object(forKey: key as NSString) else { return true }
            ready[key] = image
            return false
        }
        if missing.isEmpty { return Prepared(images: ready) }
        guard let built = await rasterize(missing), !Task.isCancelled else { return nil }
        for (key, image) in built.images {
            // A concurrent pitch preview may have completed the same uniform while we suspended.
            if let existing = cache.object(forKey: key as NSString) {
                ready[key] = existing
            } else {
                remember(image, for: key as NSString)
                ready[key] = image
            }
        }
        return Prepared(images: ready)
    }

    private static func rasterize(_ requests: [String: Request]) async -> Prepared? {
        let worker=Task.detached(priority:.userInitiated) { () -> Prepared? in
            // Share immutable atlases within one cold preparation only. Large frames go first.
            var atlases: [String: UIImage] = [:]
            for file in Set(requests.values.map { $0.frame.file }) {
                guard !Task.isCancelled else { return nil }
                if let url = Bundle.main.url(forResource: file, withExtension: nil, subdirectory: "MatchArt") {
                    atlases[file] = UIImage(contentsOfFile: url.path)
                }
            }
            let ordered = requests.sorted { a, b in
                let x = a.value.frame.rect, y = b.value.frame.rect
                let lhs = x[2] * x[3], rhs = y[2] * y[3]
                return lhs == rhs ? a.key < b.key : lhs > rhs
            }
            let workers = min(ordered.count, 4, max(1, ProcessInfo.processInfo.activeProcessorCount / 2))
            return await withTaskGroup(of:[String:UIImage]?.self) { group in
                for workerIndex in 0..<workers {
                    group.addTask { [atlases] in
                        var images: [String: UIImage] = [:]
                        for i in stride(from: workerIndex, to: ordered.count, by: workers) {
                            guard !Task.isCancelled else { return nil }
                            let (key, request) = ordered[i]
                            let image: UIImage? = autoreleasepool {
                                atlases[request.frame.file]?.cgImage.flatMap { build(request, original: $0) }
                            }
                            if let image {images[key]=image}
                        }
                        return images
                    }
                }
                var images:[String:UIImage]=[:]
                for await batch in group {
                    guard let batch else {group.cancelAll();return nil}
                    images.merge(batch,uniquingKeysWith: { first,_ in first })
                }
                return Task.isCancelled ? nil:Prepared(images:images)
            }
        }
        return await withTaskCancellationHandler(operation:{await worker.value},onCancel:{worker.cancel()})
    }
    nonisolated private static func build(_ request:Request,original:CGImage) -> UIImage? {
        let f=request.frame,kit=request.kit,skin=request.skin,hair=request.hair,number=request.number,back=request.back
        guard let crop=original.cropping(to:CGRect(x:f.rect[0],y:f.rect[1],width:f.rect[2],height:f.rect[3])) else {return nil}
        let w=crop.width,h=crop.height,format=CGBitmapInfo.byteOrder32Big.rawValue|CGImageAlphaInfo.premultipliedLast.rawValue
        var bytes=[UInt8](repeating:0,count:w*h*4)
        let ok=bytes.withUnsafeMutableBytes {buffer -> Bool in
            guard let c=CGContext(data:buffer.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:format) else {return false}
            c.draw(crop,in:CGRect(x:0,y:0,width:w,height:h));return true
        }
        guard ok else {return nil}
        if FieldingArt.usesPalette(f.file) {
            FieldingArt.tint(&bytes, request: request)
            return rasterImage(bytes, width: w, height: h, format: format)
        }
        var bounds=[(Int,Int)](repeating:(0,0),count:h)
        let pro = request.style?.pro != nil
        let catcher = f.file.hasPrefix("catcher-")
        let runner = f.file.hasPrefix("runner-")
        let width=Double(w),height=Double(h)
        let gloveX=f.glove[0],gloveY=f.glove[1],gloveRadiusX=width*0.16,gloveRadiusY=height*0.18
        let hairTop=height*0.19,hairBottom=height*0.36,hairLeft=width*0.23,hairRight=width*0.77
        let needsClothMask = back || (pro && !catcher)
        var backCloth = [Bool](repeating: false, count: needsClothMask ? w*h : 0)
        var sumX = 0.0, sumY = 0.0, clothCount = 0.0
        // In other poses the blue fabric can be a raised cleat, so its existing colors stay in place.
        let standingFielder = f.action == "ready" && (f.file == "fielder-s-v1.png" || f.file == "fielder-n-v1.png")
        for row in f.clipRows where row.count==3 && row[0]<h {bounds[row[0]]=(row[1],row[1]+row[2])}
        let visible = bounds.map { left, right -> Range<Int> in
            let start = min(w, max(0, left))
            return start..<min(w, max(start, right))
        }
        bytes.withUnsafeMutableBytes { buffer in
            guard let pixels = buffer.baseAddress else { return }
            for (y, span) in visible.enumerated() {
                let row = pixels.advanced(by: y*w*4)
                memset(row, 0, span.lowerBound*4)
                memset(row.advanced(by: span.upperBound*4), 0, (w-span.upperBound)*4)
            }
        }
        bytes.withUnsafeMutableBufferPointer { pixels in
        for y in 0..<h {
            let ny=Double(y)/height
            let sleeveRow = pro && standingFielder && (0.40...0.52).contains(ny)
            let pantsRow = !(pro && catcher) && ny > 0.56 && ny < 0.81
            let hairRow = Double(y) > hairTop && Double(y) < hairBottom
            let checkGlove = !runner && abs(Double(y) - gloveY) <= gloveRadiusY
            let clothRow = needsClothMask && (0.30...0.65).contains(ny)
            for x in visible[y] {
            let i=(y*w+x)*4,a=Int(pixels[i+3])
            guard a>128 else {continue}
            let r:Double,g:Double,b:Double
            if a == 255 {r=Double(pixels[i]);g=Double(pixels[i+1]);b=Double(pixels[i+2])}
            else {r=Double(pixels[i])*255/Double(a);g=Double(pixels[i+1])*255/Double(a);b=Double(pixels[i+2])*255/Double(a)}
            let nx=Double(x)/width
            var color:Int?,shade=1.0
            if b>40 && b>r*1.35 && b>g*1.08 {
                if clothRow, (0.30...0.68).contains(nx) {
                    backCloth[y*w+x] = true
                    if back { sumX += Double(x); sumY += Double(y); clothCount += 1 }
                }
                if let style=request.style {
                    if catcher { color = style.gear ?? style.sleeves }
                    else if ny < 0.30 { color = ny > 0.26 ? style.brim : style.cap }
                    else if ny < 0.56 {
                        color = style.shirt(x: nx, y: (ny - 0.32) / 0.24, back: request.garmentBack, mirrored: request.garmentMirrored)
                    } else if pro && standingFielder && (0.77..<0.865).contains(ny) {
                        color = style.sock(base: style.sleeves, y: (ny - 0.77) / 0.095)
                    } else { color = style.gear ?? style.sleeves }
                } else {color=kit}
                shade=max(0.3,min(1.5,b/155))
            }
            else if sleeveRow, nx < 0.36 || nx > 0.64, let style = request.style,
                    min(r,g,b) > 110, max(r,g,b)-min(r,g,b) < 65 {
                color = style.sleeve(base: style.sleeves, y: 1)
                shade = max(0.35, min(1.1, (r + g + b) / 735))
            }
            else if pantsRow, let style = request.style, min(r,g,b)>110, max(r,g,b)-min(r,g,b)<65 {
                if pro && !catcher {
                    let (left, right) = bounds[y]
                    color = style.leg(base: style.pants, x: Double(x - left) / Double(right - left),
                                      y: (ny - 0.56) / 0.25,
                                      back: request.garmentBack, mirrored: request.garmentMirrored)
                } else { color = style.pants }
                shade=max(0.35,min(1.1,(r+g+b)/735))
            }
            // Keep the glove's brown leather independent from skin recoloring.
            else if r > 185, r > g*1.13, g > b*1.12, g > 95, !checkGlove || abs(Double(x)-gloveX) > gloveRadiusX {
                color=skin;shade=max(0.45,min(1.2,r/240))
            }
            else if hairRow && Double(x)>hairLeft && Double(x)<hairRight && r<65 && abs(r-g)<22 && abs(g-b)<22 {
                if back, let cut = request.cut,
                   (Double(y)-hairTop)/(hairBottom-hairTop) > PlayerMotionArt.napeDepth(style: cut, x: (Double(x)-hairLeft)/(hairRight-hairLeft)) {
                    color=skin
                    shade=0.86
                } else {
                    color=hair
                    shade=max(0.5,(r+g+b)/100)
                }
            }
            if let color {
                pixels[i]=UInt8(min(255,Double((color>>16)&255)*shade)*Double(a)/255)
                pixels[i+1]=UInt8(min(255,Double((color>>8)&255)*shade)*Double(a)/255)
                pixels[i+2]=UInt8(min(255,Double(color&255)*shade)*Double(a)/255)
            }
        }}}
        if !back && !(pro && catcher) {
            request.style?.drawMark(at: CGPoint(x: Double(w) * (request.garmentMirrored ? 0.65 : 0.35), y: Double(h) * 0.40), unit: 1,
                                    mirrored: request.garmentMirrored, eligible: pro ? backCloth : nil, bytes: &bytes, width: w, height: h)
        }
        if back, number >= 0, clothCount > 0 {
            let center=CGPoint(x:f.numberCenter?[0] ?? sumX/clothCount,y:f.numberCenter?[1] ?? sumY/clothCount)
            let ink=request.style?.ink ?? 0xf4f0db
            PlayerMotionArt.drawNumber(number,at:center,angle:0,mirrored:request.mirrored,unit:max(2,w/70),
                ink:ink,outline:GameUniformStyle.outline(for:ink),eligible:backCloth,bytes:&bytes,width:w,height:h)
        }
        return rasterImage(bytes, width: w, height: h, format: format)
    }
    nonisolated private static func rasterImage(_ bytes: [UInt8], width w: Int, height h: Int, format: UInt32) -> UIImage? {
        guard let provider=CGDataProvider(data:Data(bytes) as CFData),let cg=CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:w*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo(rawValue:format),provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent) else {return nil}
        return UIImage(cgImage:cg)
    }
    @discardableResult static func draw(in context:GraphicsContext,at point:CGPoint,scale:Double,motion:FieldSpriteMotion,
            kind:String,kit:Int,skin:Int,hair:Int,number:Int,left:Bool,selected:Bool,out:Bool,style:GameUniformStyle?=nil,prepared:Prepared?=nil,cut:Int?=nil) -> Bool {
        let frames=samples(motion,kind:kind,left:left);guard !frames.isEmpty else {return false}
        var c=context
        c.translateBy(x: motion.waitingOffset.x * scale, y: motion.waitingOffset.y * scale)
        c.opacity *= motion.opacity(retired: out)
        c.fill(Path(ellipseIn:CGRect(x:point.x-7*scale,y:point.y-1*scale,width:14*scale,height:3*scale)),with:.color(.black.opacity(0.25)))
        if selected {c.stroke(Path(ellipseIn:CGRect(x:point.x-8*scale,y:point.y-2*scale,width:16*scale,height:4*scale)),with:.color(GameTheme.gold),lineWidth:1)}
        if kind == "runner" && !motion.reducedArrival && [.slide,.decelerate].contains(motion.runnerPose) {
            for i in 0..<3 {
                let trail=Double(i+1)*3
                let alpha=(1-motion.arrivalProgress)*0.55
                c.fill(Path(CGRect(x:point.x-motion.facing.vector.x*trail*scale,y:point.y+Double(i%2)*scale,width:2*scale,height:scale)),with:.color(Color(hex:0xc39962).opacity(alpha)))
            }
        }
        for sample in frames {
            guard let image=image(sample,kit:kit,skin:skin,hair:hair,number:number,back:motion.facing.back && kind != "catcher",style:style,prepared:prepared,cut:cut) else {return false}
            let f=sample.frame,u=sample.unit*scale
            let offset=sample.bodyOffset(for:motion)
            var layer=c;layer.opacity *= sample.weight
            layer.translateBy(x:point.x+offset.x*scale,y:point.y+offset.y*scale)
            if kind == "runner" { layer.scaleBy(x: 1, y: 1 - motion.runnerCompression) }
            if sample.mirrored {layer.scaleBy(x:-1,y:1)}
            let rect=CGRect(x:-f.pivot[0]*u,y:-f.pivot[1]*u,width:f.rect[2]*u,height:f.rect[3]*u)
            InplaySpritePixels.source(image).draw(in: layer, rect: rect)
        }
        return true
    }
}

// A transient presentation clock. It is never encoded in the career/match ledger.
struct FieldContactHandoff {
    let startedAt:Double
    let cutAt:Double
    let sourcePoint:CGPoint // top-left normalized coordinates in the SpriteKit arena
    var sourceFrame:CGRect = .zero
    func elapsed(at now:Double) -> Double {max(0,now-startedAt)}
    func delayed(by seconds:Double) -> Self {
        Self(startedAt:startedAt+seconds,cutAt:cutAt+seconds,sourcePoint:sourcePoint,sourceFrame:sourceFrame)
    }
}

enum FieldContactPresentation {
    static let cameraDuration=0.24
    static func duration(_ play:MatchDetailedPlay) -> Double {max(0,min(0.28,play.flight*0.30))}
    static func matches(_ play:MatchDetailedPlay,previous:CareerMatch,action:String) -> Bool {
        play.half == previous.half && play.order == (previous.half%2 == 1 ? previous.homeOrder:previous.awayOrder) && action != "watch"
    }
    static func sourcePoint(_ play:MatchDetailedPlay,time:Double,origin:CGPoint,size:CGSize) -> CGPoint {
        let t=max(0,min(play.duration,time)),first=FieldNode.sample(play.ball,at:0)
        let start=InplayFieldProjection.point(first,size:size)
        let point=InplayFieldProjection.point(FieldNode.sample(play.ball,at:t),size:size)
        return CGPoint(x:origin.x+(point.x-start.x)/size.width,
                       y:origin.y+(point.y-start.y-FieldReplayPresentation.lift(play,time:t,height:size.height))/size.height)
    }
    static func cameraOffset(_ handoff:FieldContactHandoff?,fieldPoint:CGPoint,canvas:CGRect,now:Double,reduced:Bool) -> CGPoint {
        guard !reduced,let h=handoff,h.sourceFrame.width>0,h.sourceFrame.height>0 else {return .zero}
        let global=CGPoint(x:h.sourceFrame.minX+h.sourcePoint.x*h.sourceFrame.width,y:h.sourceFrame.minY+h.sourcePoint.y*h.sourceFrame.height)
        guard canvas.contains(global) else {return .zero}
        let p=max(0,min(1,(now-h.cutAt)/cameraDuration)),remaining=pow(1-p,3)
        return CGPoint(x:(global.x-canvas.minX-fieldPoint.x)*remaining,y:(global.y-canvas.minY-fieldPoint.y)*remaining)
    }
}

enum MatchPresentation {
    static func batContact(action: String) -> CGPoint {
        let bunt = action == "bunt"
        let feet = bunt ? 471.0 : 503.0
        return CGPoint(x: -0.005 + 0.62 * (bunt ? 416 : 426) / 512,
                       y: 0.34 + 0.61 * (1 - feet / 512) + 0.61 * (bunt ? 245 : 266) / 512)
    }
    static func fieldSize(available: CGSize, role: PlayerRole, chromeHeight: CGFloat = 310) -> CGSize {
        let ratio = MatchPitchProjection(role: role).aspectRatio
        let height = min(max(150, available.height - chromeHeight), max(1, available.width) / ratio)
        return CGSize(width: height * ratio, height: height)
    }
    static func countPulse(_ outcome: String?) -> String? {
        switch outcome {
        case "볼", "볼넷": "B"
        case "루킹 스트라이크", "헛스윙", "삼진": "S"
        default: nil
        }
    }
    static func pitchName(_ result: ManualMatchResult?) -> String {
        guard let result else { return "투구 대기" }
        return result.pitchCode.flatMap { PitchType(rawValue: $0)?.label } ?? "구종 미기록"
    }
}

// Game-time calibration, separate from saved velocity and phase-based judgments.
struct PitchFlightPresentation {
    let flightDuration: Double
    var battingDuration: Double { flightDuration / MatchDelivery.contactPhase }
    init(delivery: MatchDelivery) {
        flightDuration = delivery.flightDuration
    }
}

enum MatchBallPath {
    static func movement(_ code: String) -> (lateral: Double, drop: Double) {
        switch PitchType(rawValue: code) ?? .fourSeam {
        case .fourSeam: (0, 0.018)
        case .twoSeam: (-0.055, 0.05)
        case .cutter: (0.06, 0.035)
        case .slider: (0.10, 0.06)
        case .curve: (0.065, 0.23)
        case .changeup: (-0.05, 0.12)
        case .fork: (0, 0.20)
        case .sweeper: (0.19, 0.07)
        case .knuckle: (0.025, 0.16)
        }
    }
    static func point(from start: CGPoint, to end: CGPoint, size: CGSize, role: PlayerRole,
                      hand: String, code: String, progress: Double) -> CGPoint {
        let t = min(1, max(0, progress))
        let depth = role == .batter ? t / (2.4 - 1.4 * t) : 2.4 * t / (1 + 1.4 * t)
        // A late-breaking arc returns to the saved endpoint without oscillation.
        let bend = depth - depth * depth * depth
        let movement = movement(code)
        let lateral = movement.lateral * (hand == "left" ? -1.0 : 1)
        let drop = movement.drop
        return CGPoint(x: start.x + (end.x - start.x) * depth - lateral * size.width * bend,
                       y: start.y + (end.y - start.y) * depth + drop * size.height * bend)
    }
}

struct MatchPixelButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    var selected = false
    var primary = false
    var fillsWidth = true
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(.subheadline, design: .monospaced, weight: .bold))
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .managementButtonChrome(variant: configuration.role == .destructive ? .destructive : (primary ? .primary : .secondary), selected: selected,
                                    pressed: configuration.isPressed, enabled: enabled,
                                    focused: focused, minHeight: primary ? 48 : 44)
    }
}

struct MatchScoreStrip: View {
    let match: CareerMatch
    let pitchCount: Int?
    let pulse: String?
    let pulseAt: Date
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var typeSize
    private let ink = Color(hex: 0xeee9cd)
    var body: some View {
        TimelineView(.animation(minimumInterval: 0.2, paused: reduced || pulse == nil)) { timeline in
            let elapsed = timeline.date.timeIntervalSince(pulseAt)
            let blink = !reduced && elapsed >= 0 && elapsed < 1.2 && Int(elapsed / 0.2).isMultiple(of: 2)
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
            layout {
                HStack(spacing: 8) {
                    VStack(spacing: 4) {
                        Text("\(match.half / 2 + 1) \(match.half % 2 == 0 ? "▲" : "▼")").bold()
                        Text(pitchCount.map { "P \($0)" } ?? "BAT").font(.system(.caption2, design: .monospaced))
                            .accessibilityIdentifier("boardPitchCount")
                    }.frame(minWidth: 32)
                    HStack(spacing: 8) {
                        lamps("B", count: match.balls, total: 3, blink: blink)
                        lamps("S", count: match.strikes, total: 2, blink: blink)
                        lamps("O", count: match.outs, total: 2, blink: blink)
                    }.accessibilityElement(children: .ignore)
                        .accessibilityLabel("B \(match.balls) S \(match.strikes) O \(match.outs)")
                        .accessibilityIdentifier("careerGameCount")
                }
                if !typeSize.isAccessibilitySize { Rectangle().fill(ink.opacity(0.25)).frame(width: 1) }
                let details = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
                details {
                    VStack(spacing: 2) {
                        Text(MatchPresentation.pitchName(match.lastManual)).font(.caption.bold())
                            .lineLimit(1).minimumScaleFactor(0.8).accessibilityIdentifier("boardPitchName")
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Text(match.lastManual.map { String($0.speed) } ?? "–––").lineLimit(1).minimumScaleFactor(0.8).font(.system(.title2, design: .monospaced, weight: .bold)).foregroundStyle(GameTheme.gold)
                            Text("km/h").font(.caption2)
                        }
                    }.frame(maxWidth: .infinity).accessibilityElement(children: .combine).accessibilityIdentifier("boardPitchSpeed")
                    VStack(alignment: .leading, spacing: 4) {
                        Text("날씨 · 예시").font(.caption2)
                        Text("맑음 22°C").font(.caption2.bold())
                        Text("바람 ↑ 2m/s").font(.caption2)
                    }.accessibilityLabel("예시 날씨 맑음 22도, 외야 방향 바람 초속 2미터")
                }
            }.foregroundStyle(ink).padding(8).frame(maxWidth: .infinity, minHeight: 64)
                .background(Color(hex: 0x0b3552))
                .overlay(Rectangle().strokeBorder(Color(hex: 0x69a4bf), lineWidth: 1))
        }.accessibilityElement(children: .contain).accessibilityIdentifier("matchScoreboard")
    }
    private func lamps(_ label: String, count: Int, total: Int, blink: Bool) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 3) { Text(label).font(.caption2); Text("\(count)").font(.system(.headline, design: .monospaced, weight: .bold)) }
            HStack(spacing: 3) {
                ForEach(0..<total, id: \.self) { i in
                    let confirming = pulse == label && i == (count == 0 ? total - 1 : min(count, total) - 1)
                    Rectangle().fill(i < count || confirming ? (label == "B" ? Color(hex: 0x82e6b2) : Color(hex: 0xed7c6b)) : Color(hex: 0x082337))
                        .frame(width: 6, height: 6).overlay(Rectangle().strokeBorder(ink.opacity(0.5), lineWidth: 0.5))
                        .opacity(confirming && blink ? 0.2 : 1)
                }
            }
        }
    }
}

struct MatchGrip: View {
    let code: String
    let hand: String
    static func image(code: String) -> UIImage? {
        let extra: [String: Int] = ["two-seam": 0, "cutter": 2, "sweeper": 3, "curve": 4, "fork": 6, "knuckle": 7]
        if let cell = extra[code] { return MatchArt.cell("grips-extra", column: cell % 4, row: cell / 4, columns: 4, rows: 2) }
        return MatchArt.image(code == "slider" ? "grip-slider" : code == "changeup" ? "grip-changeup" : "grip-fastball")
    }
    var body: some View {
        if let image = Self.image(code: code) {
            Image(uiImage: image).resizable().interpolation(.none).scaledToFit()
                .scaleEffect(x: hand == "left" ? -1 : 1, y: 1)
                .accessibilityLabel((hand == "left" ? "왼손 " : "오른손 ") + (PitchType(rawValue: code)?.label ?? "구종") + " 그립")
        }
    }
}

// Read-only projection of the completed ledger; never estimates missing statistics.
struct MatchResultSummary {
    struct Metric: Identifiable, Equatable {
        let id: String
        let label: String
        let value: String
    }
    let match: CareerMatch
    let fatigueBefore: Int
    let fatigueAfter: Int
    var outcome: String {
        match.teamScore == match.opponentScore ? "무승부" : (match.teamScore > match.opponentScore ? "승리" : "패배")
    }
    var metrics: [Metric] {
        guard match.appearance else { return [] }
        let l = match.line
        let values: [(String, String, String)] = match.role == "pitcher" ? [
            ("innings", "이닝", "\(l.pitchingOuts / 3).\(l.pitchingOuts % 3)"), ("pitches", "투구 수", "\(l.pitches)"),
            ("hitsAllowed", "피안타", "\(l.hitsAllowed)"), ("runsAllowed", "실점", "\(l.runsAllowed)"),
            ("pitchingWalks", "볼넷", "\(l.pitchingWalks)"), ("pitchingStrikeouts", "탈삼진", "\(l.pitchingStrikeouts)")
        ] : [
            ("plateAppearances", "타석", "\(l.plateAppearances)"), ("atBats", "타수", "\(l.atBats)"),
            ("hits", "안타", "\(l.hits)"), ("homeRuns", "홈런", "\(l.homeRuns)"),
            ("rbi", "타점", "\(l.rbi)"), ("walks", "볼넷", "\(l.walks)"), ("strikeouts", "삼진", "\(l.strikeouts)")
        ]
        var result=values.map { Metric(id: $0.0, label: $0.1, value: $0.2) }
        if (match.detailedFieldVersion ?? 0) >= 2,let plays=match.fieldPlays {
            let count=plays.filter { $0.secondThrow?.out == true && (match.role == "batter" ? $0.ownBatter : (($0.half % 2 == 1) != match.isHome)) }.count
            result.append(Metric(id:"doublePlays",label:match.role == "batter" ? "병살타" : "병살 유도",value:String(count)))
        }
        if (match.detailedFieldVersion ?? 0) >= 3,match.role == "batter" {
            let count=match.fieldPlays?.filter { $0.ownBatter && $0.sacrificeFly }.count ?? 0
            result.append(Metric(id:"sacrificeFlies",label:"희생플라이",value:String(count)))
        }
        if match.detailedFieldVersion == 5 {
            let plays=match.fieldPlays ?? []
            result.append(Metric(id:"fieldingErrors",label:"내 수비 실책",value:String(plays.filter { $0.misplay?.ownError == true }.count)))
            result.append(Metric(id:"teamErrors",label:"팀 실책",value:String(plays.filter { $0.misplay != nil && (($0.half % 2 == 1) != match.isHome) }.count)))
            if match.role == "batter" {result.append(Metric(id:"reachedOnError",label:"실책 출루",value:String(plays.filter { $0.ownBatter && $0.misplay?.reachedOnError == true }.count)))}
        }
        let extra: [(String, String, Int?)] = match.role == "pitcher"
            ? [("hitBatters", "몸에 맞는 공", l.hitBatters), ("wildPitches", "폭투", l.wildPitches)]
            : [("hitByPitch", "사구", l.hitByPitch), ("passedBalls", "포일", l.passedBalls)]
        for (id, label, value) in extra { if let value { result.append(Metric(id: id, label: label, value: String(value))) } }
        return result
    }
    var fatigueChange: String {
        let delta = fatigueAfter - fatigueBefore
        return delta == 0 ? "변화 없음" : (delta > 0 ? "+\(delta)" : "\(delta)")
    }
    var appliedTraits: [PlayerTrait] { match.lastFieldPlay?.appliedTraits ?? [] }
    var traitMessage: String {
        guard match.appearance else { return "비등판 · 개인 특성 적용 기록 없음" }
        guard let play = match.lastFieldPlay else { return "저장된 개인 주루·수비 경합이 없습니다." }
        guard play.appliedTraits != nil else { return "이전 기록 · 적용 특성 미기록" }
        return appliedTraits.isEmpty ? "마지막 개인 경합에 적용된 특성 없음" : "마지막 개인 경합에서 적용"
    }
}


enum FieldReplayPresentation {
    static func framesPerSecond(finished: Bool, previewTime: Double?, reduced: Bool) -> Int {
        finished || previewTime != nil || reduced ? 30 : 60
    }

    static func confirmedHitLabel(_ play: MatchDetailedPlay) -> String? {
        // Preserve the full ruling when the same play includes an out or an error.
        guard play.misplay == nil, play.outsAdded == 0 else { return nil }
        switch play.hitBases {
        case 1: return "안타"
        case 2: return "2루타"
        case 3: return "3루타"
        default: return nil
        }
    }

    static func hitSafeBase(_ play: MatchDetailedPlay, time: Double, finished: Bool) -> Int? {
        guard !finished, confirmedHitLabel(play) != nil,
              let batter = play.runners.first(where: { $0.from == 0 }), !batter.out,
              (1...3).contains(batter.destination),
              let arrival = batter.arrival(at: batter.destination) else { return nil }
        let safeAt = play.targetRunner == 0 ? max(arrival, play.decisionAt) : arrival
        return time >= safeAt && time < safeAt + 0.85 ? batter.destination : nil
    }

    static func hitSafeLayout(base: Int, size: CGSize) -> (bag: CGRect, badge: CGRect) {
        let point = InplayFieldProjection.point(DetailedFieldRules.bases[base], size: size)
        let bag = CGRect(x: point.x - 9, y: point.y - 4, width: 18, height: 8)
        let width: CGFloat = 56
        // The third-base lane is flanked by the runner and the backing pitcher.
        // Anchor the call above the bag so it stays clear as the camera pans.
        let x: CGFloat, y: CGFloat
        if base == 3 {
            x = point.x - width / 2
            y = point.y - 30 * InplayFieldProjection.actorScale(DetailedFieldRules.bases[3], size: size) - 22
        } else {
            x = base == 1 ? point.x - width - 16 : point.x + 16
            y = point.y - 32
        }
        let badge = CGRect(x: min(size.width - width - 4, max(4, x)), y: y, width: width, height: 22)
        return (bag, badge)
    }

    static func resultFrame(_ play: MatchDetailedPlay, size: CGSize, detail: String?) -> CGRect {
        // Keep the fielding catch visible above the call, including the saved final still.
        let catchOnly = play.fly?.caught == true && play.targetRunner == nil && detail == nil &&
            play.review?.ruling == nil && play.misplay == nil
        let y = catchOnly ? size.height - 54 : size.height * (size.height > size.width ? 0.38 : 0.27)
        return CGRect(x: size.width * (detail == nil ? 0.18 : 0.04), y: y,
                      width: size.width * (detail == nil ? 0.64 : 0.92), height: detail == nil ? 32 : 78)
    }

    static func resultTitle(_ play:MatchDetailedPlay, officialRecordLabel:String? = nil) -> String {
        if officialRecordLabel != nil, let error=play.misplay {return error.kind == .fielding ? "포구 놓침":"송구 놓침"}
        if let ruling=play.review?.ruling {
            switch ruling.kind {case .foul:return "FOUL";case .groundRuleDouble:return "GROUND-RULE DOUBLE";case .overthrow:return "BALL DEAD";case .fairBase:break}
        }
        if let error=play.misplay {return error.kind == .fielding ? "포구 실책":"악송구"}
        return play.secondThrow?.out == true ? "DOUBLE PLAY":play.fly?.caught == true && play.targetRunner == nil ? "CATCH · OUT":play.out ? "OUT":"SAFE"
    }
    static func errorDetail(_ play:MatchDetailedPlay,ownTeamFielding:Bool,officialRecordLabel:String? = nil) -> String? {
        guard let error=play.misplay else {return nil}
        let positions=["투수","포수","1루수","2루수","3루수","유격수","좌익수","중견수","우익수"]
        let result=officialRecordLabel ?? (error.reachedOnError ? "실책 출루 · 안타 제외":error.ordinaryHitBases>0 ? "안타 인정 · 실책 별도":error.extraBases.isEmpty ? "실책으로 주자 생존":"실책으로 추가 진루")
        return "\(ownTeamFielding ? "우리 팀":"상대 팀") \(positions[error.fielder]) · \(result)"
    }
    static func stageHeight(width:CGFloat,available:CGFloat,accessibility:Bool=false) -> CGFloat {
        max(320,min(width*1.5+36,available-112)) + (accessibility ? 160:0)
    }
    static func elapsed(start:Double?,handoff:FieldContactHandoff?,now:Double) -> Double {
        handoff?.elapsed(at:now) ?? start.map {max(0,now-$0)} ?? 0
    }
    static func seconds(_ play:MatchDetailedPlay,reduced:Bool,animated:Bool) -> Double {
        animated ? max(3,play.duration):0
    }
    static func time(_ play:MatchDetailedPlay,elapsed:Double,reduced:Bool,animated:Bool) -> Double {
        guard animated else {return play.duration}
        let time=min(play.duration,max(0,elapsed))
        guard reduced else {return time}
        // Reduced motion uses readable, ordered stills instead of skipping to the result.
        return stepTimes(play).last(where:{$0<=time}) ?? 0
    }
    static func stepTimes(_ play:MatchDetailedPlay) -> [Double] {
        var moments=[0,play.flight,play.pickupAt,play.releaseAt,play.ballAt,play.controlAt,play.duration]
            + (play.relay.map {[$0.receiveAt,$0.releaseAt]} ?? [])
            + (play.secondThrow.map {[$0.releaseAt,$0.ballAt,$0.controlAt]} ?? [])
            + (play.misplay.map {[$0.at,$0.scatteredAt,$0.recoveredAt]} ?? [])
        moments += play.runners.flatMap {$0.nodes.map(\.at)}
        moments += FieldMisplayAnimation.moments(play)+FieldRelayTransfer.moments(play)
        var motionMoments:[Double]=[]
        if play.fielders.indices.contains(play.fielder) {
            for (start,end) in zip(play.fielders[play.fielder],play.fielders[play.fielder].dropFirst()) where start.point != end.point {
                motionMoments += [start.at,(start.at+end.at)/2,end.at]
            }
        }
        // Support stills share the derived paths used by Canvas and prepared SpriteKit actors.
        motionMoments += FieldBackupRoutes.make(play).values.flatMap {$0.nodes.map(\.at)}
        // Saved event times remain exact; nearby derived motion samples must not replace them.
        var result=Array(Set(moments.filter(\.isFinite).map {min(play.duration,max(0,$0))})).sorted()
        for time in motionMoments.filter(\.isFinite).map({min(play.duration,max(0,$0))}).sorted() {
            if !result.contains(where:{abs($0-time)<=0.000001}) {result.append(time)}
        }
        return result.sorted()
    }
    static func retired(_ runner:DetailedRunner,finished:Bool) -> Bool {
        finished && runner.out
    }
    static func phase(_ play:MatchDetailedPlay,time:Double,finished:Bool) -> String {
        if finished {return play.summary}
        if let text=reviewedPhase(play,time:time) {return text}
        if let event = play.runningEvent {
            if time < play.pickupAt { return "투구 · 주자 출발" }
            if let turn = event.turnAt, time >= turn { return time < play.ballAt ? "협살 · 방향 전환 · 1루 재송구" : "협살 · 귀루와 태그 경합" }
            return time < play.releaseAt ? "공 확보 · 송구 준비" : time < play.ballAt ? "송구 · 주자 이동" : "포구 · 베이스 터치와 태그 확인"
        }
        if let event = play.pitchEvent {
            if event.kind == .hitByPitch { return "사구 · 볼 데드 · 보장 진루 중" }
            if time < play.pickupAt { return "포구 실패 · 공 회수 · 주자 이동 중" }
            if event.kind == .uncaughtThird { return time < play.releaseAt ? "포수 회수 · 1루 송구 준비" : "1루 송구 · 타자 주자 경합" }
            return "공 회수 · 주자 진루 확인 중"
        }
        if let error=play.misplay,time>=error.at && time<error.recoveredAt {
            if time<error.scatteredAt {return error.kind == .fielding ? "포구 놓침 · 공 이탈":"빗나간 송구 · 수신 시도"}
            if time<(FieldMisplayAnimation.recoveryStart(play) ?? error.recoveredAt) {return "벗어난 공 추격 · 주자 이동 중"}
            return "몸을 낮춰 회수 · 주자 이동 중"
        }
        if time < play.flight {
            if let ball=play.battedBall {return "\(ball.kind.label) · 타구 \(Int(ball.kmh.rounded())) km/h / 야수 추격"}
            return play.fly == nil ? "타격 · 땅볼 이동 / 야수 추격":"타격 · 공중 타구 / 야수 추격"
        }
        if time < play.pickupAt {return "타구 도착 · 야수 포구 준비"}
        if let relay=play.relay,time>=play.releaseAt {
            if time < relay.receiveAt {return "외야 송구 · 중계 야수 수신 대기"}
            if time < relay.releaseAt {
                let motion=FieldSpriteAnimation.motion(play,index:relay.fielder,time:time)
                if motion.stage == .windup {return "중계 전환 · 발 디딤/송구 준비"}
                return motion.stage == .gather && motion.progress>=0.5 ? "중계 전환 · 공 빼기":"중계 포구 · 공 확보"
            }
        }
        if let second=play.secondThrow,time>=play.controlAt && time<second.releaseAt {return "베이스 포구 · 1루 재송구 준비"}
        if play.fly?.caught == true && play.targetRunner == nil && play.misplay == nil {return "포구 · 플레이 확인 중"}
        if time < play.releaseAt {return "포구 · 송구 자세 전환"}
        return "송구 · 주자와 베이스 경합"
    }
    static func lift(_ play:MatchDetailedPlay,time:Double,height:Double) -> Double {
        if let error=FieldMisplayAnimation.lift(play,time:time,height:height) {return error}
        if time < play.flight {
            if let ball=play.battedBall {
                guard ball.kind == .fly, play.review?.ruling?.kind != .foul else {
                    return min(height*0.28,ball.height(at:time)*height*0.009)
                }
                let metres = ball.height(at:time)
                let lift = metres * 0.009
                // Keep low heights and contact boundaries intact. Ease above the knee so a
                // high fly still has a moving apex instead of riding a fixed screen ceiling.
                let knee = 0.14, headroom = 0.28 - knee
                guard lift > knee else { return metres * height * 0.009 }
                let excess = lift - knee
                return height * (knee + headroom * excess / hypot(headroom, excess))
            }
            let t=max(0,min(1,time/max(0.001,play.flight)))
            return play.fly == nil ? abs(sin(t * .pi * 4))*3:sin(t * .pi)*height*0.19
        }
        if play.carryingAfterRundownCatch(at: time) { return 0 }
        for (a,b) in zip(play.ball,play.ball.dropFirst()) where time>=a.at && time<b.at && a.at>=play.releaseAt && a.point != b.point {
            return sin(.pi*(time-a.at)/max(0.001,b.at-a.at))*height*0.035
        }
        return 0
    }
    static func opponentKit(_ own:Int) -> Int {
        [0x294c77,0xf0ead9,0x9a3e39].max {a,b in
            func distance(_ color:Int) -> Int {
                [0,8,16].reduce(0) {sum,shift in let d=((color>>shift)&255)-((own>>shift)&255);return sum+d*d}
            }
            return distance(a)<distance(b)
        }!
    }

}

/// Supporting movement is derived for display. Saved pursuit, contact and throws keep their own paths.
enum FieldBackupRoutes {
    struct Route {
        let nodes: [FieldNode]
        let focus: FieldPoint
        let coversBag: Bool
        private static let strideRate = 17.0 / 5.8

        /// Use the same route in both renderers. A vacated bag needs an open glove;
        /// a trailing teammate brakes later and stays low behind the play.
        func support(_ motion: inout FieldSpriteMotion, at time: Double) {
            guard let start = nodes.first, let end = nodes.last else { return }
            if motion.stage == .run {
                let length = start.point.distance(to: end.point)
                let braking = coversBag ? 2.5 : 1.8
                let remaining = length - motion.gait / Self.strideRate
                guard length >= braking, remaining < braking else { return }
                // Frames 3 and 9 of the twelve-frame cycle have the feet under the hips.
                // Ease into the preceding support step, never reverse or move the route.
                let cycles = length * Self.strideRate / .pi
                let support = 3.5 / 6
                let target = floor(cycles - support) + support
                let p = min(1, 1 - remaining / braking)
                motion.gait += (target - cycles) * .pi * p * p * (3 - 2 * p)
            } else if motion.stage == .ready {
                let elapsed = time - end.at
                let delay = coversBag ? 0.0 : 0.07
                let duration = coversBag ? 0.46 : 0.34
                guard elapsed >= 0, elapsed < delay + duration else { return }
                let phase = max(0, elapsed - delay) / duration
                motion.bracing = false
                motion.supportLift = 1.0 / 3 + (coversBag ? 0.54 : -0.32) * sin(.pi * phase)
            }
        }

        func motion(at time: Double, reduced: Bool = false) -> FieldSpriteMotion {
            var motion = FieldSpriteAnimation.travel(nodes, time: time)
            guard let first = nodes.first, let last = nodes.last else { return motion }
            guard nodes.count >= 2 else { return motion }
            let start = nodes[1].at
            let travel = FieldFacing.direction(dx: last.point.x - first.point.x, dy: last.point.y - first.point.y)
            let point = FieldNode.sample(nodes, at: time)
            let watch = FieldFacing.direction(dx: focus.x - point.x, dy: focus.y - point.y)
            // Pass behind the corner infielder, easing back onto the recorded bag approach.
            // Keep the sampled feet, glove and ball anchors unchanged for both renderers.
            if coversBag, time > start, time < last.at,
               first.point.towards(last.point, fraction: 0.5).distance(to: focus) < 6 {
                let length = first.point.distance(to: last.point)
                let fraction = first.point.distance(to: point) / max(1, length)
                let arch = 4 * fraction * (1 - fraction)
                motion.waitingOffset.y = -38 * arch * arch * (3 - 2 * arch)
            }
            // Read the ball, break toward the cover lane, then face the play before stopping.
            motion.facing = watch
            guard !reduced else {
                if motion.stage == .run { motion.facing = travel }
                return motion
            }
            if time < start {
                motion.facing = .turn(from: watch, to: travel, fraction: (time - start + 0.18) / 0.18)
                motion.bracing = time >= start - 0.14
            } else if time < last.at {
                let brake = min(0.42, (last.at - start) * 0.42)
                motion.facing = .turn(from: travel, to: watch, fraction: 1 - (last.at - time) / brake)
                // Stagger the footfalls of the two backing fielders. Distance already eases at each end.
                motion.gait = first.point.distance(to: point) * Self.strideRate
            } else {
                motion.bracing = time < last.at + 0.22
            }
            return motion
        }
    }

    static func make(_ play: MatchDetailedPlay) -> [Int: Route] {
        var assigned: Set<Int> = [play.fielder]
        if play.ballAt > play.flight { assigned.insert(play.receiver) }
        if let relay = play.relay { assigned.insert(relay.fielder) }
        if let second = play.secondThrow { assigned.insert(second.receiver) }
        if let error = play.misplay {
            assigned.formUnion([error.fielder,error.recoverer])
            if let reception=FieldMisplayAnimation.missedReception(play) {assigned.insert(reception.fielder)}
        }

        func idleStart(_ index: Int) -> FieldPoint? {
            guard play.fielders.indices.contains(index), !assigned.contains(index),
                  let first = play.fielders[index].first else { return nil }
            let nodes = play.fielders[index]
            if nodes.allSatisfy({ $0.point == first.point }) { return first.point }
            // Some saved grounders give all uninvolved fielders the same small shift toward the ball.
            let shift=first.point.towards(play.landing,fraction:0.12)
            if nodes.allSatisfy({$0.point == first.point || $0.point == shift}) {return first.point}
            return nil
        }

        var routes: [Int: Route] = [:]
        func add(_ index: Int, toward goal: FieldPoint, focus: FieldPoint, reaction: Double, deadline: Double,
                 coversBag: Bool = false) {
            guard let start = idleStart(index), routes[index] == nil else { return }
            let distance = start.distance(to: goal)
            let duration = min(distance / 5.8 + 0.20, deadline - reaction)
            let travel = (duration - 0.20) * 5.8
            guard distance >= 1, travel >= 1 else { return }
            let end = start.towards(goal, fraction: travel / distance)
            routes[index] = Route(nodes: [
                FieldNode(at: 0, point: start),
                FieldNode(at: reaction, point: start),
                FieldNode(at: reaction + duration * 0.18, point: start.towards(end, fraction: 0.11)),
                FieldNode(at: reaction + duration * 0.83, point: start.towards(end, fraction: 0.91)),
                FieldNode(at: reaction + duration, point: end)
            ], focus: focus, coversBag: coversBag)
        }

        if let error = play.misplay {
            let loose=error.loosePoint
            let candidates=[6,7,8].compactMap {index in idleStart(index).map {(index,$0)}}.sorted {
                $0.1.distance(to:loose)<$1.1.distance(to:loose)
            }
            for (order,candidate) in candidates.prefix(2).enumerated() {
                let (index,start)=candidate
                let distance=start.distance(to:loose)
                guard distance>8 else {continue}
                let goal=start.towards(loose,fraction:max(0,(distance-(order == 0 ? 8:13))/distance))
                add(index,toward:goal,focus:loose,reaction:error.scatteredAt+0.18+Double(order)*0.18,
                    deadline:min(play.duration,error.recoveredAt+0.15))
            }
        } else if let fly = play.fly {
            let landing = play.landing
            let deadline = fly.caught ? play.flight : min(play.pickupAt, play.flight + 0.45)
            let preferred = landing.x < -8 ? 6 : landing.x > 8 ? 8 : 7
            // A nearby outfielder takes the far side of the drop; the original fielder owns the catch.
            let outfield = [6, 7, 8].compactMap { index in idleStart(index).map { (index, $0) } }
            let backup = outfield.first { $0.0 == preferred } ?? outfield.min {
                $0.1.distance(to: landing) < $1.1.distance(to: landing)
            }
            if let (index, start) = backup {
                let side = start.x < landing.x ? -1.0 : 1.0
                let goal = FieldPoint(x: landing.x + 8 * side, y: min(96, landing.y + 8))
                add(index, toward: goal, focus: landing, reaction: 0.28, deadline: deadline)
                if play.fielder < 6, index != 7, routes[index] != nil, let center = idleStart(7) {
                    let gap = center.towards(start, fraction: 0.4)
                    add(7, toward: gap, focus: landing, reaction: 0.48, deadline: deadline)
                }
            }

            if play.fielder >= 6,landing.y>=60 {
                for index in [6,7,8] where routes[index] == nil {
                    if let start=idleStart(index) {
                        add(index,toward:start.towards(landing,fraction:0.4),focus:landing,
                            reaction:0.48,deadline:deadline)
                    }
                }
            }

            if (play.outsBefore ?? 0) < 2 {
                if play.fielder == 4, play.runners.contains(where: { $0.from == 2 || $0.from == 3 }) {
                    let bag = DetailedFieldRules.bases[3]
                    add(5, toward: FieldPoint(x: bag.x + 1.5, y: bag.y + 1), focus: landing,
                        reaction: 0.44, deadline: play.flight, coversBag: true)
                } else if play.fielder == 2, play.runners.contains(where: { $0.from == 1 }) {
                    let bag = DetailedFieldRules.bases[1]
                    add(3, toward: FieldPoint(x: bag.x - 1.5, y: bag.y + 1), focus: landing,
                        reaction: 0.44, deadline: play.flight, coversBag: true)
                }
            }
        }
        if play.ballAt > play.flight {
            func backUpThrow(to base: Int, by arrival: Double) {
                if base == 4 {
                    let home=DetailedFieldRules.bases[4]
                    // Stay behind the catcher in foul territory, inside the dugout rails.
                    let side = play.landing.x < 0 ? 3.8 : -3.8
                    add(0,toward:FieldPoint(x:side,y:home.y-3.6),focus:home,
                        reaction:0.42,deadline:min(play.duration,arrival+0.12))
                    return
                }
                let outfielder: Int
                let offsetX: Double
                switch base {
                case 1: (outfielder, offsetX) = (8, 6)
                case 2: (outfielder, offsetX) = (7, 0)
                case 3: (outfielder, offsetX) = (6, -6)
                default: return
                }
                let bag = DetailedFieldRules.bases[base]
                add(outfielder, toward: FieldPoint(x: bag.x + offsetX, y: bag.y + 8), focus: bag,
                    reaction: 0.42, deadline: min(play.duration, arrival + 0.12))
            }
            // Only an unassigned pitcher can trail a first baseman playing off the bag.
            if play.fielder == 2, play.targetBase == 1, play.misplay == nil,
               play.fly == nil, play.special == nil, play.pitchEvent == nil, play.runningEvent == nil {
                let bag = DetailedFieldRules.bases[1]
                add(0, toward: FieldPoint(x: bag.x - 3, y: bag.y - 1.5), focus: bag,
                    reaction: 0.32, deadline: play.ballAt)
            }
            backUpThrow(to: play.targetBase, by: play.ballAt)
            if let second = play.secondThrow { backUpThrow(to: 1, by: second.ballAt) }
        }
        return routes
    }
}

enum FieldFacing: Int,CaseIterable,Equatable {
    case north,northEast,east,southEast,south,southWest,west,northWest
    var back:Bool {[.north,.northEast,.northWest].contains(self)}
    var side:Bool {self == .east || self == .west}
    var diagonal:Bool {[.northEast,.southEast,.southWest,.northWest].contains(self)}
    var horizontal:Double {[.northWest,.west,.southWest].contains(self) ? -1:1}
    var vector:CGPoint {
        switch self {
        case .north:CGPoint(x:0,y:-1)
        case .northEast:CGPoint(x:0.707,y:-0.707)
        case .east:CGPoint(x:1,y:0)
        case .southEast:CGPoint(x:0.707,y:0.707)
        case .south:CGPoint(x:0,y:1)
        case .southWest:CGPoint(x:-0.707,y:0.707)
        case .west:CGPoint(x:-1,y:0)
        case .northWest:CGPoint(x:-0.707,y:-0.707)
        }
    }
    static func turn(from:Self,to:Self,fraction:Double) -> Self {
        var delta=to.rawValue-from.rawValue
        if delta>4 {delta-=8};if delta < -4 {delta+=8}
        let step=Int((Double(delta)*max(0,min(1,fraction))).rounded())
        return Self(rawValue:(from.rawValue+step+8)%8) ?? to
    }
    static func direction(dx:Double,dy:Double) -> Self {
        if abs(dx)+abs(dy)<0.000001 {return .south}
        if abs(dx)<abs(dy)*0.414 {return dy>0 ? .north:.south}
        if abs(dy)<abs(dx)*0.414 {return dx>0 ? .east:.west}
        if dx>0 {return dy>0 ? .northEast:.southEast}
        return dy>0 ? .northWest:.southWest
    }
}

enum FieldRunnerPose: Equatable {case stride,accelerate,turn,decelerate,slide,tagUp,settled}
enum FieldBaseReceive: Equatable {case none,force,tag}
enum FieldReceivePose: Equatable {case reach,secure,tag,recover}
// The cleat stays at the saved bag. These side views share a pivot from the
// reception through the tag, including a catch from across the body.
enum FieldBagPose: String {
    case bagPlant, bagReach, bagSecure, bagOpen, bagCatch, bagPull
    case bagTurn, bagSweep, bagTag, bagStand, bagSet

    static func atBag(_ play: MatchDetailedPlay, base: Int, runner: DetailedRunner,
                      ball: Double, control: Double, force: Bool, time: Double) -> Self? {
        guard (1...3).contains(base), runner.destination == base,
              time >= min(runner.arrival, ball) - 0.50,
              play.misplay == nil, play.pitchEvent == nil, play.runningEvent == nil,
              play.special == nil, play.appeal == nil else { return nil }
        let bag = DetailedFieldRules.bases[base]
        guard runner.nodes.last?.point == bag,
              runner.nodes.last(where: { $0.point != bag })?.point == DetailedFieldRules.bases[base - 1] else { return nil }
        let incoming = FieldNode.sample(play.ball, at: max(0, ball - 0.12))
        let across = incoming.x < bag.x
        if time < ball - 0.28 { return across ? .bagOpen : .bagPlant }
        if time < ball { return across ? .bagCatch : .bagReach }
        if force {
            // Stay on the force, then tuck the glove and stand without a swipe.
            if time < control + 0.13 { return across ? .bagPull : .bagSecure }
            if across && time < control + 0.22 { return .bagTurn }
            return time < control + 0.32 ? .bagStand : .bagSet
        }
        // Hold the catch first. A late tag must not anticipate the saved control time.
        if time < min(control, ball + 0.06) { return across ? .bagPull : .bagSecure }
        if time < control {
            if across && time < ball + 0.11 { return .bagTurn }
            return .bagSweep
        }
        if time < control + 0.12 { return .bagTag }
        if time < control + 0.15 { return .bagSweep }
        if time < control + 0.195 { return .bagSecure }
        return time < control + 0.35 ? .bagStand : .bagSet
    }
}

// Plant the catcher's foot on the plate. A runner may be retired short of it,
// or arrive after the mitt is down. Keep both instants from the saved play.
enum FieldPlatePose: String {
    case plateSquare, platePlant, plateReach, plateSecure, plateTurn, plateSweep
    case plateTag, plateHold, plateLift, plateGuard, plateShow, plateForce

    static func atHome(_ play: MatchDetailedPlay, runner: DetailedRunner, time: Double) -> Self? {
        guard runner.destination == 4,
              play.misplay == nil, play.pitchEvent == nil, play.runningEvent == nil,
              play.special == nil, play.appeal == nil,
              time >= min(play.ballAt, runner.arrival) - (play.force ? 0.72 : 0.55),
              runner.nodes.contains(where: { $0.point == DetailedFieldRules.bases[3] }),
              FieldNode.sample(play.fielders[1], at: time) == DetailedFieldRules.bases[4] else { return nil }
        let ball = play.ballAt, control = play.controlAt
        // On a force the catcher can set the back foot while the throw is still coming in.
        if time < ball - (play.force ? 0.44 : 0.32) { return .plateSquare }
        if time < ball - (play.force ? 0.21 : 0.15) { return .platePlant }
        if time < ball { return .plateReach }
        if time < ball + 0.05 { return .plateSecure }
        // A force needs only the catch. Don't sweep an empty plate on a late relay.
        if play.force || (!runner.out && control >= runner.arrival + homeExit) { return .plateForce }
        if time < control {
            if time < ball + 0.10 { return .plateTurn }
            return time < control - 0.05 ? .plateSweep : .plateTag
        }
        let tag = runner.out ? max(control, runner.retiredAt ?? play.outAt) : control
        if time < tag + 0.09 { return .plateHold }
        if time < tag + 0.17 { return .plateLift }
        return time < tag + 0.26 ? .plateGuard : .plateShow
    }

    static let homeExit = 0.36
}

enum FieldErrorPose: Equatable {case none,spill,reach,scoop,secured}

enum FieldSpriteStage: Equatable {case ready,run,catchBall,gather,windup,release,followThrough}
struct FieldRunnerStride {
    static let distancePerStep = 2.1
    let distance:Double
    let weight:Double
    var angle:Double {distance/Self.distancePerStep * .pi}

    // The stride atlas plants at 2/8 on the north and side views, 0/6 facing home.
    // Ease the nearer one onto the bag without changing distance or restarting the stride.
    func turnAngle(at bag: Double, facing: FieldFacing) -> Double {
        let steps = bag / Self.distancePerStep
        let phase = facing == .south ? 0.0 : 1.0 / 3
        let support = (steps - phase).rounded() + phase
        let p = max(0, 1 - abs(distance - bag) / Self.distancePerStep)
        return angle + (support - steps) * .pi * p * p * (3 - 2 * p)
    }
}
// Transfer art stays on the saved catch-to-release clock, including a short pivot at second.
enum FieldThrowTransfer {
    case ground, air, cutoff, pivot

    func gather(_ progress: Double) -> String {
        switch self {
        case .ground: return progress < 0.45 ? "groundLift" : "transferSecure"
        case .air: return "gather"
        case .pivot where progress < 0.28: return "pivotTuck"
        case .pivot, .cutoff: return progress < 0.5 ? "transferSecure" : "transferExtract"
        }
    }

    func turnProgress(_ progress: Double) -> Double {
        // Receive facing the incoming throw. Turn over the planted foot as the glove comes in.
        let tuck: Double
        switch self {
        case .pivot: tuck = 0.28
        case .cutoff: tuck = 0.16
        case .air, .ground: return progress
        }
        let p = max(0, (progress - tuck) / (1 - tuck))
        return p * p * (3 - 2 * p)
    }

    func windup(_ progress: Double, facing: FieldFacing) -> String {
        if progress < 0.125, self == .ground || self == .air { return "transferExtract" }
        if progress < 0.25 {
            return facing == .northEast || facing == .northWest ? "turnPlant" : "transferPlant"
        }
        if progress < 0.375 { return "windup" }
        if progress < 0.5 { return "armLift" }
        if progress < 0.625 { return "armTop" }
        if progress < 0.75 { return "armDrive" }
        if progress < 0.875 { return "armSnap" }
        return "release"
    }
}

/// The middle infielder moves under the incoming throw, transfers weight and finishes the second throw.
/// Only the drawing changes. The existing receive, hand switch and release still own contact.
enum FieldTransferFootwork: Equatable {
    case load(Double), step, finish(Double)

    var drawing: (DefenderDrawing, Double)? {
        switch self {
        case .load(let phase): return (.lift, phase)
        case .step: return nil
        case .finish(let phase): return (.finish, phase)
        }
    }

    static func pose(_ play: MatchDetailedPlay, index: Int, time: Double,
                     motion: FieldSpriteMotion) -> Self? {
        guard (play.secondThrow != nil && index == play.receiver) || play.relay?.fielder == index,
              play.battedBall != nil, play.misplay == nil, play.special == nil, play.appeal == nil,
              play.runningEvent == nil, play.pitchEvent == nil, motion.exchange == nil else { return nil }
        if motion.awaitingTransfer {
            // Lift the glove from ready height. Leave the last 90 ms to the original reach.
            let receive = play.relay?.receiveAt ?? play.ballAt
            let lead = min(0.54, receive - play.releaseAt) * 0.45
            let remaining = receive - time
            guard lead > 0.15, remaining > 0.09 else { return nil }
            let phase = max(0, (lead - remaining) / (lead - 0.09))
            return .load(0.33 + 0.67 * phase)
        }
        if motion.throwTransfer == .pivot || motion.throwTransfer == .cutoff {
            return .step
        }
        if motion.stage == .followThrough, motion.willThrow {
            return .finish(motion.progress)
        }
        return nil
    }
}

struct FieldSpriteMotion {
    var facing:FieldFacing
    var stage:FieldSpriteStage
    var progress:Double = 0
    var gait:Double = 0
    var airCatch=false
    var willThrow=false
    var chestCatch=false
    var runnerPose:FieldRunnerPose = .stride
    var baseReceive:FieldBaseReceive = .none
    var arrivalProgress:Double = 0
    var receivePose:FieldReceivePose = .reach
    var bagPose: FieldBagPose?
    var platePose: FieldPlatePose?
    var usesFirstBaseLane = false
    var tagLane = CGPoint.zero
    var waitingOffset = CGPoint.zero

    static func waitingOffset(for index: Int) -> CGPoint {
        switch index {
        case 2, 4: CGPoint(x: index == 2 ? 26 : -26, y: -23)
        case 3, 5: CGPoint(x: 0, y: -44)
        default: .zero
        }
    }
    var plateApproach = 0.0
    var plateToeReach = 0.0
    var homeOpacity = 1.0

    func opacity(retired: Bool) -> Double {
        homeOpacity * (retired ? 0.38 : 1)
    }

    // Compress about the planted foot in both renderers, never move the saved base.
    var runnerCompression = 0.0
    var breakFrame: Int?
    var exchange: FieldExchange?
    var slideFrame: Int?
    var plantedAfterSlide = false
    var reducedArrival=false
    var errorPose:FieldErrorPose = .none
    var bracing = false
    var supportLift: Double?
    var awaitingTransfer = false
    var relayTransfer=false
    var throwTransfer: FieldThrowTransfer?
    var runnerStride:FieldRunnerStride? = nil
    var hitRun: HitRunFrame?
    var defenderStride = false
    var groundDrawing: (DefenderDrawing, Double)?
    var defense: FieldingMotion?
    var battery: BatteryTransition?
    var readiness: FielderReadiness?
    var pursuit: FielderPursuit?
    var transferFootwork: FieldTransferFootwork?
    var plantedThrow = false
    var ballInThrowingHand:Bool {
        if let defense { return defense.throwing }
        return [.windup,.release].contains(stage) || ((relayTransfer || throwTransfer == .pivot) && stage == .gather && progress>=0.5)
    }

    var bodyOffset:CGPoint {
        // These frames already articulate knees/hips and anchor the contact cleat to the bag.
        if let pursuit, pursuit.planted || !facing.back { return .zero }
        if case .bag(let pose, returning: true) = exchange {
            // Keep the mitt over the lead cleat, with the hips on the infield side.
            let reach = pose == .bagSweep || pose == .bagTag
            return CGPoint(x: reach ? 2.6 : 1.3, y: 0)
        }
        if exchange != nil || breakFrame != nil { return .zero }
        if awaitingTransfer || battery != nil || defense != nil || readiness != nil || runnerPose == .slide || bagPose != nil || platePose != nil || baseReceive != .none || errorPose != .none || relayTransfer || throwTransfer != nil {return .zero}
        if let stride=runnerStride {
            let lift=0.38*pow(sin(stride.angle),2)*stride.weight
            let lean=runnerPose == .accelerate ? 0.85 : runnerPose == .decelerate ? -0.40 : 0.40
            return CGPoint(x:lean*facing.vector.x*stride.weight,y:-lift)
        }
        let lean=stage == .followThrough ? facing.vector.x*sin(progress * .pi)*2:stage == .run ? facing.vector.x*1.2:0
        let bob=stage == .run ? -abs(cos(gait))*1.4:stage == .catchBall && !airCatch && !chestCatch ? sin(progress * .pi/2)*3:stage == .gather && !airCatch && !chestCatch ? (1-progress)*3:0
        let drive=runnerPose == .accelerate ? 2*(1-arrivalProgress):runnerPose == .decelerate ? -1.5:0
        return CGPoint(x:lean+facing.vector.x*drive,y:bob)
    }
    func throwingHand(left:Bool) -> CGPoint {
        let side=(left ? -1.0:1)*(facing.back ? 1:-1)
        let rest=CGPoint(x:side*6,y:-12)
        let direction=facing.vector,extended=CGPoint(x:direction.x*11,y:-17+direction.y*4)
        func blend(_ a:CGPoint,_ b:CGPoint,_ t:Double) -> CGPoint {CGPoint(x:a.x+(b.x-a.x)*t,y:a.y+(b.y-a.y)*t)}
        switch stage {
        case .run:return CGPoint(x:side*6+sin(gait)*2,y:-12+cos(gait)*3)
        case .gather:return willThrow ? blend(rest,CGPoint(x:0,y:-15),progress):rest
        case .windup:
            let cocked=CGPoint(x:-direction.x*7+side*2,y:-26)
            return progress<0.55 ? blend(CGPoint(x:0,y:-15),cocked,progress/0.55):blend(cocked,extended,(progress-0.55)/0.45)
        case .release:return extended
        case .followThrough:
            let crossed=CGPoint(x:-direction.x*4,y:-8)
            return progress<0.65 ? blend(extended,crossed,progress/0.65):blend(crossed,rest,(progress-0.65)/0.35)
        default:return rest
        }
    }
    func glove(left:Bool) -> CGPoint {
        let side=(left ? 1.0:-1)*(facing.back ? 1:-1)
        let rest=CGPoint(x:side*7,y:-12)
        let caught=CGPoint(x:airCatch ? side*4:side*7,y:airCatch ? -27:-7)
        switch stage {
        case .catchBall:
            let reach=sin(min(1,progress)*Double.pi/2)
            return CGPoint(x:rest.x+(caught.x-rest.x)*reach,y:rest.y+(caught.y-rest.y)*reach)
        case .gather:
            if willThrow {return CGPoint(x:caught.x*(1-progress),y:caught.y+(-15-caught.y)*progress)}
            if progress<0.5 {return CGPoint(x:caught.x*(1-progress*2),y:caught.y+(-15-caught.y)*progress*2)}
            return CGPoint(x:rest.x*(progress-0.5)*2,y:-15+(rest.y+15)*(progress-0.5)*2)
        case .windup,.release:return CGPoint(x:side*3,y:-15)
        case .followThrough:return CGPoint(x:side*3+(rest.x-side*3)*progress,y:-15+(rest.y+15)*progress)
        case .run:return CGPoint(x:side*7-sin(gait)*2,y:-12-cos(gait)*3)
        default:return rest
        }
    }
}

enum FieldSpriteAnimation {
    struct ThrowEvent {
        let fielder:Int
        let caughtAt:Double
        let releaseAt:Double
        let receivedAt:Double
        let receiver:Int
    }
    static func throwsIn(_ play:MatchDetailedPlay) -> [ThrowEvent] {
        if let pitch = play.pitchEvent {
            guard pitch.kind == .uncaughtThird, play.targetRunner == 0, play.ballAt > play.releaseAt,
                  play.releaseAt > play.pickupAt, play.ball.last?.point == DetailedFieldRules.bases[1] else { return [] }
        }
        if let running = play.runningEvent {
            if let turn = running.turnAt {
                let next = play.ball.first { $0.at > turn && $0.point == DetailedFieldRules.bases[2] }?.at ?? turn
                return [.init(fielder: 1, caughtAt: play.pickupAt, releaseAt: play.releaseAt, receivedAt: turn, receiver: 3),
                        .init(fielder: 3, caughtAt: turn, releaseAt: next, receivedAt: play.ballAt, receiver: 2)]
            }
            return [.init(fielder: play.fielder, caughtAt: play.pickupAt, releaseAt: play.releaseAt,
                          receivedAt: play.ballAt, receiver: play.receiver)]
        }
        if let error=play.misplay {
            return [.init(fielder:error.recoverer,caughtAt:error.recoveredAt,releaseAt:play.releaseAt,receivedAt:play.ballAt,receiver:play.receiver)]
        }
        var events:[ThrowEvent]=[]
        if play.releaseAt>play.pickupAt {
            events.append(.init(fielder:play.fielder,caughtAt:play.pickupAt,releaseAt:play.releaseAt,
                receivedAt:play.relay?.receiveAt ?? play.ballAt,receiver:play.relay?.fielder ?? play.receiver))
        }
        if let relay=play.relay {events.append(.init(fielder:relay.fielder,caughtAt:relay.receiveAt,releaseAt:relay.releaseAt,receivedAt:play.ballAt,receiver:play.receiver))}
        if let second=play.secondThrow {events.append(.init(fielder:play.receiver,caughtAt:play.ballAt,releaseAt:second.releaseAt,receivedAt:second.ballAt,receiver:second.receiver))}
        return events
    }
    // Only off-ball defenders use this turn. Keep the planted feet and the
    // glove of the actual receiver on their original animation tracks.
    static func followThrow(_ motion: inout FieldSpriteMotion, from stop: FieldNode, at time: Double,
                            play: MatchDetailedPlay, throwsInPlay: [ThrowEvent]) {
        guard time > stop.at else { return }
        for pass in throwsInPlay {
            guard stop.at < pass.receivedAt else { continue }
            let start = max(stop.at, pass.releaseAt)
            guard time > start else { break }
            let target = FieldNode.sample(play.ball, at: pass.receivedAt)
            let heading = FieldFacing.direction(dx: target.x - stop.point.x, dy: target.y - stop.point.y)
            let age = time - start
            let duration = min(0.42, max(0.20, pass.receivedAt - start))
            motion.facing = .turn(from: motion.facing, to: heading, fraction: age / duration)
            if age < duration, motion.supportLift == nil {
                motion.supportLift = 1.0 / 3 - 0.30 * sin(.pi * age / duration)
            }
        }
    }

    static func travel(_ nodes:[FieldNode],time:Double) -> FieldSpriteMotion {
        var last:FieldFacing = .south
        for index in nodes.indices.dropFirst() {
            let a = nodes[index - 1], b = nodes[index]
            guard a.point != b.point else { continue }
            let direction=FieldFacing.direction(dx:b.point.x-a.point.x,dy:b.point.y-a.point.y)
            if time>=a.at && time<b.at {return .init(facing:direction,stage:.run,gait:time*17)}
            if time>=b.at {last=direction}
        }
        return .init(facing:last,stage:.ready)
    }
    struct RunnerSample {
        var point:FieldPoint
        var motion:FieldSpriteMotion
    }
    private typealias RunnerLeg = (FieldNode,FieldNode)
    private static func runnerLegs(_ nodes:[FieldNode]) -> [RunnerLeg] {
        Array(zip(nodes,nodes.dropFirst()).filter {$0.0.point != $0.1.point})
    }
    private static func heading(_ leg:RunnerLeg) -> FieldFacing {
        .direction(dx:leg.1.point.x-leg.0.point.x,dy:leg.1.point.y-leg.0.point.y)
    }
    static func lead(at base: Int) -> FieldSpriteMotion {
        let foot = DetailedFieldRules.bases[base], mound = DetailedFieldRules.positions[0]
        return .init(facing: .direction(dx: mound.x - foot.x, dy: mound.y - foot.y),
                     stage: .ready, runnerPose: .settled, runnerCompression: 0.08)
    }

    private static func runnerMotion(_ legs:[RunnerLeg],time:Double,point:FieldPoint,reduced:Bool,
                                     starting:Double?=nil) -> FieldSpriteMotion {
        var distance=0.0,last:FieldFacing = .south
        for (index,leg) in legs.enumerated() {
            let direction=heading(leg)
            if time>=leg.1.at {
                last=direction
                distance += leg.0.point.distance(to:leg.1.point)
                continue
            }
            if time<leg.0.at {break}

            var pose:FieldRunnerPose = .stride
            var facing=direction,weight=1.0
            let traveled = distance + leg.0.point.distance(to: point)
            var corner: (distance: Double, heading: FieldFacing)?
            // Anticipate and complete a contiguous corner without resetting which foot is next.
            for boundary in [index,index+1] where boundary>0 && boundary<legs.count {
                let incoming=legs[boundary-1],outgoing=legs[boundary]
                guard incoming.1.at == outgoing.0.at else {continue}
                let before=heading(incoming),after=heading(outgoing)
                let delta=abs(before.rawValue-after.rawValue)
                guard delta > 0 else { continue }
                let legTime = incoming.1.at - incoming.0.at
                guard legTime > 0 else { continue }
                let length = incoming.0.point.distance(to: incoming.1.point)
                if delta == 2 || delta == 6 {
                    let bag = distance + (index < boundary ? length : 0)
                    if abs(traveled - bag) < FieldRunnerStride.distancePerStep {
                        corner = (bag, .turn(from: before, to: after, fraction: 0.5))
                    }
                }
                let speed = length / legTime
                let radius = min(0.30, FieldRunnerStride.distancePerStep / speed,
                                 legTime / 3, (outgoing.1.at - outgoing.0.at) / 3)
                let relative=time-outgoing.0.at
                guard radius>0 && abs(relative)<radius else {continue}
                facing = .turn(from:before,to:after,fraction:(relative+radius)/(2*radius))
                pose = .turn
                let plant = 1 - abs(relative) / radius
                // Plant more firmly when the path doubles back in a rundown.
                weight = 1 - (delta == 4 ? 0.88 : 0.48) * plant * plant * (3 - 2 * plant)
                break
            }
            if let starting {
                pose = .accelerate
                weight = 0.55+0.45*starting
            }
            let stride = FieldRunnerStride(distance: traveled, weight: weight)
            let gait = corner.map { stride.turnAngle(at: $0.distance, facing: $0.heading) } ?? stride.angle
            return .init(facing:facing,stage:reduced ? .ready:.run,gait:reduced ? 0:gait,runnerPose:pose,
                         arrivalProgress:starting ?? 0,
                         runnerCompression: reduced ? 0 : (1 - weight) * 0.14,
                         runnerStride:reduced ? nil:stride)
        }
        return .init(facing:last,stage:.ready,runnerPose:.settled)
    }
    static func homeRunRunner(_ runner:DetailedRunner,time:Double,reduced:Bool) -> RunnerSample {
        let point=FieldNode.sample(runner.nodes,at:time)
        let legs = runnerLegs(runner.nodes)
        var motion = runnerMotion(legs, time: time, point: point, reduced: reduced || time < 0.45)
        if let first = legs.first, time < first.0.at {
            motion.facing = .north
        } else if !reduced, let stride = motion.runnerStride {
            // Ease out of the initial drive into a relaxed lap. Keep the same footfall phase.
            let ease = min(1, max(0, (time - 0.45) / 1.4))
            motion.runnerStride = .init(distance: stride.distance, weight: stride.weight * (1 - 0.30 * ease))
        }
        return .init(point: point, motion: motion)
    }
    private static func breakFrame(_ play: MatchDetailedPlay, runner: DetailedRunner,
                                   legs: [RunnerLeg], time: Double) -> Int? {
        guard runner.from > 0, let first = legs.first, play.special == nil, play.appeal == nil,
              play.pitchEvent == nil, play.misplay == nil, play.runningEvent?.walkOffAt == nil,
              play.battedBall != nil || (runner.from == 1 && play.runningEvent != nil) else { return nil }
        if play.runningEvent?.kind == .rundown, let turn = play.runningEvent?.turnAt,
           legs.count >= 2, time >= turn - 0.20, time < turn + 0.16, time < legs[1].1.at {
            // The legs supply heading and distance. Compress into the plant, then push back.
            return 6 + min(5, Int((time - turn + 0.20) / 0.06))
        }
        // The feet can coincide at a tag. Keep the runner on the approach side
        // of the contact cleat while the defender reaches across from the other side.
        if runner.from == play.targetRunner, !play.force, (1...3).contains(play.targetBase),
           runner.out || runner.destination == play.targetBase,
           play.secondThrow == nil, play.releaseAt > play.pickupAt {
            let plant = runner.out ? play.controlAt - 0.16 : runner.arrival + 0.24
            if let last = legs.last, time >= max(plant, last.0.at) {
                return 12 + min(5, Int((time - plant) / 0.032))
            }
        }
        let start = first.0.at
        let earliest = play.runningEvent?.kind == .pickoff ? play.releaseAt
            : (play.fly?.caught == true ? play.flight : 0)
        let load = max(earliest, start - 0.18)
        guard time >= load, time < first.1.at, time < start + 0.16 else { return nil }
        if time < start { return min(2, Int(3 * (time - load) / (start - load))) }
        return 3 + min(2, Int(3 * (time - start) / 0.16))
    }

    // Start each runner from the recorded bag. Those without a departure stay
    // planted while the lead runner loads for the break and the throw comes in.
    private static func readPlay(_ play: MatchDetailedPlay, runner: DetailedRunner, time: Double,
                                 first: RunnerLeg?, stance: inout FieldSpriteMotion) {
        guard play.runningEvent == nil, play.misplay == nil, play.special == nil,
              play.appeal == nil, play.pitchEvent == nil, play.review?.ruling == nil,
              (play.outsBefore ?? 2) < 2 else { return }
        // Read the catch over the planted foot. A held runner stays shallower
        // and never acquires a stride or a departure that was not recorded.
        if play.fly?.caught == true, play.targetRunner != nil, play.flight > 0,
           time < play.flight, time > play.flight - 0.50 {
            let load = sin(.pi * (play.flight - time) / min(play.flight, 0.50))
            stance.runnerCompression += (first == nil ? 0.04 : 0.08) * load * load
        }
        let bag = DetailedFieldRules.bases[runner.from]
        if let first {
            let start = max(play.fly?.caught == true ? play.flight : 0, first.0.at - 0.26)
            guard time >= start, start < first.0.at else { return }
            let p = (time - start) / (first.0.at - start)
            let point = FieldNode.sample(play.ball, at: start)
            let watch = FieldFacing.direction(dx: point.x - bag.x, dy: point.y - bag.y)
            stance.facing = .turn(from: watch, to: heading(first), fraction: p * p * (3 - 2 * p))
            stance.runnerCompression += 0.08 * sin(.pi * p)
        } else if runner.destination == runner.from, !runner.out,
                  play.targetRunner != nil, play.releaseAt > play.pickupAt, time >= play.pickupAt {
            let release: Double, arrival: Double
            if let relay = play.relay, time >= relay.receiveAt {
                release = relay.releaseAt
                arrival = play.ballAt
            } else {
                release = play.releaseAt
                arrival = play.relay?.receiveAt ?? play.ballAt
            }
            let from = FieldNode.sample(play.ball, at: release)
            let to = FieldNode.sample(play.ball, at: arrival)
            let p = min(1, max(0, (time - release) / max(0.01, arrival - release)))
            let watch = FieldFacing.direction(dx: from.x - bag.x, dy: from.y - bag.y)
            let receive = FieldFacing.direction(dx: to.x - bag.x, dy: to.y - bag.y)
            stance.facing = .turn(from: watch, to: receive, fraction: p)
            let load = min(1, (time - play.pickupAt) / 0.24)
            let ease = min(1, max(0, (time - play.ballAt) / 0.24))
            stance.runnerCompression += 0.09 * load * (1 - ease)
        }
    }

    static func runner(_ runner:DetailedRunner,play:MatchDetailedPlay,time:Double,reduced:Bool=false) -> RunnerSample {
        let legs=runnerLegs(runner.nodes),awarded=play.pitchEvent?.kind == .hitByPitch
        var point=FieldNode.sample(runner.nodes,at:time)
        let waiting = legs.first.map { time < $0.0.at } ?? true
        let tagUp = play.fly?.caught == true && play.misplay == nil && runner.destination > runner.from
        let pickoff = play.runningEvent?.kind == .pickoff && runner.from == 1
        let step = reduced ? nil : breakFrame(play, runner: runner, legs: legs, time: time)
        if !awarded, runner.from > 0, waiting {
            if runner.from == 1, play.runningEvent != nil, let first = legs.first {
                // Stay low facing the mound until the throw. A steal pushes off
                // toward second on the first recorded leg, even in a rundown.
                var stance = lead(at: runner.from)
                let cue = pickoff ? play.releaseAt : max(0, first.0.at - 0.18)
                if !reduced, time > cue {
                    let turn = min(1, (time - cue) / max(0.001, first.0.at - cue))
                    stance.facing = .turn(from: stance.facing, to: heading(first), fraction: turn)
                    stance.runnerCompression += 0.04 * sin(turn * .pi)
                    if turn >= 0.33 { stance.breakFrame = step }
                }
                return .init(point: point, motion: stance)
            }
            let tracking = !reduced && (time < play.flight || !tagUp)
            let ball = tracking ? FieldNode.sample(play.ball, at: time) : play.landing
            var look = FieldFacing.direction(dx: ball.x - point.x, dy: ball.y - point.y)
            var bend = tagUp ? 0.10 : 0.04
            if tagUp, !reduced, let first = legs.first, time > play.flight {
                // Only wind up after the actual catch, during the recorded pause.
                let windup = (time - play.flight) / max(0.001, first.0.at - play.flight)
                look = .turn(from: look, to: heading(first), fraction: windup)
                bend += 0.04 * windup
            }
            var stance = FieldSpriteMotion(facing: look, stage: .ready,
                                           runnerPose: tagUp ? .tagUp : .settled, runnerCompression: bend)
            if !reduced {
                readPlay(play, runner: runner, time: time, first: legs.first, stance: &stance)
            }
            stance.breakFrame = step
            return .init(point: point, motion: stance)
        }
        var starting:Double?
        if !awarded,let first=legs.first,time>=first.0.at,time<min(first.0.at+0.32,first.1.at) {
            let elapsed=time-first.0.at,p=elapsed/min(0.32,first.1.at-first.0.at)
            starting=p
            if !reduced {
                // Keep the pre-existing 320ms visual ease; feet read the eased position too.
                point=FieldNode.sample(runner.nodes,at:first.0.at+elapsed-0.55*elapsed*pow(1-p,3))
            }
        }
        var result=RunnerSample(point:point,motion:runnerMotion(legs,time:time,point:point,reduced:reduced,starting:starting))
        guard !awarded else {return result}
        result.motion.breakFrame = step
        // A force can stop the batter short of the bag. Keep that endpoint and
        // leave tag plays, pickoffs and rounding first on their original paths.
        // A bobble can cancel the force attempt while the first baseman still holds the bag.
        let recovered = play.misplay?.kind == .fielding && play.misplay?.reachedOnError == true &&
            play.targetBase == 1 && play.receiver == 2 && !runner.out
        let force = play.misplay == nil &&
            ((play.targetBase == 1 && play.targetRunner == 0 && play.force) || play.secondThrow != nil)
        result.motion.usesFirstBaseLane = runner.from == 0 && runner.destination == 1 &&
            play.special == nil && play.appeal == nil && play.runningEvent == nil && play.pitchEvent == nil &&
            (force || recovered)
        // The batter can beat a throw to an extra base even when there
        // is no tag attempt. Keep his inside foot on the near corner.
        let extraBase = runner.from == 0 && !runner.out && (2...3).contains(runner.destination) &&
            runner.destination == play.targetBase && (play.battedBall != nil || play.hitBases == 3) &&
            (play.targetRunner == 0 || play.targetRunner == nil) && play.review?.ruling == nil
        if extraBase || (runner.from > 0 && runner.from == play.targetRunner), !play.force,
           (1...3).contains(play.targetBase), play.secondThrow == nil, play.releaseAt > play.pickupAt,
           play.special == nil, play.misplay == nil, play.pitchEvent == nil, play.appeal == nil,
           play.runningEvent?.walkOffAt == nil, let last = legs.last,
           last.1.point == DetailedFieldRules.bases[play.targetBase] {
            // Move only the painted runner. Come in on the outside shoulder, then
            // narrow the lane as the extended cleat reaches the edge of the bag.
            let sign = play.targetBase == 1 ? -1.0 : 1.0
            let remaining = max(0, last.1.at - time)
            let start = max(last.0.at, last.1.at - 1.25)
            let approach = min(1, max(0, time - start) / ((last.1.at - start) * 0.5))
            let weight = approach * approach * (3 - 2 * approach)
            let slide = min(1, remaining / 0.35)
            let stride = (play.targetBase == 2 ? 12.0 : play.targetBase == 3 ? 3.0 : 0) * slide * slide * (3 - 2 * slide)
            let reach: Double
            switch play.targetBase {
            case 2: reach = extraBase ? 7.6 : 5.6
            case 3: reach = extraBase ? 11.5 : 4.2
            default: reach = 3
            }
            result.motion.tagLane = CGPoint(x: sign * (reach + stride) * weight, y: 1.6 * weight)
        }
        let reachesBase=runner.destination>0 && runner.destination<DetailedFieldRules.bases.count && runner.nodes.last?.point == DetailedFieldRules.bases[runner.destination]
        if runner.destination == 4, let last = legs.last, last.0.point == DetailedFieldRules.bases[3],
           reachesBase || runner.out, play.special == nil, play.appeal == nil, play.runningEvent == nil {
            let contact = runner.out ? (runner.retiredAt ?? play.outAt) : runner.arrival
            let approach = min(0.8, contact - last.0.at)
            if approach > 0, time > contact - approach {
                let p = min(1, (time - (contact - approach)) / approach)
                result.motion.plateApproach = p * p * (3 - 2 * p)
            }
            // The tag comes from the first-base side. Show the slide in profile
            // so only the leading leg enters the mitt, including on a frozen replay.
            let slide = min(0.34, approach)
            if slide > 0, time >= contact - slide, play.receiver == 1, play.targetBase == 4,
               runner.from == play.targetRunner, play.secondThrow == nil, play.releaseAt > play.pickupAt,
               FieldPlatePose.atHome(play, runner: runner, time: play.controlAt) == .plateHold {
                let progress = min(1, max(0, 1 + (time - contact) / slide))
                result.motion.facing = .east
                result.motion.runnerPose = .slide
                result.motion.runnerStride = nil
                result.motion.runnerCompression = 0
                result.motion.breakFrame = nil
                result.motion.reducedArrival = reduced
                result.motion.arrivalProgress = progress
                result.motion.slideFrame = reduced ? 8 : Int(progress * 8)
                // Slide 8 is anchored at the toe. A retirement short of home
                // already leaves space between that anchor and the catcher.
                let shortfall = last.1.point.distance(to: DetailedFieldRules.bases[4])
                result.motion.plateToeReach = progress * (1.7 + min(4.8, shortfall * 3.2))
            }
            if time >= contact {
                let age = time - contact
                result.motion.homeOpacity = reduced ? (age < 0.24 ? 1 : 0)
                    : min(1, max(0, (FieldPlatePose.homeExit - age) / 0.18))
            }
        }
        guard reachesBase else {return result}
        let arrival=runner.arrival
        let returning = runner.from == 1 && runner.destination == 1 && !runner.out &&
            (pickoff || play.runningEvent?.kind == .rundown) && !legs.isEmpty
        let slides = [2,3].contains(runner.destination) || returning
        // A short dive back cannot start before the runner breaks for the bag.
        let approach = returning ? min(0.34, max(0, arrival - (legs.last?.0.at ?? arrival))) : 0.34
        // Keep the returner's lead cleat down through a late swipe. The slide clock
        // still records first contact, while the upper body rises after the tag.
        let holdReturn = returning && pickoff && !reduced && play.special == nil &&
            play.runningEvent?.walkOffAt == nil && time >= arrival + 0.035
        result.motion.plantedAfterSlide = slides && time >= arrival + 0.24
        if slides && time >= arrival - approach && time < arrival + 0.24 {
            result.motion.runnerCompression = 0
            result.motion.breakFrame = nil
            result.motion.runnerPose = .slide
            result.motion.runnerStride = nil
            result.motion.arrivalProgress=max(0,min(1,(time-arrival+approach)/(approach+0.24)))
            if reduced {
                result.motion.stage = .ready
                result.motion.reducedArrival = true
            } else {
                // Frame 8 plants the extended foot at the recorded arrival. A short
                // return compresses only the approach, never the rise off the bag.
                let phase = time < arrival ? 8 * (time - arrival + approach) / approach
                    : 8 + 7 * (time - arrival) / 0.24
                result.motion.slideFrame = min(14, max(0, Int(phase)))
            }
        } else if runner.from == 0 && runner.destination == 1 && !runner.out && time>=arrival {
            let window=max(0.001,min(0.4,play.duration-arrival))
            let p=max(0,min(1,(time-arrival)/window))
            result.motion.runnerPose = p<1 ? .decelerate:.settled
            result.motion.stage = p<1 && !reduced ? .run:.ready
            result.motion.arrivalProgress=p
            result.motion.reducedArrival=reduced
            if !reduced,let last=legs.last {
                result.motion.facing = .turn(from: heading(last), to: .west, fraction: max(0, 2 * p - 1))
                let length=last.0.point.distance(to:last.1.point)
                // First-base overrun is visual only; the next play still starts on its saved bag.
                let overshoot=1.8*(1-pow(1-p,3))
                if p<1 {
                    let distance=legs.reduce(overshoot) {$0+$1.0.point.distance(to:$1.1.point)}
                    let stride=FieldRunnerStride(distance:distance,weight:1-p)
                    result.motion.runnerStride=stride;result.motion.gait=stride.angle
                }
                // Let the last overrun step end on a planted drawing. The toe
                // still crosses first at exactly the recorded arrival time.
                if let stride = result.motion.runnerStride, play.battedBall != nil,
                   play.misplay == nil, play.runningEvent == nil, play.special == nil,
                   play.appeal == nil, play.pitchEvent == nil, play.review?.ruling == nil {
                    let plant = stride.turnAngle(at: stride.distance + 1.8 - overshoot, facing: .west)
                    result.motion.gait += (plant - stride.angle) * min(1, p * 3)
                    result.motion.runnerCompression = 0.085 * sin(.pi * p)
                }
                result.point=FieldPoint(x:result.point.x+(last.1.point.x-last.0.point.x)/length*overshoot,
                                       y:result.point.y+(last.1.point.y-last.0.point.y)/length*overshoot)
            }
        }
        // After the rise, absorb the last bit of weight over the planted foot.
        // Leave tag, retirement and shortened paths to their own poses.
        if result.motion.plantedAfterSlide, !reduced, !runner.out, runner.destination > runner.from,
           play.battedBall != nil, play.misplay == nil, play.runningEvent == nil, play.special == nil,
           play.appeal == nil, play.pitchEvent == nil, play.review?.ruling == nil,
           result.motion.breakFrame == nil, time < arrival + 0.40 {
            let settle = (time - arrival - 0.24) / 0.16
            result.motion.runnerCompression = 0.07 * pow(sin(.pi * settle), 2)
        }
        if holdReturn {
            let rise = max(arrival, play.controlAt) + 0.05
            result.motion.breakFrame = 18 + min(5, Int(max(0, time - rise) / 0.032))
        }
        return result
    }
    static func motion(_ play:MatchDetailedPlay,index:Int,time:Double, throwsInPlay: [ThrowEvent]? = nil) -> FieldSpriteMotion {
        if let error=FieldMisplayAnimation.motion(play,index:index,time:time) {return error}
        let events = throwsInPlay ?? throwsIn(play)
        if let pitch = play.pitchEvent {
            if pitch.kind == .hitByPitch || (index == play.receiver && events.isEmpty) {
                return travel(play.fielders[index], time: time)
            }
            if index == play.fielder && events.isEmpty && time >= play.pickupAt - 0.2 {
                let start = FieldNode.sample(play.fielders[index], at: 0)
                let facing = FieldFacing.direction(dx: play.landing.x - start.x, dy: play.landing.y - start.y)
                let t = time - play.pickupAt
                if t < 0.11 { return FieldSpriteMotion(facing: facing, stage: .catchBall, progress: (t + 0.2) / 0.31) }
                return FieldSpriteMotion(facing: .north, stage: .gather, progress: min(1, (t - 0.11) / 0.27))
            }
        }
        // A defender outside the ball exchange only follows the recorded route.
        if index != play.fielder && index != play.receiver && index != play.relay?.fielder
            && index != play.secondThrow?.receiver && !events.contains(where: { $0.fielder == index || $0.receiver == index }) {
            return travel(play.fielders[index], time: time)
        }
        var result = fieldingMotion(play, index: index, time: time, events: events)
        if index == play.fielder { result.defense = FieldingMotion.pose(play, time: time) }
        if result.willThrow || (play.runningEvent != nil && index == play.receiver && time >= play.controlAt + 0.28) {
            result.exchange = FieldExchange.pose(play, index: index, time: time, motion: result)
        }
        result.groundDrawing = DefenderDrawing.groundBall(play, index: index, at: time, motion: result)
        // Read the incoming throw before the transfer. The saved receive frame still owns contact.
        if play.misplay == nil, play.runningEvent == nil, play.special == nil,
           (play.relay?.fielder == index || (play.secondThrow != nil && index == play.receiver)) {
            let receive = play.relay?.receiveAt ?? play.ballAt
            let lead = min(0.54, receive - play.releaseAt)
            if lead > 0, time >= receive - lead, time < receive {
                let foot = FieldNode.sample(play.fielders[index], at: time)
                let from = FieldNode.sample(play.ball, at: play.releaseAt)
                let facing = FieldFacing.direction(dx: from.x - foot.x, dy: from.y - foot.y)
                let incoming = (time - receive + lead) / lead
                result.facing = .turn(from: result.facing, to: facing, fraction: incoming / 0.55)
                result.awaitingTransfer = incoming >= 0.55 && result.stage != .run
            }
        }
        // An outgoing pivot owns its gather/windup; do not replace a double-play throw.
        guard ![FieldSpriteStage.windup,.release,.followThrough].contains(result.stage) else {return result}
        if result.throwTransfer == .pivot { return result }
        var receive:(at:Double,control:Double,force:Bool,runner:Int?)?
        if index == play.receiver && play.targetRunner != nil && play.releaseAt>play.pickupAt && !events.isEmpty {
            receive=(play.ballAt,play.controlAt,play.force,play.targetRunner)
        }
        if let second=play.secondThrow,index == second.receiver {receive=(second.ballAt,second.controlAt,true,0)}
        guard let receive else { return result }
        let pivot = index == play.receiver && play.secondThrow != nil
        if !pivot, index == 1, index == play.receiver, play.targetBase == 4,
           let runner = play.runners.first(where: { $0.from == receive.runner }) {
            result.platePose = FieldPlatePose.atHome(play, runner: runner, time: time)
        }
        if !pivot, index != 1, let runner = play.runners.first(where: { $0.from == receive.runner }) {
            let base = index == play.receiver ? play.targetBase : 1
            if let pose = FieldBagPose.atBag(play, base: base, runner: runner, ball: receive.at,
                                           control: receive.control, force: receive.force, time: time),
               FieldNode.sample(play.fielders[index], at: time) == DetailedFieldRules.bases[base] {
                result.bagPose = pose
            }
        }
        guard time>=receive.at-0.12,time<receive.control+0.28 else {return result}
        if receive.force {
            result.baseReceive = .force
            result.chestCatch=true
        } else {
            result.baseReceive = .tag;result.chestCatch=false;result.airCatch=false
            result.stage = .catchBall;result.progress=1
            result.arrivalProgress=max(0,min(1,(time-receive.at)/max(0.12,receive.control+0.28-receive.at)))
            if time>=min(receive.control,receive.at+0.06),let runner=play.runners.first(where:{$0.from == receive.runner}) {
                let at=FieldNode.sample(play.fielders[index],at:time)
                // At a close play both actors can already share the same point.
                // Follow the final approach instead of facing an empty vector.
                let target = result.bagPose != nil || result.platePose != nil
                    ? DetailedFieldRules.bases[play.targetBase - 1]
                    : FieldNode.sample(runner.nodes, at: receive.control)
                result.facing = .direction(dx:target.x-at.x,dy:target.y-at.y)
            }
        }
        if time<receive.at {result.receivePose = .reach}
        else if receive.force || time<min(receive.control,receive.at+0.06) {result.receivePose = .secure}
        else if result.platePose == .plateHold || time<receive.control+0.12 {result.receivePose = .tag}
        else {result.receivePose = .recover}
        result.exchange = FieldExchange.pose(play, index: index, time: time, motion: result)
        return result
    }
    private static func fieldingMotion(_ play:MatchDetailedPlay,index:Int,time:Double,events:[ThrowEvent]) -> FieldSpriteMotion {
        let nodes=play.fielders[index],at=FieldNode.sample(nodes,at:time)
        var motion=travel(nodes,time:time)
        if index == play.fielder, time < play.pickupAt {
            if motion.stage == .ready {
                let incoming = FieldNode.sample(play.ball, at: time)
                let focus = at.distance(to: play.landing) > 1 ? play.landing : incoming
                if at.distance(to: focus) > 0.01 {
                    motion.facing = .direction(dx: focus.x - at.x, dy: focus.y - at.y)
                }
            } else if play.fly != nil {
                // Finish the last running stride before switching to the stationary glove pose.
                if time >= play.pickupAt - 0.32 {
                    let incoming = FieldNode.sample(play.ball, at: max(0, play.pickupAt - 0.32))
                    if at.distance(to: incoming) > 0.01 {
                        let facing = FieldFacing.direction(dx: incoming.x - at.x, dy: incoming.y - at.y)
                        motion.facing = .turn(from: motion.facing, to: facing, fraction: (time - (play.pickupAt - 0.32)) / 0.32)
                    }
                }
                return motion
            }
        }
        if let event=events.first(where:{$0.fielder == index && time >= $0.caughtAt-0.12 && time<=$0.releaseAt+0.38}) {
            let receiver=FieldNode.sample(play.fielders[event.receiver],at:event.receivedAt)
            motion.willThrow=true
            motion.facing=FieldFacing.direction(dx:receiver.x-at.x,dy:receiver.y-at.y)
            let transfer=max(0.001,event.releaseAt-event.caughtAt)
            let catchEnd=event.caughtAt+min(0.10,transfer*0.25)
            let windup=event.releaseAt-min(0.20,transfer*0.50)
            if time<catchEnd {motion.stage = .catchBall;motion.progress=min(1,max(0,(time-event.caughtAt+0.12)/(catchEnd-event.caughtAt+0.12)))}
            else if time<windup {motion.stage = .gather;motion.progress=(time-catchEnd)/max(0.001,windup-catchEnd)}
            else if time<event.releaseAt {motion.stage = .windup;motion.progress=(time-windup)/max(0.001,event.releaseAt-windup)}
            else if time<event.releaseAt+0.08 {motion.stage = .release;motion.progress=(time-event.releaseAt)/0.08}
            else {motion.stage = .followThrough;motion.progress=min(1,(time-event.releaseAt-0.08)/0.30)}
            if motion.stage == .catchBall, time < event.caughtAt, index == play.fielder, index >= 6,
               play.battedBall?.kind == .ground, play.misplay == nil, play.special == nil {
                let contact = 0.12 / (catchEnd - event.caughtAt + 0.12)
                let t = (time - event.caughtAt + 0.12) / 0.12
                motion.progress = 0.25 + (contact - 0.25) * t
            }
            let incoming=FieldNode.sample(play.ball,at:max(0,event.caughtAt-0.12))
            let catchFacing=FieldFacing.direction(dx:incoming.x-at.x,dy:incoming.y-at.y)
            if motion.stage == .catchBall {motion.facing=catchFacing}
            motion.airCatch=play.misplay == nil && index == play.fielder && play.fly?.caught == true
            motion.chestCatch=play.misplay == nil && index != play.fielder
            motion.relayTransfer=play.misplay == nil && play.relay?.fielder == index && [.gather,.windup].contains(motion.stage)
            if (motion.stage == .gather || motion.stage == .windup), index != 1,
               play.battedBall != nil, play.misplay == nil, play.special == nil,
               play.pitchEvent == nil, play.runningEvent == nil, play.appeal == nil {
                if play.secondThrow != nil && index == play.receiver {
                    motion.throwTransfer = .pivot
                } else if motion.relayTransfer {
                    motion.throwTransfer = .cutoff
                } else {
                    motion.throwTransfer = motion.airCatch ? .air : .ground
                }
            }
            if motion.stage == .gather {
                let progress = motion.throwTransfer?.turnProgress(motion.progress) ?? motion.progress
                motion.facing = .turn(from: catchFacing, to: motion.facing, fraction: progress)
            } else if motion.stage == .windup, motion.throwTransfer == .pivot || motion.throwTransfer == .cutoff {
                motion.progress *= 0.65 + 0.35 * motion.progress
            }
            return motion
        }
        // Turn toward the incoming ball over the final two strides, before the catch pose.
        // Positions and arrival times remain the saved play's path.
        if index == play.fielder, index >= 6, play.battedBall?.kind == .ground,
           play.misplay == nil, play.special == nil, time >= play.pickupAt - 0.56, time < play.pickupAt - 0.12 {
            // Turn the last running step into a planted scoop, even if the ball has already stopped.
            let remaining = play.pickupAt - time
            let incoming = FieldNode.sample(play.ball, at: max(0, play.pickupAt - 0.12))
            let facing = FieldFacing.direction(dx: incoming.x - play.landing.x, dy: incoming.y - play.landing.y)
            motion.facing = .turn(from: motion.facing, to: facing, fraction: (0.56 - remaining) / 0.32)
            if motion.stage == .ready && remaining <= 0.24 {
                motion.stage = .catchBall
                motion.progress = (0.24 - remaining) / 0.48
            }
        } else if motion.stage == .run, index == play.fielder, time >= play.pickupAt - 0.32, time < play.pickupAt - 0.12 {
            let incoming = FieldNode.sample(play.ball, at: max(0, play.pickupAt - 0.12))
            let facing = FieldFacing.direction(dx: incoming.x - at.x, dy: incoming.y - at.y)
            motion.facing = FieldFacing.turn(from: motion.facing, to: facing, fraction: (time - (play.pickupAt - 0.32)) / 0.20)
        }
        let catches=[(play.fielder,play.pickupAt)]+events.map {($0.receiver,$0.receivedAt)}
        if let caught=catches.last(where:{$0.0 == index && time >= $0.1-0.12 && time < $0.1+0.35}) {
            let incoming=FieldNode.sample(play.ball,at:max(0,caught.1-0.12))
            motion.facing=FieldFacing.direction(dx:incoming.x-at.x,dy:incoming.y-at.y)
            motion.stage=time<caught.1+0.10 ? .catchBall:.gather
            motion.progress=time<caught.1+0.10 ? min(1,max(0,(time-caught.1+0.12)/0.22)):min(1,(time-caught.1-0.10)/0.25)
            motion.airCatch=index == play.fielder && play.fly?.caught == true
            motion.chestCatch=index != play.fielder
        }
        if motion.stage == .ready {
            if let last=events.last(where:{$0.fielder == index && time>$0.releaseAt}) {
                let target=FieldNode.sample(play.fielders[last.receiver],at:last.receivedAt)
                motion.facing=FieldFacing.direction(dx:target.x-at.x,dy:target.y-at.y)
            } else if let caught=catches.last(where:{$0.0 == index && time>=$0.1}) {
                let incoming=FieldNode.sample(play.ball,at:max(0,caught.1-0.12))
                motion.facing=FieldFacing.direction(dx:incoming.x-at.x,dy:incoming.y-at.y)
            }
        }
        return motion
    }
    static func ballOffset(_ play:MatchDetailedPlay,time:Double,leftIndex:Int?) -> CGPoint {
        ballContact(play,time:time,leftIndex:leftIndex)?.offset ?? .zero
    }
    static func ballContact(_ play:MatchDetailedPlay,time:Double,leftIndex:Int?) -> (index:Int,offset:CGPoint)? {
        if play.pitchEvent?.kind == .hitByPitch || FieldMisplayAnimation.ballIsLoose(play,time:time) {return nil}
        let events=throwsIn(play)
        let catches=[(play.fielder,play.pickupAt)]+events.map {($0.receiver,$0.receivedAt)}
        let ball=FieldNode.sample(play.ball,at:time)
        for index in play.fielders.indices {
            let at=FieldNode.sample(play.fielders[index],at:time)
            guard ball.distance(to:at)<0.9 else {continue}
            let motion=motion(play,index:index,time:time),left=index == leftIndex
            let active=events.contains {$0.fielder == index && time >= $0.caughtAt && time <= $0.releaseAt+0.0001} || FieldMisplayAnimation.holdsBall(play,index:index,time:time)
            let caught=catches.contains {$0.0 == index && time >= $0.1}
            guard active || caught else {continue}
            var p=motion.glove(left:left)
            if active && motion.ballInThrowingHand {p=motion.throwingHand(left:left)}
            else if active && motion.stage == .gather {
                let hand=motion.throwingHand(left:left)
                p=CGPoint(x:p.x+(hand.x-p.x)*motion.progress,y:p.y+(hand.y-p.y)*motion.progress)
            }
            return (index,CGPoint(x:p.x+motion.bodyOffset.x,y:p.y+motion.bodyOffset.y))
        }
        return nil
    }
}

enum FieldRelayTransfer {
    static func moments(_ play:MatchDetailedPlay) -> [Double] {
        guard play.misplay == nil,let relay=play.relay else {return []}
        let length=relay.releaseAt-relay.receiveAt
        let caught=relay.receiveAt+min(0.10,length*0.25)
        let windup=relay.releaseAt-min(0.20,length*0.50)
        return [caught+(windup-caught)*0.25,caught+(windup-caught)*0.75,windup+(relay.releaseAt-windup)*0.1]
    }
}

// Reads only the saved error/ball/player timeline; never resolves a new play or awards participation.
enum FieldMisplayAnimation {
    struct MissedReception {let fielder:Int;let at:Double}
    static func recoveryStart(_ play:MatchDetailedPlay) -> Double? {
        guard let e=play.misplay else {return nil}
        return play.fielders[e.recoverer].first {$0.at>=e.scatteredAt && $0.point == e.loosePoint}?.at ?? e.recoveredAt
    }
    static func securedAt(_ play:MatchDetailedPlay) -> Double? {
        guard let e=play.misplay else {return nil}
        let windup=play.releaseAt-min(0.20,(play.releaseAt-e.recoveredAt)*0.50)
        return e.recoveredAt+min(0.08,(windup-e.recoveredAt)*0.45)
    }
    static func moments(_ play:MatchDetailedPlay) -> [Double] {
        guard let e=play.misplay else {return []}
        return [e.at-0.08,e.at+0.08,recoveryStart(play),securedAt(play).map {$0+0.001},missedReception(play)?.at]
            .compactMap {$0}.filter {$0>=0 && $0<=play.duration}
    }
    static func missedReception(_ play:MatchDetailedPlay) -> MissedReception? {
        guard let e=play.misplay,e.kind == .throwing else {return nil}
        // Old error JSON has no intended receiver. This is a nearby visual reaction, not a ledger participant.
        let candidates=play.fielders.indices.filter {$0 != e.fielder}
        guard let index=candidates.min(by:{
            FieldNode.sample(play.fielders[$0],at:e.at).distance(to:e.loosePoint)<FieldNode.sample(play.fielders[$1],at:e.at).distance(to:e.loosePoint)
        }) else {return nil}
        let a=FieldNode.sample(play.ball,at:e.at),b=e.loosePoint
        let c=FieldNode.sample(play.fielders[index],at:e.at),d=FieldNode.sample(play.fielders[index],at:e.scatteredAt)
        guard c.distance(to:b)<=14 else {return nil}
        let x=a.x-c.x,y=a.y-c.y,dx=(b.x-a.x)-(d.x-c.x),dy=(b.y-a.y)-(d.y-c.y)
        let length=dx*dx+dy*dy
        let p=length>0 ? max(0,min(1,-(x*dx+y*dy)/length)):1
        guard p>=0.4 else {return nil}
        return MissedReception(fielder:index,at:e.at+(e.scatteredAt-e.at)*p)
    }
    static func motion(_ play:MatchDetailedPlay,index:Int,time:Double) -> FieldSpriteMotion? {
        guard let e=play.misplay else {return nil}
        let at=FieldNode.sample(play.fielders[index],at:time)
        var motion=FieldSpriteAnimation.travel(play.fielders[index],time:time)
        let scoop=recoveryStart(play) ?? e.recoveredAt
        let windup=play.releaseAt-min(0.20,(play.releaseAt-e.recoveredAt)*0.50)
        if index == e.recoverer,time>=scoop,time<windup {
            motion.stage = .gather;motion.progress=0;motion.willThrow=time>=e.recoveredAt
            let secure=securedAt(play) ?? e.recoveredAt
            motion.errorPose=time<secure ? .scoop:.secured
            if motion.errorPose == .secured {
                let target=FieldNode.sample(play.fielders[play.receiver],at:play.ballAt)
                let facing=FieldFacing.direction(dx:target.x-at.x,dy:target.y-at.y)
                motion.facing=FieldFacing.turn(from:motion.facing,to:facing,fraction:min(1,(time-secure)/0.18))
            }
            return motion
        }
        if index == e.fielder, e.kind == .fielding, time >= e.at - 0.15, time < min(e.recoveredAt, e.at + 0.30) {
            let ball = FieldNode.sample(play.ball, at: max(0, e.at - 0.12))
            let foot = FieldNode.sample(play.fielders[index], at: e.at)
            let incoming = FieldFacing.direction(dx: ball.x - foot.x, dy: ball.y - foot.y)
            let low = e.stage == 0 && play.fly == nil && (play.battedBall?.angle ?? 0) < 15
            if time < e.at {
                motion.facing = .turn(from: motion.facing, to: incoming, fraction: (time - e.at + 0.15) / 0.10)
                motion.stage = .catchBall
                motion.airCatch = !low
                motion.progress = (time - e.at + 0.15) / 0.15
                return motion
            }
            let escape = FieldFacing.direction(dx: e.loosePoint.x - foot.x, dy: e.loosePoint.y - foot.y)
            let elapsed = time - e.at
            motion.facing = .turn(from: incoming, to: escape, fraction: (elapsed - 0.045) / 0.19)
            if elapsed < 0.10 || (motion.stage != .run && elapsed < 0.21) {
                motion.stage = .catchBall
                motion.progress = 1
                motion.errorPose = low ? .spill : .reach
            } else if motion.stage == .ready {
                motion.bracing = true
            }
            return motion
        }
        if index == e.fielder,e.kind == .throwing,time>=max(play.pickupAt,e.at-0.2),time<e.at+0.30 {
            if time>e.at+0.08,motion.stage == .run {return nil}
            motion.facing = .direction(dx:e.loosePoint.x-at.x,dy:e.loosePoint.y-at.y);motion.willThrow=true
            if time<e.at {motion.stage = .windup;motion.progress=max(0,min(1,(time-e.at+0.2)/0.2))}
            else if time<e.at+0.08 {motion.stage = .release;motion.progress=1}
            else {motion.stage = .followThrough;motion.progress=(time-e.at-0.08)/0.22}
            return motion
        }
        if let miss = missedReception(play), index == miss.fielder,
           time >= max(e.at, miss.at - 0.24), time < min(e.recoveredAt, miss.at + 0.34) {
            let foot = FieldNode.sample(play.fielders[index], at: miss.at)
            let passing = FieldNode.sample(play.ball, at: miss.at)
            let reach = FieldFacing.direction(dx: passing.x - foot.x, dy: passing.y - foot.y)
            let away = FieldFacing.direction(dx: e.loosePoint.x - foot.x, dy: e.loosePoint.y - foot.y)
            let elapsed = time - miss.at
            if elapsed < -0.12 {
                motion.facing = .turn(from: motion.facing, to: reach, fraction: (elapsed + 0.24) / 0.12)
                motion.bracing = motion.stage == .ready
            } else {
                motion.facing = .turn(from: reach, to: away, fraction: elapsed / 0.22)
                if elapsed <= 0.12 {
                    motion.stage = .catchBall
                    motion.progress = 1
                    motion.errorPose = .reach
                }
            }
            return motion
        }
        if index == e.recoverer, time >= e.scatteredAt, time < scoop {
            let toward = FieldFacing.direction(dx: e.loosePoint.x - at.x, dy: e.loosePoint.y - at.y)
            motion.facing = .turn(from: motion.facing, to: toward, fraction: (time - e.scatteredAt) / 0.16)
            if time > scoop - 0.14 { motion.bracing = true }
            return motion
        }
        return nil
    }
    static func ballIsLoose(_ play:MatchDetailedPlay,time:Double) -> Bool {
        guard let e=play.misplay else {return false}
        return time>e.at && time<e.recoveredAt
    }
    static func holdsBall(_ play:MatchDetailedPlay,index:Int,time:Double) -> Bool {
        guard let e=play.misplay else {return false}
        if time == e.at {return index == e.fielder}
        return e.kind == .throwing && index == e.fielder && time>=play.pickupAt && time<e.at
    }
    static func lift(_ play:MatchDetailedPlay,time:Double,height:Double) -> Double? {
        guard let e=play.misplay,time>=e.at,time<=e.recoveredAt else {return nil}
        if time<e.scatteredAt {
            let p=(time-e.at)/max(0.001,e.scatteredAt-e.at)
            return sin(.pi*p)*height*(e.kind == .throwing ? 0.035:0.018)
        }
        let p=min(1,(time-e.scatteredAt)/0.35)
        return max(0,sin(p * .pi * 3))*(1-p)*height*0.007
    }
}

@MainActor enum FieldActorArt {
    // Includes glove, throwing hand and the running lean at every displayed heading.
    static let horizontalReach = 15.0
    static func draw(in context:GraphicsContext,at c:CGPoint,scale u:Double,motion:FieldSpriteMotion,
                     kit:Int,skin:Int,hair:Int,number:Int,left:Bool,selected:Bool,out:Bool=false) {
        var context = context
        context.opacity *= motion.homeOpacity
        let outline=0x102336,pants=0xf1f3e9
        let bob=motion.bodyOffset.y,lean=motion.bodyOffset.x
        func tone(_ color:Int,_ delta:Int) -> Int {
            [0,8,16].reduce(0) {$0 | (max(0,min(255,((color >> $1)&255)+delta)) << $1)}
        }
        let kitDark=tone(kit,-35),kitLight=tone(kit,30),skinDark=tone(skin,-35)
        func box(_ x:Double,_ y:Double,_ w:Double,_ h:Double,_ hex:Int,_ body:Bool=true) {
            let rect=CGRect(x:(c.x+(x+(body ? lean:0))*u).rounded(),y:(c.y+(y+(body ? bob:0))*u).rounded(),width:max(1,(w*u).rounded()),height:max(1,(h*u).rounded()))
            context.fill(Path(rect),with:.color(Color(hex:hex).opacity(out ? 0.38:1)))
        }
        func limb(_ a:CGPoint,_ b:CGPoint,_ color:Int,_ body:Bool=true) {
            let steps=max(1,Int(max(abs(b.x-a.x),abs(b.y-a.y))))
            for i in 0...steps {
                let t=Double(i)/Double(steps),x=a.x+(b.x-a.x)*t,y=a.y+(b.y-a.y)*t
                box(x-2,y-2,5,5,outline,body)
            }
            for i in 0...steps {
                let t=Double(i)/Double(steps),x=a.x+(b.x-a.x)*t,y=a.y+(b.y-a.y)*t
                box(x-1,y-1,3,3,color,body);box(x-1,y-1,1,2,tone(color,18),body)
            }
        }
        let side=motion.facing.side,width=side ? 9.0:motion.facing.diagonal ? 11:12
        box(-9,2,18,3,0x246b39,false);box(-7,3,14,2,0x174b32,false)
        let crouch=max(0,bob)
        for (hip,phase) in [(side ? -2.0:-3.5,0.0),(side ? 2.0:3.5,Double.pi)] {
            let stride=motion.stage == .run ? sin(motion.gait+phase):0
            let foot=CGPoint(x:hip+motion.facing.vector.x*stride*4,y:3+(abs(motion.facing.vector.y)>0.4 ? stride*2:-max(0,stride)*3))
            let knee=CGPoint(x:hip+motion.facing.vector.x*stride,y:-3-max(0,stride)*2+crouch*0.6)
            limb(CGPoint(x:hip,y:-8+crouch),knee,pants,false);limb(knee,foot,pants,false)
            box(knee.x+1,knee.y,1,3,0xa2b6b9,false)
            box(foot.x-2,foot.y-2,4,3,kitDark,false)
            let toe=side && motion.facing.horizontal<0 ? -4.0:-2
            box(foot.x+toe,foot.y+1,6,3,outline,false)
            box(foot.x+toe+1,foot.y+1,4,1,pants,false)
            box(foot.x+toe,foot.y+3,6,1,0x6d8791,false)
        }
        box(-width/2-1,-20,width+2,14,outline)
        box(-width/2-2,-19,width+4,5,outline)
        box(-width/2,-19,width,12,kit)
        box(-width/2-1,-18,width+2,3,kit)
        box(-width/2,-18,2,10,kitLight);box(width/2-2,-17,2,10,kitDark)
        box(-2,-19,4,2,pants);box(-1,-17,1,8,kitDark)
        box(-width/2+2,-8,width-4,1,kitLight)
        box(-width/2,-7,width,2,outline);box(-1,-7,2,1,0xd6bf88)
        if !side {
            if number >= 0 { context.draw(Text("\(number)").font(.system(size:7*u,weight:.black,design:.monospaced)).foregroundStyle(Color(hex:kit == 0xf0ead9 ? outline:0xf6f2d8).opacity(out ? 0.38:1)),at:CGPoint(x:c.x+lean*u,y:c.y+(-12+bob)*u)) }
        } else {box(-1,-18,1,9,pants)}
        let hand=motion.throwingHand(left:left),glove=motion.glove(left:left)
        let anatomical=(left ? -1.0:1)*(motion.facing.back ? 1:-1)
        func arm(_ shoulder:CGPoint,_ end:CGPoint) {
            let elbow=CGPoint(x:shoulder.x*0.4+end.x*0.6,y:shoulder.y*0.45+end.y*0.55+1)
            limb(shoulder,elbow,kit);limb(elbow,end,skin)
            box(shoulder.x-1,shoulder.y-1,3,1,pants)
            box(end.x-1,end.y,2,1,skinDark)
        }
        arm(CGPoint(x:anatomical*(width/2+1),y:-18),hand)
        arm(CGPoint(x:-anatomical*(width/2+1),y:-18),glove)
        let headShift=motion.facing.diagonal ? motion.facing.horizontal:0
        func head(_ x:Double,_ y:Double,_ w:Double,_ h:Double,_ hex:Int) {box(x+headShift,y,w,h,hex)}
        head(-5,-32,10,1,outline);head(-7,-31,14,11,outline)
        head(-6,-21,12,3,outline);head(-4,-18,8,1,outline)
        head(-6,-28,12,8,skin);head(-5,-20,10,2,skinDark)
        head(-8,-25,2,4,skinDark);head(6,-25,2,4,skinDark)
        if motion.facing.back {
            head(-6,-27,12,7,hair);head(-5,-21,10,2,tone(hair,20))
            head(-2,-20,4,2,skin)
            if motion.facing.diagonal {head(motion.facing.horizontal*5,-25,2,4,skin)}
        } else {
            head(-5,-27,10,2,hair);head(-5,-25,10,5,skin)
            head(-4,-24,2,3,tone(skin,20))
            let eye=side || motion.facing.diagonal ? motion.facing.horizontal*3:3
            head(eye-1,-25,3,3,0xf7f3e7);head(eye,-25,2,2,outline)
            if !side && !motion.facing.diagonal {head(-4,-25,3,3,0xf7f3e7);head(-3,-25,2,2,outline)}
            head(side || motion.facing.diagonal ? motion.facing.horizontal*6:-1,-23,2,2,skinDark)
            head(-1,-20,3,1,0x9b634a)
        }
        head(-5,-33,10,1,outline);head(-6,-32,12,4,kit)
        head(-4,-32,7,1,kitLight);head(3,-31,3,3,kitDark)
        head(-7,-28,14,2,outline)
        let brim=motion.facing == .north ? -4:motion.facing == .south ? -8:motion.facing.horizontal>0 ? 4:-11
        head(Double(brim),-28,motion.facing == .south ? 16:7,2,kitDark)
        head(Double(brim)+1,-28,motion.facing == .south ? 13:5,1,kitLight)
        if !motion.facing.back && !side {head(-1,-31,2,2,pants)}
        // The glove and fingers are drawn last, at the same anchors used by the ball layer.
        box(hand.x-1,hand.y-1,3,3,skin);box(hand.x,hand.y-1,1,1,tone(skin,20))
        box(glove.x-4,glove.y-3,8,7,outline)
        box(glove.x-3,glove.y-3,6,6,0x8e562d);box(glove.x-2,glove.y-2,4,4,0xb88145)
        box(glove.x-1,glove.y-1,2,3,0x654026);box(glove.x-3,glove.y-2,1,4,0xd5a56b)
        for finger in 0..<3 {box(glove.x-2+Double(finger)*2,glove.y-3,1,2,0xd5a56b)}
        if selected {box(-2,-38,4,2,0xecc66b);box(-1,-36,2,1,0xecc66b)}
    }
}

// Calibrated to the clean backdrop's home, first/third, second and mound landmarks.
// Shared by actors, bases and the ball; it never changes simulation geometry.
enum InplayFieldLayout: String {
    case wide, portrait
    // 세로 원화와 표시 영역의 비율을 같게 유지한다.
    var sceneSize: CGSize {self == .portrait ? CGSize(width:400,height:600):CGSize(width:600,height:400)}
    var aspectRatio: CGFloat {sceneSize.width/sceneSize.height}
    func frame(in available: CGSize) -> CGRect {
        let scale=min(available.width/sceneSize.width,available.height/sceneSize.height)
        let size=CGSize(width:sceneSize.width*scale,height:sceneSize.height*scale)
        return CGRect(x:(available.width-size.width)/2,y:(available.height-size.height)/2,width:size.width,height:size.height)
    }
}

enum InplayFieldProjection {
    static func viewport(_ size:CGSize) -> CGRect {CGRect(origin:.zero,size:size)}
    // 90개 구장 원화에서 실측한 경고 트랙의 발 디딤선. 중앙부터 파울 폴까지
    // |x| / y를 0.1씩 늘린 지점의 원본 y 픽셀이다. 같은 방향의 원화는 바닥을 공유한다.
    private static let portraitTrack: [Double] = [533, 534, 534, 537, 541, 546, 553, 563, 575, 593, 619]
    private static let wideTrack: [Double] = [260, 260, 262, 263, 266, 270, 274, 280, 286, 294, 305]

    /// 2루 깊이까지는 승인된 내야 좌표를 그대로 쓰고, 바깥은 같은 방향의 담장에 맞춘다.
    static func point(_ p:FieldPoint,size:CGSize) -> CGPoint {
        let d = DetailedFieldRules.diagonal
        let portrait = size.height > size.width
        let y = max(-6, p.y)
        let convergence = portrait ? 17.0 : 37.0
        let horizontal = (portrait ? 0.5 : 0.499) + (portrait ? 312.0/1024 : 0.223) * (p.x/d) * (convergence+d)/(convergence+y)
        let second = portrait ? 828.0/1536 : 0.441
        let vertical: Double
        if y <= 2*d {
            let a, b: (Double, Double)
            let home = portrait ? 1209.0/1536 : 0.792
            let mound = portrait ? 956.0/1536 : 0.5535
            let first = portrait ? 928.0/1536 : 0.541
            if y <= 0 {
                a = (-6, portrait ? 0.86 : 0.89); b = (0, home)
            } else if y <= 18 {
                a = (0, home); b = (18, mound)
            } else if y <= d {
                a = (18, mound); b = (d, first)
            } else {
                a = (d, first); b = (2*d, second)
            }
            vertical = a.1 + (b.1-a.1)*(y-a.0)/(b.0-a.0)
        } else {
            let slope = min(1, abs(p.x)/y)
            let track = portrait ? portraitTrack : wideTrack
            let sample = slope * Double(track.count-1)
            let i = min(Int(sample), track.count-2)
            let foot = track[i] + (track[i+1]-track[i]) * (sample-Double(i))
            let edge = foot / (portrait ? 1536 : 1024)
            let distance = FieldReviewRules.fenceDistance(direction: atan(slope)*180 / .pi)
            let depth = distance / sqrt(1+slope*slope)
            // 가로와 같은 원근으로 투영한다. 홈런 공은 담장을 지나서도 계속 진행한다.
            let progress = (y-2*d)/(depth-2*d) * (depth+convergence)/(y+convergence)
            vertical = second + (edge-second)*progress
        }
        return CGPoint(x:horizontal*size.width,y:vertical*size.height)
    }
    static func runnerOffset(_ actor: FieldReplaySprites.Actor, size: CGSize) -> CGPoint {
        let lane = actor.motion.tagLane
        guard lane != .zero else { return firstBaseOffset(actor, size: size) }
        let unit = actorScale(actor.point, size: size)
        return CGPoint(x: lane.x * unit, y: lane.y * unit)
    }

    // Swing the batter out to the foul side before the two silhouettes meet.
    // The inside cleat crosses the outside corner. The receiver keeps the mitt
    // and the inside corner, and the replay still tracks the recorded foot.
    static func firstBaseOffset(_ actor: FieldReplaySprites.Actor, size: CGSize) -> CGPoint {
        guard actor.motion.usesFirstBaseLane else { return .zero }
        let unit = actorScale(actor.point, size: size)
        let bag = point(DetailedFieldRules.bases[1], size: size)
        let approach = max(0, (bag.x - point(actor.point, size: size).x) / unit)
        // The wide baseline is shallower. Ease out earlier and limit the
        // downward shift so the runner never appears to backtrack toward home.
        let portrait = size.height > size.width
        let start = portrait ? 46.0 : 52.0
        let turn = portrait ? 14.0 : 21.0
        let phase = min(1, max(0, (start - approach) / (start - turn)))
        let lane = phase * phase * (3 - 2 * phase) * unit
        let depth = portrait ? 0.38 : 0.27
        return CGPoint(x: (8.9 + 0.94 * approach) * lane, y: (1 + depth * approach) * lane)
    }

    static func actorScale(_ p:FieldPoint,size:CGSize) -> Double {
        // 와이드 원화의 먼 외야수는 전광판 앞을 가리지 않도록 같은 원근 깊이로 축소한다.
        size.width/310*(1.12-0.70*min(1,max(0,p.y)/80))
    }
    static func facing(_ facing:FieldFacing,at p:FieldPoint,size:CGSize) -> FieldFacing {
        let a=point(p,size:size)
        let b=point(.init(x:p.x+facing.vector.x,y:p.y-facing.vector.y),size:size)
        return .direction(dx:b.x-a.x,dy:a.y-b.y)
    }
    static func motion(_ motion:FieldSpriteMotion,at p:FieldPoint,size:CGSize) -> FieldSpriteMotion {
        var display=motion;display.facing=facing(motion.facing,at:p,size:size);return display
    }
}

@MainActor enum FieldBallPresentation {
    static func handOffset(_ play:MatchDetailedPlay,time:Double,size:CGSize,leftIndex:Int?) -> CGPoint {
        guard let contact=FieldSpriteAnimation.ballContact(play,time:time,leftIndex:leftIndex) else {return .zero}
        let position=FieldNode.sample(play.ball,at:time)
        let index=contact.index
        let scale=InplayFieldProjection.actorScale(position,size:size)
        let motion=InplayFieldProjection.motion(FieldSpriteAnimation.motion(play,index:index,time:time),at:position,size:size)
        let left=index == leftIndex
        var offset=motion.glove(left:left)
        if motion.ballInThrowingHand {offset=motion.throwingHand(left:left)}
        else if motion.stage == .gather && motion.willThrow {
            let hand=motion.throwingHand(left:left)
            offset=CGPoint(x:offset.x+(hand.x-offset.x)*motion.progress,y:offset.y+(hand.y-offset.y)*motion.progress)
        }
        // The saved ball handler owns the visual contact, even if a nearby teammate is closer to the ball.
        if let raster=FieldRasterArt.contact(motion,kind:index == 1 ? "catcher":"fielder",left:left,hand:motion.ballInThrowingHand) {offset=raster}
        return CGPoint(x:(offset.x+motion.bodyOffset.x)*scale,y:(offset.y+motion.bodyOffset.y)*scale)
    }
    static func point(_ play:MatchDetailedPlay,time:Double,size:CGSize,leftIndex:Int?) -> CGPoint {
        let raw=InplayFieldProjection.point(FieldNode.sample(play.ball,at:time),size:size)
        var offset=handOffset(play,time:time,size:size,leftIndex:leftIndex)
        // The last sampled bounce can differ from the same landing by a rounding bit.
        // While grounded, follow the glove and transfer, never interpolate to the release hand.
        let handlingGrounder = time >= play.flight && time < play.releaseAt &&
            play.battedBall?.kind == .ground && play.misplay == nil &&
            ((play.fielder >= 6 && play.special == nil && play.review?.ruling == nil) ||
             play.secondThrow != nil || FieldingMotion.pose(play, time: time) != nil)
        // In a rundown the final moving ball node is a defender carrying the ball.
        // Keep it on the active mitt instead of interpolating a third throw.
        let carrying = play.carryingAfterRundownCatch(at: time)
        if !handlingGrounder, !carrying, let segment=zip(play.ball,play.ball.dropFirst()).first(where:{time >= $0.0.at && time < $0.1.at && $0.0.point != $0.1.point}) {
            let a=handOffset(play,time:segment.0.at,size:size,leftIndex:leftIndex)
            let b=handOffset(play,time:segment.1.at,size:size,leftIndex:leftIndex)
            let f=(time-segment.0.at)/max(0.001,segment.1.at-segment.0.at)
            offset=CGPoint(x:a.x+(b.x-a.x)*f,y:a.y+(b.y-a.y)*f)
        }
        // Ground balls can wait at the landing point while the defender closes the last step.
        // Ease the visual offset into the glove instead of jumping sideways at possession.
        if handlingGrounder, time < play.pickupAt, time > play.pickupAt - 0.16 {
            let contact = handOffset(play, time: play.pickupAt, size: size, leftIndex: leftIndex)
            let progress = (play.pickupAt - time) / min(0.16, play.pickupAt - play.flight)
            offset = CGPoint(x: contact.x * (1 - progress), y: contact.y * (1 - progress))
        }
        return CGPoint(x:raw.x+offset.x,y:raw.y+offset.y-FieldReplayPresentation.lift(play,time:time,height:size.height))
    }
}

private struct InplayCanvasLayout:ViewModifier {
    let layout:InplayFieldLayout
    let width:CGFloat?
    let fillsHeight:Bool
    @ViewBuilder func body(content:Content) -> some View {
        if fillsHeight {content.aspectRatio(layout.aspectRatio,contentMode:.fit).frame(maxWidth:width,maxHeight:.infinity)}
        else {content.aspectRatio(layout.aspectRatio,contentMode:.fit).frame(width:width,height:width.map {$0/layout.aspectRatio})}
    }
}
/// Keep the saved boundary marker in the same coordinate system as the ball.
private struct SavedFoulCamera: ViewModifier {
    let play: MatchDetailedPlay
    let time: Double
    let follows: Bool
    let layout: InplayFieldLayout
    let width: CGFloat?
    let fillsHeight: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if follows {
            GeometryReader { proxy in
                let frame = layout.frame(in: proxy.size)
                let camera = InplayFoulTrace.savedCamera(play, time: time, size: frame.size)
                content.frame(width: frame.width, height: frame.height)
                    .transformEffect(camera)
                    .clipped()
                    .position(x: frame.midX, y: frame.midY)
            }.modifier(InplayCanvasLayout(layout: layout, width: width, fillsHeight: fillsHeight))
        } else {
            content
        }
    }
}

/// 경기장과 같은 표시 영역을 판정 표식에도 적용한다.
private struct InplayGraphicOverlay<Content:View>:View {
    let layout:InplayFieldLayout
    var interactive = false
    @ViewBuilder let content:()->Content
    var body:some View {
        GeometryReader {geometry in
            let frame=layout.frame(in:geometry.size)
            content().frame(width:frame.width,height:frame.height).position(x:frame.midX,y:frame.midY)
        }.allowsHitTesting(interactive)
    }
}

// The bundled art contains no players, ball or score; live layers own every moving object.
@MainActor enum InplayStadiumArt {
    static let size=CGSize(width:1536,height:1024)
    static let image=MatchArt.image("inplay-stadium-wide-v240")
    static let baseTexture:SKTexture? = {
        guard let image else {return nil}
        let texture=SKTexture(image:image);texture.filteringMode = .nearest;return texture
    }()
    /// 미등록 홈은 기존 기본 구장 구도와 좌표를 함께 유지한다.
    static func layout(for stadium:StadiumIdentity,requested:InplayFieldLayout = .portrait) -> InplayFieldLayout {
        requested == .portrait && InplayPortraitStadiumArt.artwork(for:stadium) == nil ? .wide:requested
    }
    static func backgroundImage(for stadium:StadiumIdentity,layout:InplayFieldLayout = .wide) -> UIImage? {
        if layout == .portrait,let art=InplayPortraitStadiumArt.artwork(for:stadium) {return art.image}
        return InplayWideStadiumArt.artwork(for:stadium)?.image ?? image
    }
    // A preloader or a live scene may still own this texture after an artwork cache eviction.
    private static weak var activeTexture: SKTexture?
    private static var activeVenue: (stadium: StadiumIdentity, layout: InplayFieldLayout)?
    static func backgroundTexture(for stadium:StadiumIdentity,layout:InplayFieldLayout = .wide) -> SKTexture? {
        if let activeVenue, activeVenue.stadium == stadium, activeVenue.layout == layout,
           let activeTexture { return activeTexture }
        let portrait = layout == .portrait ? InplayPortraitStadiumArt.artwork(for: stadium)?.texture : nil
        let texture = portrait ?? InplayWideStadiumArt.artwork(for: stadium)?.texture ?? baseTexture
        activeVenue = (stadium, layout)
        activeTexture = texture
        return texture
    }

    static func prewarm(_ stadium:StadiumIdentity,layout:InplayFieldLayout = .wide) async -> Bool {
        guard !Task.isCancelled else {return false}
        #if DEBUG
        let began=MatchRenderMetrics.begin()
        MatchRenderMetrics.mark("field.assets.prewarm.begin")
        defer {MatchRenderMetrics.end("fieldAssetPrewarm",started:began)}
        #endif
        var textures=backgroundTexture(for:stadium,layout:layout).map {[$0]} ?? []
        for role in [PlayerRole.batter, .pitcher] {
            if let venue = MatchStadiumBackdropArt.art(stadium: stadium, role: role) { textures.append(venue.texture) }
        }
        #if DEBUG
        MatchRenderMetrics.mark("field.assets.texturesCreated")
        #endif
        let ready=await InplayTexturePreload().wait(for:textures)
        #if DEBUG
        MatchRenderMetrics.mark(ready ? "field.assets.prewarm.ready":"field.assets.prewarm.fallback")
        #endif
        return ready
    }

    @MainActor final class UpperArt {
        let image:UIImage
        init(image:UIImage) {self.image=image}
        lazy var texture:SKTexture = {
            let value=SKTexture(image:image);value.filteringMode = .nearest;return value
        }()
    }
    private static let upperArtCache:NSCache<NSString,UpperArt> = {
        let cache=NSCache<NSString,UpperArt>()
        cache.totalCostLimit=6*1024*1024
        return cache
    }()
    private static let turfCache: NSCache<NSString, UpperArt> = {
        let cache = NSCache<NSString, UpperArt>()
        cache.totalCostLimit = 24 * 1024 * 1024
        cache.countLimit = 2
        return cache
    }()

    static func turfName(_ stadium: StadiumIdentity) -> String? {
        if let name = StadiumTurfArt.name(stadium: stadium, camera: .field) { return name }
        return stadium.expandedAppearance.map { "stadium-turf-v188-\($0.id)-field" }
    }

    static func turfArt(_ stadium: StadiumIdentity) -> UpperArt? {
        guard let name = turfName(stadium) else { return nil }
        let key = name as NSString
        if let artwork = turfCache.object(forKey: key) { return artwork }
        let image: UIImage?
        if let appearance = stadium.expandedAppearance, let venue = stadium.backdrop,
           let base = Self.image, let upper = upperArt(venue, stadium: stadium) {
            // The mask follows the painted grass across the shared base and venue seam.
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            format.preferredRange = .standard
            let composition = UIGraphicsImageRenderer(size: size, format: format).image { renderer in
                renderer.cgContext.interpolationQuality = .none
                base.draw(in: CGRect(origin: .zero, size: size))
                upper.image.draw(in: CGRect(x: 0, y: 0, width: size.width, height: venue.height))
            }
            image = StadiumExpandedTurf.overlay(for: composition, camera: .field, appearance: appearance, venue: venue)
        } else {
            image = StadiumTurfArt.image(stadium: stadium, camera: .field)
        }
        guard let image else { return nil }
        let artwork = UpperArt(image: image)
        turfCache.setObject(artwork, forKey: key, cost: Int(size.width * size.height) * 8)
        return artwork
    }

    static func upperArt(_ venue: StadiumBackdrop, stadium: StadiumIdentity? = nil) -> UpperArt? {
        let appearance = stadium?.expandedAppearance
        let key = (appearance.map { venue.imageName + ":" + $0.id } ?? venue.imageName) as NSString
        if let cached=upperArtCache.object(forKey:key) {return cached}
        guard let url=Bundle.main.url(forResource:venue.imageName,withExtension:"png",subdirectory:"MatchArt"),
              let image=UIImage(contentsOfFile:url.path),image.size == venue.pixelSize else {return nil}
        let styled = appearance.map { StadiumCrowdArt.styled(image, in: venue, appearance: $0) } ?? image
        let art = UpperArt(image: styled)
        upperArtCache.setObject(art,forKey:key,cost:Int(venue.pixelSize.width*venue.pixelSize.height)*8)
        return art
    }
    static func frame(for pixels:CGRect,in canvas:CGSize) -> CGRect {
        let viewport=InplayFieldProjection.viewport(canvas),x=viewport.width/size.width,y=viewport.height/size.height
        return CGRect(x:viewport.minX+pixels.minX*x,y:viewport.minY+pixels.minY*y,width:pixels.width*x,height:pixels.height*y)
    }
    static func upperFrame(_ venue:StadiumBackdrop,in canvas:CGSize) -> CGRect {
        frame(for:CGRect(x:0,y:0,width:size.width,height:venue.height),in:canvas)
    }
    static func legacyScoreFrame(in canvas:CGSize,homeRun:Bool) -> CGRect {
        return CGRect(x:canvas.width*0.454,y:canvas.height*0.16,width:canvas.width*0.094,height:canvas.height*0.067)
    }

    struct Scoreboard {
        let venue:StadiumBackdrop
        let frame:CGRect
        var logoFrame:CGRect? {
            guard venue.logoAsset != nil else {return nil}
            let side=min(frame.height*0.80,frame.width*0.25)
            return CGRect(x:frame.minX+frame.width*0.04,y:frame.midY-side/2,width:side,height:side)
        }
        private var textFrame:CGRect {
            guard let logoFrame else {return frame}
            let leading=logoFrame.maxX+frame.width*0.03
            return CGRect(x:leading,y:frame.minY,width:frame.maxX-leading-frame.width*0.04,height:frame.height)
        }
        var namePosition:CGPoint {
            CGPoint(x:venue.compact ? frame.minX+frame.width*0.27:textFrame.midX,
                    y:venue.compact ? frame.midY:frame.minY+frame.height*0.27)
        }
        var scorePosition:CGPoint {
            CGPoint(x:venue.compact ? frame.minX+frame.width*0.73:textFrame.midX,
                    y:venue.compact ? frame.midY:frame.minY+frame.height*0.69)
        }
        var nameFontSize:CGFloat {
            min(frame.height*(venue.compact ? 0.67:0.27),textFrame.width*(venue.compact ? 0.45:0.90)/CGFloat(venue.name.count))
        }
        func scoreFontSize(_ text:String) -> CGFloat {
            min(frame.height*(venue.compact ? 0.75:0.45),textFrame.width*(venue.compact ? 0.45:0.90)/CGFloat(max(1,text.count))*1.5)
        }
        var fill:Color {Color(hex:venue.panel).opacity(0.9)}
        var trim:Color {Color(hex:venue.trim)}
    }
    static func scoreboard(_ venue:StadiumBackdrop,in canvas:CGSize) -> Scoreboard {
        Scoreboard(venue:venue,frame:legacyScoreFrame(in:canvas,homeRun:false))
    }
    static func scoreboard(_ stadium:StadiumIdentity,in canvas:CGSize) -> Scoreboard? {
        guard let venue=stadium.backdrop else {return nil}
        let frame:CGRect
        if canvas.height>canvas.width,let portrait=InplayPortraitStadiumArt.venue(for:stadium) {
            frame=portrait.boardRect.topLeftFrame(in:canvas)
        } else {
            frame=InplayWideStadiumArt.artwork(for:stadium)?.venue.boardRect.topLeftFrame(in:canvas) ?? legacyScoreFrame(in:canvas,homeRun:false)
        }
        return Scoreboard(venue:venue,frame:frame)
    }
    static func draw(in context:GraphicsContext,size:CGSize,stadium:StadiumIdentity) -> Scoreboard? {
        if let image=backgroundImage(for:stadium,layout:size.height>size.width ? .portrait:.wide) {context.draw(Image(uiImage:image).interpolation(.none),in:CGRect(origin:.zero,size:size))}
        return scoreboard(stadium,in:size)
    }

    static func drawScore(_ text:String,in context:GraphicsContext,size:CGSize,board:Scoreboard?,homeRun:Bool) {
        if let board {
            context.fill(Path(board.frame),with:.color(board.fill))
            context.stroke(Path(board.frame),with:.color(board.trim),lineWidth:1)
            if let logo=board.venue.logoAsset,let logoFrame=board.logoFrame {
                context.draw(Image(logo).interpolation(.none),in:logoFrame)
            }
            context.draw(Text(board.venue.name).font(.system(size:board.nameFontSize,weight:.bold)).foregroundStyle(GameTheme.paper),at:board.namePosition)
            context.draw(Text(text).font(.system(size:board.scoreFontSize(text),weight:.bold,design:.monospaced)).foregroundStyle(GameTheme.paper),at:board.scorePosition)
        } else {
            let frame=legacyScoreFrame(in:size,homeRun:homeRun)
            context.fill(Path(frame),with:.color(homeRun ? GameTheme.navy:Color(hex:0x0b2030)))
            if !homeRun {context.stroke(Path(frame),with:.color(GameTheme.gold),lineWidth:2)}
            let font:Font = .system(size:min(frame.height*0.45,frame.width*0.9/CGFloat(max(1,text.count))*1.5),weight:homeRun ? .bold:.black,design:.monospaced)
            context.draw(Text(text).font(font).foregroundStyle(GameTheme.paper),at:CGPoint(x:frame.midX,y:frame.midY))
        }
    }
}

// A failed or cancelled upload must not leave the first game input locked.
@MainActor private final class InplayTexturePreload {
    private var waiter:CheckedContinuation<Bool,Never>?
    private var timeout:Task<Void,Never>?
    func wait(for textures:[SKTexture]) async -> Bool {
        await withTaskCancellationHandler {
            await withCheckedContinuation {continuation in
                guard !Task.isCancelled else {continuation.resume(returning:false);return}
                guard !textures.isEmpty else {continuation.resume(returning:false);return}
                waiter=continuation
                timeout=Task {@MainActor [weak self] in
                    do {try await Task.sleep(for:.seconds(2))} catch {return}
                    self?.finish(false)
                }
                SKTexture.preload(textures) {[weak self] in
                    Task {@MainActor in self?.finish(true)}
                }
            }
        } onCancel: {
            Task {@MainActor [weak self] in self?.finish(false)}
        }
    }
    private func finish(_ ready:Bool) {
        guard let waiter else {return}
        self.waiter=nil;timeout?.cancel();timeout=nil;waiter.resume(returning:ready)
    }
}

@MainActor struct FieldReplaySprites {
    func swingContact(reduced: Bool) -> Bool? {
        cast.startsAtBarrel && !reduced ? cast.batterLeft : nil
    }

    static func depth(_ actor: Actor) -> Double {
        // At shared feet the runner's later node index would cover the receiving mitt.
        // Use the same tie-break in the canvas and in SpriteKit, without moving a foot.
        let pose = actor.motion
        if pose.platePose != nil { return -0.01 }
        if pose.bagPose != nil || pose.exchange?.bagFacing != nil { return actor.point.y - 0.01 }
        return actor.point.y
    }

    typealias Actor=(point:FieldPoint,motion:FieldSpriteMotion,own:Bool,teamOwn:Bool,number:Int,out:Bool,kind:String,colors:InplayColors)
    let appearance:PlayerAppearance
    let jerseyNumber:Int
    let ownPosition:String?
    let throwingHand:String
    let ownTeamFielding:Bool?
    var cast = InplayCast()

    private typealias Kit = (number: Int, colors: InplayColors)
    private struct Uniforms {
        let defense: [Kit]
        let offense: [Kit]
    }

    private func uniform(_ player: InplayIdentity?, own: Bool, fallback: Int) -> Kit {
        if let player { return (player.number ?? -1, InplayColors(player.appearance)) }
        return (own ? jerseyNumber : fallback, InplayColors(own ? appearance : nil, includeCut: false))
    }

    private func defenderKit(_ index: Int, own: Bool) -> Kit {
        uniform(cast.defense[DetailedFieldRules.names[index]], own: own, fallback: index + 1)
    }

    private func runnerKit(_ runner: DetailedRunner) -> Kit {
        uniform(runner.profile.id.flatMap { cast.runners[$0] }, own: runner.profile.own, fallback: runner.from + 10)
    }

    private func owns(_ index: Int, in play: MatchDetailedPlay, fielding: Bool) -> Bool {
        fielding && (ownPosition.map { DetailedFieldRules.names[index] == $0 } ?? (play.ownDefense && index == play.fielder))
    }

    private func uniforms(for play: MatchDetailedPlay) -> Uniforms {
        let fielding = ownTeamFielding ?? !play.ownBatter
        return Uniforms(defense: play.fielders.indices.map { defenderKit($0, own: owns($0, in: play, fielding: fielding)) },
                        offense: play.runners.map { runnerKit($0) })
    }

    private func uniforms(for event: MatchHomeRun, runners: [DetailedRunner]) -> Uniforms {
        Uniforms(defense: (0..<9).map { defenderKit($0, own: ownTeamFielding == true && event.ownDefender == $0) },
                 offense: runners.map { runnerKit($0) })
    }

    fileprivate func sampler(for play: MatchDetailedPlay, routes: [Int: FieldBackupRoutes.Route]) -> InplayReplay.ActorSampler {
        let events = FieldSpriteAnimation.throwsIn(play)
        let roster = uniforms(for: play)
        return { time, reduced, finished in
            actors(play, time: time, reduced: reduced, finished: finished,
                   backupRoutes: routes, throwsInPlay: events, uniforms: roster)
        }
    }

    func actors(_ play: MatchDetailedPlay, time: Double, reduced: Bool, finished: Bool,
                backupRoutes: [Int: FieldBackupRoutes.Route]? = nil) -> [Actor] {
        actors(play, time: time, reduced: reduced, finished: finished, backupRoutes: backupRoutes,
               throwsInPlay: FieldSpriteAnimation.throwsIn(play), uniforms: nil)
    }

    private func actors(_ play: MatchDetailedPlay, time: Double, reduced: Bool, finished: Bool,
                        backupRoutes: [Int: FieldBackupRoutes.Route]?,
                        throwsInPlay: [FieldSpriteAnimation.ThrowEvent], uniforms: Uniforms?) -> [Actor] {
        let defenseOwn=ownTeamFielding ?? !play.ownBatter
        let routes = backupRoutes ?? FieldBackupRoutes.make(play)
        var actors:[Actor]=[]
        actors.reserveCapacity(play.fielders.count + play.runners.count)
        for index in play.fielders.indices {
            let own = owns(index, in: play, fielding: defenseOwn)
            let backup = routes[index]
            let nodes = backup?.nodes ?? play.fielders[index]
            let point = FieldNode.sample(nodes, at: time)
            var motion = backup?.motion(at: time, reduced: reduced) ?? FieldSpriteAnimation.motion(play,index:index,time:time,throwsInPlay:throwsInPlay)
            if index == 1, let pitch = play.pitchEvent, pitch.kind != .hitByPitch, !reduced, !finished,
               time >= 0, time < min(0.56, play.pickupAt - 0.2) {
                motion.battery = BatteryTransition.pose(index, time: time, target: play.landing, brace: time < 0.16, step: time >= 0.28)
            } else if index < 2, !reduced, !finished, time >= 0, time < 0.64 {
                motion.battery = BatteryTransition.reaction(play, index: index, time: time, motion: motion,
                                                            covering: backup != nil)
            }
            let runningCover = play.runningEvent != nil && (index == 2 || index == play.receiver)
            if !reduced, !finished, time < 0.77, (2...8).contains(index),
               play.battedBall != nil || (runningCover && time < play.ballAt - 0.20),
               play.pitchEvent == nil, play.special == nil, play.appeal == nil,
               motion.stage == .ready || motion.stage == .run, motion.defense == nil, motion.bagPose == nil,
               motion.baseReceive == .none, motion.errorPose == .none, motion.throwTransfer == nil,
               (!motion.bracing || backup != nil), !motion.awaitingTransfer, !motion.relayTransfer {
                // A backup braces just before moving. Its weight shift already includes that brace.
                motion.readiness = FielderReadiness.reaction(index, time: time, nodes: nodes)
            }
            if !reduced, !finished, index == play.fielder, (2...8).contains(index),
               time < play.pickupAt, let ball = play.battedBall, play.misplay == nil,
               play.special == nil, play.appeal == nil, play.runningEvent == nil, play.pitchEvent == nil,
               motion.defense == nil, motion.readiness == nil,
               motion.stage == .ready || motion.stage == .run || (motion.stage == .catchBall && motion.progress < 0.5) {
                let technique = FieldingMotion.pose(play, time: play.pickupAt)?.technique
                motion.pursuit = FielderPursuit.pose(nodes, time: time, pickup: play.pickupAt,
                    airborne: ball.kind.airborne && play.fly?.caught == true,
                    stretching: technique == .dive || technique == .slide)
            }
            if !reduced, !finished, (2...8).contains(index) {
                motion.plantedThrow = motion.defense?.planting ?? (motion.throwTransfer != nil)
                motion.transferFootwork = FieldTransferFootwork.pose(play, index: index, time: time, motion: motion)
            }
            if let backup, !reduced, !finished, motion.readiness == nil, motion.battery == nil,
               play.battedBall != nil, play.special == nil, play.pitchEvent == nil,
               play.runningEvent == nil, play.appeal == nil, play.review?.ruling?.kind != .foul {
                backup.support(&motion, at: time)
            }
            if !reduced, !finished, index >= 2, play.battedBall != nil,
               play.misplay == nil, play.special == nil, play.appeal == nil,
               play.runningEvent == nil, play.pitchEvent == nil, play.review?.ruling == nil,
               time > play.releaseAt, motion.stage == .ready, let stop = nodes.last,
               motion.defense == nil, motion.exchange == nil, motion.bagPose == nil,
               motion.baseReceive == .none, !motion.awaitingTransfer,
               backup?.coversBag != true, index != play.fielder, index != play.receiver,
               index != play.relay?.fielder, index != play.secondThrow?.receiver {
                FieldSpriteAnimation.followThrow(&motion, from: stop, at: time,
                                                 play: play, throwsInPlay: throwsInPlay)
            }
            // The throwing arm has already finished. Settle the glove and
            // turn to the final receiver only after the next throw is underway.
            if !reduced, index >= 2, backup == nil, motion.stage == .ready,
               motion.defense == nil, motion.exchange == nil, motion.bagPose == nil,
               motion.baseReceive == .none, !motion.awaitingTransfer, play.battedBall != nil,
               play.runningEvent == nil, play.pitchEvent == nil, play.special == nil,
               play.misplay == nil, play.appeal == nil, play.review?.ruling == nil,
               let pass = throwsInPlay.last(where: { $0.fielder == index }), time > pass.releaseAt + 0.38 {
                let age = time - pass.releaseAt - 0.38
                if !finished, age < 0.40 {
                    motion.supportLift = 1.0 / 3 - 0.32 * sin(.pi * age / 0.40)
                }
                if let next = throwsInPlay.last, next.releaseAt > pass.releaseAt, time > next.releaseAt {
                    let base = FieldNode.sample(play.fielders[next.receiver], at: next.receivedAt)
                    let look = FieldFacing.direction(dx: base.x - point.x, dy: base.y - point.y)
                    motion.facing = .turn(from: motion.facing, to: look, fraction: (time - next.releaseAt) / 0.36)
                }
            }
            // Only an idle infielder may yield. Never move a glove making a play.
            if (2...5).contains(index), index != play.fielder, backup == nil, nodes.count == 1,
               play.fly?.caught == true, play.misplay == nil, play.review?.ruling == nil,
               play.special == nil, play.appeal == nil {
                let bag = index == 2 ? 1 : index == 4 ? 3 : 2
                if point.distance(to: DetailedFieldRules.bases[bag]) < 7 {
                    if play.targetRunner == nil,
                       play.runners.contains(where: { $0.from == bag && $0.destination == bag }) {
                        motion.waitingOffset = FieldSpriteMotion.waitingOffset(for: index)
                    } else if index == 4, play.targetRunner == 3, play.targetBase == 4,
                              play.receiver != index, let relay = play.relay, relay.fielder != index {
                        // Leave the tag-up runner's side of third clear until the play at home ends.
                        motion.waitingOffset.y = -38
                    }
                }
            }
            motion.defenderStride = !reduced && !finished && motion.stage == .run
            let kit = uniforms?.defense[index] ?? defenderKit(index, own: own)
            actors.append((point,motion,own,defenseOwn,kit.number,false,index == 1 ? "catcher":"fielder",kit.colors))
        }
        // A middle infielder can cross behind his partner on the way to a cutoff.
        // Only the unassigned partner yields. Keep the relay glove on the recorded ball.
        if let relay = play.relay, relay.fielder == 3 || relay.fielder == 5,
           actors.indices.contains(5), play.secondThrow == nil, play.misplay == nil,
           play.special == nil, play.appeal == nil {
            let partner = relay.fielder == 5 ? 3 : 5
            if partner != play.fielder, partner != play.receiver, routes[partner] == nil,
               let stop = play.fielders[partner].last {
                let gap = actors[partner].point.distance(to: actors[relay.fielder].point)
                let phase = max(0, min(1, (10 - gap) / 5.5))
                let step = phase * phase * (3 - 2 * phase)
                // Choose the side once from the two destinations, even when their paths cross.
                let depth = relay.point.y >= stop.point.y ? 22.0 : -22.0
                actors[partner].motion.waitingOffset = CGPoint(x: (partner == 3 ? 7 : -7) * step, y: depth * step)
            }
        }
        for (index, runner) in play.runners.enumerated() {
            var display=FieldSpriteAnimation.runner(runner,play:play,time:time,reduced:reduced)
            // A runner rounding first crosses the idle first baseman in projection.
            // Move only the artwork and shadow. The bag, glove contacts and route stay fixed.
            if runner.from == 0, runner.destination > 1, play.hitBases >= 2,
               play.fielder != 2, play.receiver != 2, play.relay?.fielder != 2,
               play.secondThrow == nil, play.targetBase != 1, routes[2] == nil,
               play.misplay == nil, play.special == nil, play.appeal == nil,
               actors.indices.contains(2) {
                let bag = DetailedFieldRules.bases[1]
                let approach = (18 - display.point.distance(to: bag)) / 10
                let nearby = (22 - actors[2].point.distance(to: bag)) / 10
                let step = max(0, min(1, approach, nearby))
                actors[2].motion.waitingOffset.y = -38 * step * step * (3 - 2 * step)
            }
            // Draw the runner on the outside corner while a nearby infielder
            // covers the bag. Fade the offset over the recorded first strides.
            if play.runners.count >= 3, play.fly?.caught == true, play.targetRunner != nil,
               (play.outsBefore ?? 2) < 2, play.misplay == nil, play.special == nil,
               play.appeal == nil, play.review?.ruling == nil, display.motion.tagLane == .zero,
               runner.from == 1 || runner.from == 3 {
                let bag = DetailedFieldRules.bases[runner.from]
                let cover = actors[runner.from == 1 ? 2 : 4].point
                let close = min(1, max(0, (7 - cover.distance(to: bag)) / 3))
                let stay = max(0, 1 - display.point.distance(to: bag) / 5)
                let offset = close * stay * stay * (3 - 2 * stay)
                display.motion.tagLane = CGPoint(x: (runner.from == 1 ? 7.5 : -7.5) * offset, y: 1.4 * offset)
                // Give a stationary corner infielder room behind a loaded bag.
                // A cover, relay or actual receiver keeps its glove on the play.
                let corner = runner.from == 1 ? 2 : 4
                if play.targetBase == 4, routes[corner] == nil, play.fielders[corner].count == 1,
                   corner != play.fielder, corner != play.receiver, corner != play.relay?.fielder,
                   actors[corner].motion.waitingOffset == .zero {
                    actors[corner].motion.waitingOffset = CGPoint(x: (corner == 2 ? -6 : 6) * offset, y: -6 * offset)
                }
            }
            if let left = cast.batterLeft, runner.from == 0 {
                display.motion.hitRun = HitRunFrame.contactExit(runner, play: play, left: left, time: time,
                                                               motion: display.motion, reduced: reduced)
                if !finished, !left, time < 1.90, actors.indices.contains(1),
                   play.fielder != 1, routes[1] == nil, play.pitchEvent == nil,
                   !throwsInPlay.contains(where: { $0.receiver == 1 && $0.receivedAt < 1.90 }) {
                    actors[1].motion.waitingOffset.y = Self.catcherStep(for: display.motion.hitRun, time: time)
                }
            }
            let kit = uniforms?.offense[index] ?? runnerKit(runner)
            actors.append((display.point,display.motion,runner.profile.own,!defenseOwn,kit.number,FieldReplayPresentation.retired(runner,finished:finished),"runner",kit.colors))
        }
        return actors
    }
    // The right box crosses the catcher's silhouette. Clear the lane with the
    // artwork only, then return on the batter's drop clock (later on a homer).
    private static func catcherStep(for batter: HitRunFrame?, time: Double) -> Double {
        guard let batter, !batter.left, time > 0.10, time < 1.90,
              batter.leavingBox < 1 || batter.batAge != nil else { return 0 }
        func ease(_ value: Double) -> Double {
            let t = min(1, max(0, value))
            return t * t * (3 - 2 * t)
        }
        let retreat = ease((time - 0.10) / 0.46)
        let recover = ease(((batter.batAge ?? 0) - 0.26) / 0.48)
        return 23 * retreat * (1 - recover)
    }

    fileprivate func sampler(for event: MatchHomeRun) -> InplayReplay.ActorSampler {
        let runners = event.runners
        let roster = uniforms(for: event, runners: runners)
        return { time, reduced, _ in
            actors(event, time: time, reduced: reduced, runners: runners, uniforms: roster)
        }
    }

    func actors(_ event: MatchHomeRun, time: Double, reduced: Bool) -> [Actor] {
        actors(event, time: time, reduced: reduced, runners: event.runners, uniforms: nil)
    }

    private func actors(_ event: MatchHomeRun, time: Double, reduced: Bool,
                        runners: [DetailedRunner], uniforms: Uniforms?) -> [Actor] {
        let ownTeamFielding=ownTeamFielding ?? false
        var actors:[Actor]=[]
        actors.reserveCapacity(9 + runners.count)
        for index in 0..<9 {
            let p = event.defender(index, at: time)
            var facing = FieldFacing.south
            var moving = false
            // Infielders hold their spot. The last outfield turn ends 0.72 + 0.50 s after flight.
            let trackingFlight = index >= 6 && time < event.flight + 1.22
            if trackingFlight {
                let previous = event.defender(index, at: max(0, time - 0.08))
                let next = event.defender(index, at: time + 0.08)
                moving = time < event.flight && p.distance(to: next) > 0.001
                facing = FieldFacing.direction(dx: next.x - previous.x, dy: next.y - previous.y)
            }
            if trackingFlight && !moving && !reduced && p != DetailedFieldRules.positions[index] {
                // Keep watching the drive when the route ends. Do not snap back to a zero-vector stance.
                let flightEnd = event.ball(at: event.flight)
                let watch = FieldFacing.direction(dx: flightEnd.x - p.x, dy: flightEnd.y - p.y)
                let start = DetailedFieldRules.positions[index]
                let approach = FieldFacing.direction(dx: p.x - start.x, dy: p.y - start.y)
                let last = event.defender(index, at: max(0, time - 0.32))
                let earlier = event.defender(index, at: max(0, time - 0.64))
                let stride = max(0.001, earlier.distance(to: last))
                let tracking = FieldFacing.turn(from: approach, to: watch, fraction: 1 - last.distance(to: p) / stride)
                facing = FieldFacing.turn(from: tracking, to: .south, fraction: (time - event.flight - 0.72) / 0.50)
            }
            var motion = FieldSpriteMotion(facing: facing, stage: moving && !reduced ? .run : .ready, gait: time * 12)
            if index < 2, !reduced, time >= 0, time < 0.64 {
                motion.battery = BatteryTransition.pose(index, time: time, target: event.ball(at: event.flight),
                                                        brace: false, step: false)
            }
            // Once the batter clears the box, let the catcher step toward the
            // first-base side. Move the artwork and shadow, never the recorded feet.
            if index == 1, time > 1.1 {
                let step = reduced ? 1 : min(1, (time - 1.1) / 0.8)
                let distance = step * step * (3 - 2 * step)
                motion.waitingOffset.x = 30 * distance
                if step < 1 {
                    motion.stage = .run
                    motion.facing = .east
                    motion.gait = distance * 2 * .pi
                }
            }
            // A home-run lap has no play at a bag. Set the waiting infielders
            // beyond the baseline for the entire shot, including seeks and stills.
            if index >= 2 { motion.waitingOffset = FieldSpriteMotion.waitingOffset(for: index) }
            if !reduced, time < 0.57, index >= 2 {
                motion.readiness = FielderReadiness.reaction(index, time: time, start: 0.35, end: event.flight,
                    from: DetailedFieldRules.positions[index], to: event.defender(index, at: event.flight))
            }
            let own=ownTeamFielding && event.ownDefender == index
            let kit = uniforms?.defense[index] ?? defenderKit(index, own: own)
            actors.append((p,motion,own,ownTeamFielding,kit.number,false,index == 1 ? "catcher":"fielder",kit.colors))
        }
        // Keep indices tied to the original list when a scorer leaves the frame.
        for (index, runner) in runners.enumerated() where time<=runner.arrival+0.6 || runner.from == 0 {
            var (p,motion)=HomeRunPresentation.runner(runner,time:time,reduced:reduced)
            if let left = cast.batterLeft {
                motion.hitRun = HitRunFrame.field(runner, left: left, homeRun: true, time: time,
                                                  motion: motion, reduced: reduced)
                if runner.from == 0 {
                    actors[1].motion.waitingOffset.y = Self.catcherStep(for: motion.hitRun, time: time)
                }
            }
            let kit = uniforms?.offense[index] ?? runnerKit(runner)
            actors.append((p,motion,runner.profile.own,!ownTeamFielding,kit.number,false,"runner",kit.colors))
        }
        return actors
    }
    func art(_ actor: Actor, frame: HitRunFrame) -> HitRunArt? {
        HitRunArt.resolve(frame, colors: actor.colors, number: actor.number,
                          kit: actor.teamOwn ? appearance.uniformColor : appearance.opponentUniformColor,
                          style: actor.teamOwn ? appearance.uniformStyle : appearance.opponentUniformStyle,
                          finish: cast.battingFinish)
    }

    func drawHitRun(_ actor: Actor, in context: GraphicsContext, size: CGSize) -> Bool {
        guard let frame = actor.motion.hitRun, let sprite = art(actor, frame: frame) else { return false }
        let foot = frame.foot(at: actor.point, size: size)
        let scale = InplayFieldProjection.actorScale(actor.point, size: size)
        if let bat = frame.bat(size: size), let wood = art(actor, frame: .init(left: frame.left, index: 107)) {
            var layer = context
            layer.translateBy(x: bat.point.x, y: bat.point.y)
            layer.rotate(by: .radians(bat.angle))
            layer.scaleBy(x: bat.scale, y: bat.scale)
            layer.opacity = bat.alpha
            layer.draw(Image(uiImage: wood.image).interpolation(.none),
                       in: HitRunArt.rect(foot: .zero, scale: InplayFieldProjection.actorScale(DetailedFieldRules.bases[0], size: size)))
        }
        var layer = context
        layer.opacity *= actor.motion.opacity(retired: actor.out)
        let shadow = Path(ellipseIn: CGRect(x: foot.x - 8 * scale, y: foot.y - 2 * scale, width: 16 * scale, height: 4 * scale))
        layer.fill(shadow, with: .color(.black.opacity(0.25)))
        if actor.own { layer.stroke(shadow, with: .color(GameTheme.gold), lineWidth: scale) }
        sprite.pixels.draw(in: layer, rect: HitRunArt.rect(foot: foot, scale: scale))
        return true
    }

    // Ready and running samples are a complete set for one projected heading.
    // Special poses still go through the full contact and transfer selection.
    private struct StrideSelection: Hashable {
        let kind: String
        let own, teamOwn, running, includeStill: Bool
        let number: Int
        let colors: InplayColors
        var heading: FieldFacing
    }

    private struct Selection:Hashable {
        let file:String
        let rect:[Double]
        let own:Bool,teamOwn:Bool,back:Bool,mirrored:Bool,garmentBack:Bool,garmentMirrored:Bool
        let number:Int
        let colors:InplayColors
    }
    func requests(duration: Double, reduced: Bool, layout: InplayFieldLayout = .wide,
                  stillFrame: Bool = false, actorsAt: (Double) -> [Actor]) async -> [String: FieldRasterArt.Request]? {
        var result:[String:FieldRasterArt.Request]=[:],seen=Set<Selection>()
        let ownKit=appearance.uniformColor,opponent=appearance.opponentUniformColor
        let ownStyle=appearance.uniformStyle,opponentStyle=appearance.opponentUniformStyle
        let size=layout.sceneSize
        let steps=Int(ceil(duration*120))
        var strides = Set<StrideSelection>()
        // A slot may be reused by another runner. Compare its full rendering identity before skipping projection.
        var previous: [(point: FieldPoint, pose: StrideSelection)?] = []
        var nextYield = ProcessInfo.processInfo.systemUptime + 0.002
        #if DEBUG
        var chunkStart=MatchRenderMetrics.begin()
        MatchRenderMetrics.mark("field.plan.begin")
        #endif
        for index in 0...steps {
            guard !Task.isCancelled else {return nil}
            if index.isMultiple(of: 8), ProcessInfo.processInfo.systemUptime >= nextYield {
                #if DEBUG
                MatchRenderMetrics.end("fieldPlanChunk",started:chunkStart)
                #endif
                // Bound the main-actor slice by elapsed work, even for long, mostly idle plays.
                do {try await Task.sleep(for:.microseconds(250))} catch {return nil}
                nextYield = ProcessInfo.processInfo.systemUptime + 0.002
                #if DEBUG
                chunkStart=MatchRenderMetrics.begin()
                #endif
            }
            let actors = actorsAt(min(duration, Double(index) / 120))
            for (slot, actor) in actors.enumerated() {
                var motion = actor.motion
                if (motion.stage == .ready || motion.stage == .run),
                   motion.breakFrame == nil, motion.exchange == nil, motion.runnerPose != .slide, motion.defense == nil, motion.battery == nil, motion.readiness == nil, motion.pursuit == nil, motion.errorPose == .none,
                   motion.supportLift == nil, !motion.bracing, !motion.awaitingTransfer, motion.baseReceive == .none,
                   motion.platePose == nil, motion.bagPose == nil {
                    var stride = StrideSelection(kind: actor.kind, own: actor.own, teamOwn: actor.teamOwn,
                        running: motion.stage == .run, includeStill: motion.runnerStride != nil,
                        number: actor.number, colors: actor.colors, heading: motion.facing)
                    if slot >= previous.count { previous.append(contentsOf: repeatElement(nil, count: actors.count - previous.count)) }
                    if let last = previous[slot], last.point == actor.point, last.pose == stride { continue }
                    previous[slot] = (actor.point, stride)
                    stride.heading = InplayFieldProjection.facing(motion.facing, at: actor.point, size: size)
                    guard strides.insert(stride).inserted else { continue }
                    motion.facing = stride.heading
                } else {
                    motion = InplayFieldProjection.motion(motion, at: actor.point, size: size)
                }
                let style=actor.teamOwn ? ownStyle:opponentStyle
                // Keep every timeline sample and all transition poses. Ready/release do not depend on stage progress.
                let poses: [Double]
                switch motion.stage {
                case _ where motion.defense != nil: poses = [motion.progress]
                case _ where motion.slideFrame != nil || motion.breakFrame != nil: poses = [0]
                case .ready, .release: poses = [0]
                case .run where motion.runnerStride != nil:
                    // A still needs only its saved phase. A moving runner revisits the same heading.
                    poses = stillFrame ? [motion.gait] : FieldingArt.strideAngles
                case .run where motion.defenderStride: poses = stillFrame ? [motion.gait] : FieldingArt.defenderAngles
                case .run: poses = [0, -.pi / 2]
                case .windup where (motion.throwTransfer != nil || motion.exchange != nil) && motion.defense == nil:
                    poses = [0, 0.125, 0.25, 0.375, 0.5, 0.625, 0.75, 0.875]
                case .gather where motion.throwTransfer == .pivot:
                    poses = [0, 0.375, 0.75]
                default: poses = [0, 0.25, 0.5, 0.75, 1]
                }
                for progress in poses {
                    motion.progress=progress
                    if motion.stage == .run { motion.gait = progress }
                    let left=actor.own && throwingHand == "left"
                    var samples=FieldRasterArt.samples(motion,kind:actor.kind,left:left)
                    if motion.breakFrame != nil {
                        let still = FieldSpriteMotion(facing: motion.facing, stage: .ready)
                        samples += FieldRasterArt.samples(still, kind: actor.kind, left: left)
                    }
                    if motion.slideFrame != nil {
                        var still = motion
                        still.slideFrame = motion.plateApproach > 0 ? 8 : nil
                        still.breakFrame = nil
                        still.reducedArrival = true
                        samples += FieldRasterArt.samples(still, kind: actor.kind, left: left)
                    }
                    if !stillFrame, let pose = motion.defense, pose.frame < 27 {
                        // Fast transfers can cross a subdivision between two 120 Hz planning ticks.
                        for step in 0..<FieldingMotion.subdivisions where step != pose.inBetween {
                            var adjacent = pose
                            adjacent.inBetween = step
                            if let sample = FieldingArt.sample(adjacent, left: left, planted: motion.plantedThrow) {
                                samples.append(sample)
                            }
                            if motion.plantedThrow, let travel = FieldingArt.sample(adjacent, left: left) {
                                samples.append(travel)
                            }
                        }
                    }
                    if motion.defenderStride && motion.defense == nil && progress == poses.first {
                        var still = motion
                        still.defenderStride = false
                        still.readiness = nil
                        still.pursuit = nil
                        still.battery = nil
                        for gait in [0.0, -Double.pi / 2] {
                            still.gait = gait
                            samples += FieldRasterArt.samples(still, kind: actor.kind, left: left)
                        }
                    }
                    if motion.battery != nil || motion.readiness != nil || motion.pursuit != nil ||
                        motion.plantedThrow || motion.transferFootwork != nil || motion.supportLift != nil {
                        // A live Reduce Motion change must also find the original frame.
                        var travel = motion
                        travel.battery = nil
                        travel.readiness = nil
                        travel.pursuit = nil
                        travel.plantedThrow = false
                        travel.transferFootwork = nil
                        travel.supportLift = nil
                        samples += FieldRasterArt.samples(travel, kind: actor.kind, left: left)
                    }
                    if progress == poses.first, motion.stage == .run, motion.runnerStride != nil {
                        // A change to Reduce Motion holds the same heading on ready art.
                        let still=FieldSpriteMotion(facing:motion.facing,stage:.ready)
                        samples += FieldRasterArt.samples(still,kind:actor.kind,left:left)
                    }
                    for sample in samples {
                        let back=motion.facing.back && actor.kind != "catcher"
                        let selection=Selection(file:sample.frame.file,rect:sample.frame.rect,own:actor.own,teamOwn:actor.teamOwn,
                            back:back,mirrored:back && sample.mirrored,garmentBack:style?.pro != nil && back,
                            garmentMirrored:style?.pro != nil && sample.mirrored,number:back ? actor.number:0,colors:actor.colors)
                        guard seen.insert(selection).inserted else {continue}
                        let r=FieldRasterArt.Request(sample:sample,kit:actor.teamOwn ? ownKit:opponent,
                            skin:actor.colors.skin,
                            hair:actor.colors.hair,number:actor.number,back:back,style:style,cut:actor.colors.cut)
                        result[r.key]=r
                    }
                }
            }
        }
        #if DEBUG
        MatchRenderMetrics.end("fieldPlanChunk",started:chunkStart)
        MatchRenderMetrics.mark("field.plan.end")
        #endif
        return result
    }
}

extension FieldReplaySprites {
    func timelineRequests(for replay: InplayReplay, layout: InplayFieldLayout,
                          backupRoutes: [Int: FieldBackupRoutes.Route]) async -> [String: FieldRasterArt.Request]? {
        let sample = replay.actorSampler(self, backupRoutes: backupRoutes)
        return await requests(duration: replay.duration, reduced: false, layout: layout) { sample($0, false, false) }
    }

    /// Match both motion policies at the exact saved time; a frozen walk-off can precede play.duration.
    func requests(forStill replay: InplayReplay, at time: Double, layout: InplayFieldLayout,
                  backupRoutes: [Int: FieldBackupRoutes.Route]) async -> [String: FieldRasterArt.Request]? {
        var frames: [String: FieldRasterArt.Request] = [:]
        for reduced in [false, true] {
            guard let poses = await requests(duration: 0, reduced: reduced, layout: layout, stillFrame: true, actorsAt: {
                _ in replay.actors(self, time: time, reduced: reduced,
                    finished: time >= replay.duration, backupRoutes: backupRoutes)
            }) else { return nil }
            frames.merge(poses) { original, _ in original }
        }
        return frames
    }
}

@MainActor final class FieldReplayPreparation {
    let eventID:String
    let layout:InplayFieldLayout
    let backupRoutes: [Int: FieldBackupRoutes.Route]
    private let task:Task<FieldRasterArt.Prepared?,Never>
    private var cancelled=false
    init(replay:InplayReplay,sprites:FieldReplaySprites,layout:InplayFieldLayout = .wide) {
        eventID=replay.eventID;self.layout=layout
        let routes = replay.backupRoutes
        backupRoutes = routes
        task=Task(priority:.utility) {
            // 확정 뒤 짧은 묶음으로 준비한다. 각 묶음의 suspension이 표시 작업에 틈을 준다.
            guard let requests = await sprites.timelineRequests(for: replay, layout: layout, backupRoutes: routes),
                  !Task.isCancelled else { return nil }
            return await FieldRasterArt.prepare(requests)
        }
    }
    func images(for eventID:String) async -> FieldRasterArt.Prepared? {
        guard self.eventID==eventID,!cancelled,!Task.isCancelled else {return nil}
        let result=await task.value
        return cancelled || Task.isCancelled ? nil:result
    }
    func cancel() {cancelled=true;task.cancel()}
    deinit {task.cancel()}
}

struct FieldReplayPreparationReport {
    let eventID: String
    let planSeconds: Double
    let rasterSeconds: Double
    let sceneSeconds: Double
    let totalSeconds: Double
    let imageCount: Int
}

struct DetailedFieldReplayBoard:View {
    let play:MatchDetailedPlay
    let appearance:PlayerAppearance
    var animated=true
    var jerseyNumber=1
    var ownPosition:String?=nil
    var throwingHand="right"
    var ownTeamFielding:Bool?=nil
    var cast = InplayCast()
    var stadium:StadiumIdentity = .legacy
    var scoreText="IN PLAY"
    var previewTime:Double?=nil
    var reduceMotionOverride:Bool?=nil
    var handoff:FieldContactHandoff?=nil
    var showsContactPoints=false
    var playbackMode:FieldPlaybackMode = .system
    var preparesMotion=false
    var preparation:FieldReplayPreparation?=nil
    var canvasWidth: CGFloat? = nil
    var layout:InplayFieldLayout = .wide
    var fillsAvailableHeight=false
    var showsHitReceipt = true
    var showsPhase = true
    var contentPadding: CGFloat = 4
    var canvasIdentifier = "fieldReplayCanvas"
    var canvasOverlay: (() -> AnyView?)? = nil
    var officialRecordLabel: String? = nil
    var replayScoreboard: PlayerInplayScoreboard? = nil
    var cameraMode: InplayFairCamera = .fixed
    var closeScore = false
    var playsSound = false
    /// A fixed saved frame needs only its actual actor poses. Moving previews keep the full timeline.
    var stillFrameTime: Double? = nil
    var cameraStop: Double? = nil
    var onPreparationCompleted: @MainActor (FieldReplayPreparationReport) -> Void = { _ in }
    var onProgress: @MainActor (Double) -> Void = { _ in }
    var onResolved:@MainActor () -> Void = {}
    let complete:@MainActor () -> Void
    @Environment(\.accessibilityReduceMotion) private var systemReduced
    @Environment(\.accessibilityDimFlashingLights) private var dimFlashingLights
    @Environment(\.dynamicTypeSize) private var typeSize
    private var reduced:Bool {playbackMode.reducesMovement(system:systemReduced)}
    private var replay:InplayReplay {.field(play)}
    private var fixedTime: Double? {
        guard !animated, let stillFrameTime, stillFrameTime.isFinite,
              previewTime == stillFrameTime else { return nil }
        return min(play.duration, max(0, stillFrameTime))
    }
    private var effectsReduced:Bool {dimFlashingLights || (reduceMotionOverride ?? (systemReduced || reduced))}
    @State private var scene:InplayFieldScene?
    @State private var prepared:FieldRasterArt.Prepared?
    @State private var backupRoutes: [Int: FieldBackupRoutes.Route] = [:]
    @State private var preparationDelay=0.0
    @State private var start:Double?
    @State private var resolved=false
    @State private var scoreboardOverride: Bool?
    private var sprites:FieldReplaySprites {FieldReplaySprites(appearance:appearance,jerseyNumber:jerseyNumber,ownPosition:ownPosition,throwingHand:throwingHand,ownTeamFielding:ownTeamFielding,cast:cast)}
    private var usesSpriteKit:Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-field-canvas-comparison") {return false}
        #endif
        return true
    }
    private var playbackHandoff:FieldContactHandoff? {handoff?.delayed(by:preparationDelay)}
    private var followsSavedFoul: Bool {
        play.review?.ruling?.kind == .foul && animated && previewTime == nil && !reduced && !effectsReduced
    }

    private var phaseDates:[Date] {
        guard let start else {return [.now]}
        let elapsed=playbackHandoff?.elapsed(at:start) ?? 0
        let origin=Date(timeIntervalSinceNow:start-ProcessInfo.processInfo.systemUptime)
        return Set(replay.phaseMoments).sorted().map { origin.addingTimeInterval(max(0, $0 - elapsed) + 0.001) }
    }
    var body:some View {
        Group {
            if usesSpriteKit && !followsSavedFoul {
                TimelineView(.explicit(phaseDates)) {_ in frame(now:ProcessInfo.processInfo.systemUptime)}
            } else {
                TimelineView(.animation(minimumInterval:reduced ? 0.15:1.0/30,paused:previewTime != nil || !animated || resolved || prepared == nil)) {_ in frame(now:ProcessInfo.processInfo.systemUptime)}
            }
        }
        .task(id:replay.eventID+(animated ? ":live":":still")+(fixedTime.map { ":frame-\($0)" } ?? "")) {
            let began=ProcessInfo.processInfo.systemUptime
            let playback = replay
            let matchingPreparation = preparation.flatMap { $0.eventID == playback.eventID && $0.layout == layout ? $0 : nil }
            let routes = matchingPreparation?.backupRoutes ?? playback.backupRoutes
            #if DEBUG
            MatchRenderMetrics.mark("requestBegin")
            #endif
            var plannedAt = began
            let images:FieldRasterArt.Prepared?
            if let matchingPreparation {images=await matchingPreparation.images(for:playback.eventID)}
            else {
                let requests: [String: FieldRasterArt.Request]
                if let fixedTime {
                    guard let frame = await sprites.requests(forStill: playback, at: fixedTime,
                        layout: layout, backupRoutes: routes) else { return }
                    requests = frame
                } else {
                    guard let timeline = await sprites.timelineRequests(for: playback, layout: layout,
                                                                        backupRoutes: routes) else { return }
                    requests = timeline
                }
                plannedAt = ProcessInfo.processInfo.systemUptime
                images=await FieldRasterArt.prepare(requests)
            }
            #if DEBUG
            MatchRenderMetrics.mark("requestsReady")
            #endif
            guard let images,!Task.isCancelled else {return}
            let rasterReadyAt = ProcessInfo.processInfo.systemUptime
            #if DEBUG
            MatchRenderMetrics.mark("imagesReady")
            #endif
            if usesSpriteKit {
                let next = InplayFieldScene(replay: playback, sprites: sprites, prepared: images, scoreText: scoreText,
                                            stadium: stadium, backupRoutes: routes, officialRecordLabel: officialRecordLabel,
                                            layout: layout, hasInningBoard: canvasOverlay != nil || replayScoreboard != nil)
                #if DEBUG
                MatchRenderMetrics.mark("sceneCreated")
                #endif
                next.closeScore = closeScore
                if playsSound, animated, previewTime == nil {
                    next.parkBeats = BallparkMotion.field(play, close: closeScore, stop: play.duration)
                }
                next.setReduced(reduced)
                await next.preload(displayTime: fixedTime, finished: fixedTime.map { $0 >= playback.duration } ?? false)
                #if DEBUG
                MatchRenderMetrics.mark("texturesReady")
                #endif
                guard !Task.isCancelled else {return}
                let initialTime = fixedTime ?? replay.time(elapsed: handoff?.elapsed(at: began) ?? 0, reduced: reduced)
                next.display(time: initialTime, finished: fixedTime.map { $0 >= playback.duration } ?? false)
                scene=next
                #if DEBUG
                MatchRenderMetrics.mark("scenePublished")
                #endif
                if animated,previewTime == nil {
                    guard await next.waitForStartup(),!Task.isCancelled else {return}
                }
            }
            backupRoutes=routes;prepared=images;preparationDelay=ProcessInfo.processInfo.systemUptime-began
            #if DEBUG
            MatchRenderMetrics.motionPolicy=MatchRenderMetrics.MotionPolicy(effectiveReduced:reduced,effectsReduced:effectsReduced,swiftUIReduced:systemReduced,uiReduced:UIAccessibility.isReduceMotionEnabled,lowPower:ProcessInfo.processInfo.isLowPowerModeEnabled)
            MatchRenderMetrics.prepared(seconds:preparationDelay,images:images)
            #endif
            onPreparationCompleted(FieldReplayPreparationReport(eventID: playback.eventID,
                planSeconds: plannedAt - began, rasterSeconds: rasterReadyAt - plannedAt,
                sceneSeconds: ProcessInfo.processInfo.systemUptime - rasterReadyAt,
                totalSeconds: preparationDelay, imageCount: images.images.count))
            start=ProcessInfo.processInfo.systemUptime;resolved=false
            scene?.setClock(start:start!,handoff:playbackHandoff,reduced:reduced)
            guard animated,previewTime == nil else {return}
            var elapsed=playbackHandoff?.elapsed(at:start!) ?? 0
            if play.runningEvent != nil || play.review != nil {
                for moment in play.review != nil ? play.reviewDisplayTimes:play.runningDisplayTimes {
                    do {try await Task.sleep(for:.seconds(max(0,moment-elapsed)))} catch {return}
                    guard !Task.isCancelled else {return}
                    onProgress(moment);elapsed=max(elapsed,moment)
                }
            }
            do {try await Task.sleep(for:.seconds(max(0,replay.playbackSeconds-elapsed)))} catch {return}
            guard !Task.isCancelled else {return}
            resolved=true;onResolved()
            let receipt = DeliveryPresentation.receipt(reduced: effectsReduced, match: true)
            let hold = replayScoreboard?.timeline?.window.map { max(0, $0.end - replay.playbackSeconds + 0.35) } ?? 0
            do {try await Task.sleep(for: .seconds(max(receipt, hold)))} catch {return}
            if !Task.isCancelled {complete()}
        }
    }
    @ViewBuilder private func frame(now:Double) -> some View {
        let elapsed=FieldReplayPresentation.elapsed(start:start,handoff:playbackHandoff,now:now)
        let time=previewTime.map {max(0,min(play.duration,$0))} ?? (resolved || !animated ? play.duration:replay.time(elapsed:elapsed,reduced:reduced))
        let finished=previewTime.map {$0>=play.duration} ?? (resolved || !animated)
        let liveCall = animated && playsSound && !finished ? BroadcastClip.commentary(play, at: time) : nil
        VStack(spacing:4) {
            if showsPhase && play.review == nil {
                Text(finished ? "플레이 완료":liveCall ?? FieldReplayPresentation.phase(play,time:time,finished:false)).font(.system(.headline,design:.monospaced,weight:.bold)).foregroundStyle(GameTheme.gold)
                    .lineLimit(typeSize.isAccessibilitySize ? nil:2).accessibilityIdentifier("fieldReplayPhase")
            }
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-match-render-performance") {
                Text((InplayFieldScene.isOrdinaryGround(play) ? "일반 땅볼":"기타 플레이")+" · "+(usesSpriteKit ? "SpriteKit":"Canvas"))
                    .font(.system(size:10,design:.monospaced)).lineLimit(1).foregroundStyle(GameTheme.paper).accessibilityIdentifier("fieldRendererName")
            }
            #endif
            GeometryReader {geometry in
                if usesSpriteKit {
                    if let scene {InplayFieldSurface(scene:scene,scoreText:scoreText,finished:finished,reduced:reduced,effectsReduced:effectsReduced,previewTime:previewTime ?? (!animated ? play.duration:nil),showsContactPoints:showsContactPoints,
                        cameraMode:cameraMode, cameraStop:cameraStop)}
                    else {InplayPreparationView(stadium:stadium,scoreText:scoreText,homeRun:false,layout:layout)}
                } else {
                    #if DEBUG
                    if fillsAvailableHeight {
                        InplayGraphicOverlay(layout:layout) {GeometryReader { fitted in legacyFrame(geometry:fitted,now:now,time:time,finished:finished) }}
                    } else {legacyFrame(geometry:geometry,now:now,time:time,finished:finished)}
                    #endif
                }
            }.modifier(InplayCanvasLayout(layout:layout,width:canvasWidth,fillsHeight:fillsAvailableHeight))
                .overlay {
                    if play.review != nil || play.special != nil {
                        InplayGraphicOverlay(layout:layout) {ZStack {MatchFieldRulingOverlay(play:play,time:time);MatchInplayRuleOverlay(play:play,time:time)}}
                    }
                }
                .modifier(SavedFoulCamera(play: play, time: time, follows: followsSavedFoul,
                                         layout: layout, width: canvasWidth, fillsHeight: fillsAvailableHeight))
                .accessibilityLabel(finished ? "도트 수비 주루 재생 · "+(officialRecordLabel ?? play.summary):"인플레이 · "+(play.runningEvent?.label ?? play.pitchEvent?.summary ?? (play.fly == nil ? "땅볼":"공중 타구")))
                .accessibilityValue(finished ? officialRecordLabel ?? FieldReplayPresentation.errorDetail(play,ownTeamFielding:ownTeamFielding ?? !play.ownBatter) ?? "플레이 완료":"진행 \(Int(min(1,time/max(0.001,play.duration))*100))%")
                .accessibilityIdentifier(canvasIdentifier).id("fieldGraphic")
                .overlay {
                    if resolved, animated, previewTime == nil, !effectsReduced,
                       let reaction = InplayReaction.field(play, cast: cast) {
                        CareerReactionPlayback(reaction: reaction).id(play.eventID)
                    }
                }
                .overlay {
                    if resolved, animated, previewTime == nil, !effectsReduced, play.outsAdded > 0 {
                        CareerOutSignal().id(play.eventID)
                    }
                }
                .overlay { canvasOverlay?().environment(scene?.boardCamera) }
                .overlay {
                    if let replayScoreboard {
                        InplayGraphicOverlay(layout: layout, interactive: true) {
                            GeometryReader { field in
                                PlayerInplayScoreboardOverlay(scoreboard: replayScoreboard, stadium: stadium, size: field.size,
                                    origin: start.map { playbackHandoff?.startedAt ?? $0 },
                                    fixedTime: previewTime ?? (animated ? nil : play.duration),
                                    resolved: finished, homeRun: false, manual: $scoreboardOverride)
                                    .environment(scene?.boardCamera)
                            }
                        }
                    }
                }
            if showsPhase && play.review != nil {
                Text(finished ? officialRecordLabel ?? play.summary:liveCall ?? FieldReplayPresentation.phase(play,time:time,finished:false))
                    .font(.system(.subheadline,design:.monospaced,weight:.bold)).foregroundStyle(GameTheme.gold)
                    .frame(maxWidth:.infinity,alignment:.leading).fixedSize(horizontal:false,vertical:true)
                    .padding(.horizontal,8).padding(.vertical,6).accessibilityIdentifier("fieldReplayPhase")
                MatchInplayRuleNotice(play:play,time:time)
                MatchFieldReviewNotice(play:play,time:time)
            }
            if finished, showsHitReceipt, let label = FieldReplayPresentation.confirmedHitLabel(play) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("직전 플레이").font(.caption2.bold()).foregroundStyle(GameTheme.boardMuted)
                    Text(label).font(.headline).foregroundStyle(GameTheme.boardInk)
                        .accessibilityIdentifier("fieldReplayHitResult")
                }
                .padding(.horizontal, 8).padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GameTheme.boardPanel)
            }
        }.padding(contentPadding).background(GameTheme.board).overlay(Rectangle().strokeBorder(GameTheme.boardLine,lineWidth:2))
    }
    #if DEBUG
    private func legacyFrame(geometry:GeometryProxy,now:Double,time:Double,finished:Bool) -> some View {
        let target=time >= (play.secondThrow?.releaseAt ?? .infinity) ? 1:play.targetBase
        return Canvas { context,size in
                    #if DEBUG
                    let measuredAt=MatchRenderMetrics.begin()
                    defer {MatchRenderMetrics.end("field",started:measuredAt)}
                    #endif
                    if preparesMotion && prepared == nil && previewTime == nil {
                        let board=InplayStadiumArt.draw(in:context,size:size,stadium:stadium)
                        if let board {InplayStadiumArt.drawScore(scoreText,in:context,size:size,board:board,homeRun:false)}
                        context.draw(Text("선수 모션 준비 중").font(.headline.monospaced()).foregroundStyle(GameTheme.paper),at:CGPoint(x:size.width/2,y:size.height/2));return
                    }
                    var context=context
                    if let handoff=playbackHandoff {
                        let cut=max(0,min(play.duration,handoff.cutAt-handoff.startedAt))
                        let ball=FieldBallPresentation.point(play,time:cut,size:size,leftIndex:ownTeamFielding == true && throwingHand == "left" ? DetailedFieldRules.names.firstIndex(of:ownPosition ?? ""):nil)
                        let offset=FieldContactPresentation.cameraOffset(handoff,fieldPoint:ball,canvas:geometry.frame(in:.global),now:now,reduced:effectsReduced)
                        context.clip(to:Path(CGRect(origin:.zero,size:size)))
                        context.translateBy(x:offset.x,y:offset.y)
                    }
                    func point(_ p:FieldPoint) -> CGPoint {InplayFieldProjection.point(p,size:size)}
                    let board=InplayStadiumArt.draw(in:context,size:size,stadium:stadium)
                    if InplayStadiumArt.backgroundImage(for:stadium) == nil {
                        context.draw(Text("구장 이미지를 불러오지 못했습니다").foregroundStyle(GameTheme.paper),at:CGPoint(x:size.width/2,y:size.height/4))
                    }
                    InplayStadiumArt.drawScore(scoreText,in:context,size:size,board:board,homeRun:false)
                    if time>=play.pickupAt && play.releaseAt>play.pickupAt {
                        let b=point(DetailedFieldRules.bases[target]),w=max(7,size.width*0.025)
                        context.stroke(Path(ellipseIn:CGRect(x:b.x-w,y:b.y-w/2,width:w*2,height:w)),with:.color(GameTheme.gold.opacity(0.8)),lineWidth:1)
                    }
                    let ownKit=appearance.uniformColor,opponent=appearance.opponentUniformColor
                    let defenseOwn=ownTeamFielding ?? !play.ownBatter
                    let actors=sprites.actors(play,time:time,reduced:reduced,finished:finished,backupRoutes:backupRoutes)
                    for actor in actors.sorted(by: { FieldReplaySprites.depth($0) > FieldReplaySprites.depth($1) }) {
                        var layer = context
                        let lane = InplayFieldProjection.runnerOffset(actor, size: size)
                        if lane != .zero { layer.translateBy(x: lane.x, y: lane.y) }
                        if sprites.drawHitRun(actor, in: layer, size: size) { continue }
                        let raster=FieldRasterArt.draw(in:layer,at:point(actor.point),scale:InplayFieldProjection.actorScale(actor.point,size:size),motion:InplayFieldProjection.motion(actor.motion,at:actor.point,size:size),kind:actor.kind,
                            kit:actor.teamOwn ? ownKit:opponent,skin:actor.colors.skin,
                            hair:actor.colors.hair,number:actor.number,
                            left:actor.own && throwingHand == "left",selected:actor.own,out:actor.out,style:actor.teamOwn ? appearance.uniformStyle:appearance.opponentUniformStyle,prepared:prepared,cut:actor.colors.cut)
                        if !raster {FieldActorArt.draw(in:layer,at:point(actor.point),scale:InplayFieldProjection.actorScale(actor.point,size:size),motion:InplayFieldProjection.motion(actor.motion,at:actor.point,size:size),
                            kit:actor.teamOwn ? ownKit:opponent,skin:actor.colors.skin,
                            hair:actor.colors.hair,number:actor.number,
                            left:actor.own && throwingHand == "left",selected:actor.own,out:actor.out)}
                    }
                    let ownIndex=defenseOwn ? play.fielders.indices.first {index in ownPosition.map {DetailedFieldRules.names[index] == $0} ?? (play.ownDefense && index == play.fielder)}:nil
                    let leftIndex=throwingHand == "left" ? ownIndex:nil
                    let swing = sprites.swingContact(reduced: reduced)
                    let replay = InplayReplay.field(play)
                    let center = replay.ballPoint(time: time, size: size, leftIndex: leftIndex, swingLeft: swing)
                    let look = InplayBallLook.frame(replay, at: time, size: size, ball: center, actors: actors,
                                                    leftIndex: leftIndex, swingLeft: swing, reduced: effectsReduced || finished)
                    if showsContactPoints {
                        for (index,actor) in actors.prefix(play.fielders.count).enumerated() {
                            let at=actor.point
                            let motion=InplayFieldProjection.motion(actor.motion,at:at,size:size)
                            let hand=motion.ballInThrowingHand
                            if let contact=FieldRasterArt.contact(motion,kind:index == 1 ? "catcher":"fielder",left:index == leftIndex,hand:hand) {
                                let scale=InplayFieldProjection.actorScale(at,size:size),base=point(at)
                                let marker=CGPoint(x:base.x+(contact.x+motion.bodyOffset.x)*scale,y:base.y+(contact.y+motion.bodyOffset.y)*scale)
                                context.stroke(Path(ellipseIn:CGRect(x:marker.x-3,y:marker.y-3,width:6,height:6)),with:.color(GameTheme.gold),lineWidth:1)
                            }
                        }
                    }
                    look.draw(in: context, at: center)
                    if let base = FieldReplayPresentation.hitSafeBase(play, time: time, finished: finished) {
                        let layout = FieldReplayPresentation.hitSafeLayout(base: base, size: size)
                        context.stroke(Path(ellipseIn: layout.bag), with: .color(GameTheme.growth), lineWidth: 1.5)
                        context.fill(Path(layout.badge), with: .color(GameTheme.boardPanel))
                        context.stroke(Path(layout.badge), with: .color(GameTheme.growth), lineWidth: 1)
                        context.draw(Text("세이프").font(.system(size: 14, weight: .bold)).foregroundStyle(GameTheme.growth),
                                     at: CGPoint(x: layout.badge.midX, y: layout.badge.midY))
                    }
                    if finished && FieldReplayPresentation.confirmedHitLabel(play) == nil {
                        let label=FieldReplayPresentation.resultTitle(play,officialRecordLabel:officialRecordLabel)
                        let detail=FieldReplayPresentation.errorDetail(play,ownTeamFielding:defenseOwn,officialRecordLabel:officialRecordLabel)
                        let frame = FieldReplayPresentation.resultFrame(play, size: size, detail: detail)
                        context.fill(Path(frame),with:.color(GameTheme.board.opacity(0.96)))
                        context.stroke(Path(frame),with:.color(GameTheme.gold),lineWidth:2)
                        context.draw(Text(label).font(.system(size:18,weight:.black,design:.monospaced)).foregroundStyle(GameTheme.paper),at:CGPoint(x:frame.midX,y:detail == nil ? frame.midY:frame.minY+16))
                        if let detail {
                            context.draw(Text(detail).font(.system(size:12,weight:.bold)).foregroundStyle(GameTheme.paper),
                                in:CGRect(x:frame.minX+6,y:frame.minY+32,width:frame.width-12,height:40))
                        }
                    }
                }
    }
    #endif
}

struct FieldReplayDetails: View {
    let play:MatchDetailedPlay
    var officialRecordLabel: String? = nil
    @State private var expanded=false
    var body: some View {
        DisclosureGroup("플레이 상세",isExpanded:$expanded) {
            let second=play.secondThrow
            if let ball=play.battedBall {
                Text("\(ball.kind.label) · 타구 \(ball.kmh,specifier:"%.1f") km/h · 발사각 \(ball.angle,specifier:"%.1f")°")
                    .font(.subheadline.monospaced()).foregroundStyle(GameTheme.gold).accessibilityIdentifier("fieldBattedBallDetails")
            }
                if let error=play.misplay {
                    Text("실책 \(error.at,specifier:"%.2f")초 → 회수 \(error.recoveredAt,specifier:"%.2f")초 · 추가 \(error.extraBases.values.reduce(0,+))베이스")
                        .font(.subheadline.monospaced()).foregroundStyle(GameTheme.gold).accessibilityIdentifier("fieldReplayMisplayTimes")
                    Text(officialRecordLabel ?? (error.reachedOnError ? "실책 출루 · 안타 제외" : "정상 타격 기록 유지 · 실책 추가 진루 분리"))
                        .font(.subheadline).foregroundStyle(GameTheme.boardInk).accessibilityIdentifier("fieldReplayMisplayScoring")
                }
                if let relay=play.relay {
                    Text("중계 \(DetailedFieldRules.names[relay.fielder]) · 수신 \(relay.receiveAt,specifier:"%.2f")초 / 재송구 \(relay.releaseAt,specifier:"%.2f")초")
                        .font(.subheadline.monospaced()).foregroundStyle(GameTheme.gold).accessibilityIdentifier("fieldReplayRelayTimes")
                    Text("직접 \(relay.directAt,specifier:"%.2f")초 → 중계 \(play.controlAt,specifier:"%.2f")초")
                        .font(.subheadline.monospaced()).foregroundStyle(GameTheme.boardInk).accessibilityIdentifier("fieldReplayRouteComparison")
                }
                if let fly=play.fly,play.misplay == nil {
                    Text("공 낙하 \(play.flight,specifier:"%.2f")초 / 포구 준비 \(fly.reachAt,specifier:"%.2f")초 · \(fly.caught ? "포구 성공" : "낙하 후 처리")")
                        .font(.subheadline.monospaced()).foregroundStyle(GameTheme.gold).accessibilityIdentifier("fieldReplayCatchTimes")
                }
                if play.misplay == nil && (play.fly?.caught != true || play.targetRunner != nil) {
                Text("\(play.targetBase == 4 ? "홈" : "\(play.targetBase)루") · 공 \(play.controlAt,specifier:"%.2f")초 / 주자 \(play.runnerAt.map { String(format:"%.2f초",$0) } ?? "진루 완료")")
                    .font(.subheadline.monospaced()).foregroundStyle(GameTheme.boardInk).accessibilityIdentifier("fieldReplayTimes")
                }
                if let second {
                    Text("1루 · 공 \(second.controlAt,specifier:"%.2f")초 / 타자 \(second.runnerAt,specifier:"%.2f")초")
                        .font(.subheadline.monospaced()).foregroundStyle(GameTheme.gold).accessibilityIdentifier("fieldReplaySecondTimes")
                }
        }.font(.subheadline.monospaced()).tint(GameTheme.gold)
            .accessibilityIdentifier("fieldReplayDetails")
    }
}

struct PitcherChangePanel: View {
    let change: PitcherChange
    var finalRuns: Int?
    let appearance: PlayerAppearance
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var entered=false
    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            Text("투수 교체 · 내 등판 종료").font(.headline).foregroundStyle(GameTheme.gold)
            GeometryReader { g in
                ZStack {
                    Rectangle().fill(Color(hex:0x215b44))
                    Path {p in p.move(to:CGPoint(x:16,y:48));p.addLine(to:CGPoint(x:g.size.width-16,y:48))}.stroke(GameTheme.gold,style:StrokeStyle(lineWidth:2,dash:[4,4]))
                    PixelPlayer(appearance:appearance).frame(width:24,height:32).position(x:entered ? 26:g.size.width*0.5,y:38)
                    PixelPlayer(appearance:PlayerAppearance()).frame(width:24,height:32).position(x:entered ? g.size.width*0.5:g.size.width-26,y:38)
                }
            }.frame(height:66).accessibilityLabel("선발 퇴장 후 구원 투수 마운드 입장")
            Text("\(change.half/2+1)회 \(change.half%2 == 0 ? "초":"말") · \(change.outs)아웃 · \(change.reason) · \(change.pitches)구")
                .font(.caption.monospaced()).accessibilityIdentifier("pitcherChangeReason")
            Text("등판 \(change.outsAtExit/3).\(change.outsAtExit%3)이닝 · 강판 시 실점 \(change.runsAtExit)")
                .font(.caption.monospaced())
            if let finalRuns {
                Text("최종 실점 \(finalRuns) · 강판 후 책임 주자 실점 \(max(0,finalRuns-change.runsAtExit))")
                    .font(.caption).foregroundStyle(GameTheme.gold).accessibilityIdentifier("pitcherResponsibilityResult")
            }
            Text(change.inheritedBases.isEmpty ? "남긴 주자 없음":"책임 주자 · \(change.inheritedBases.map {"\($0)루"}.joined(separator:" · "))")
                .font(.caption).accessibilityIdentifier("pitcherInheritedBases")
        }.padding(8).frame(maxWidth:.infinity,alignment:.leading).background(GameTheme.boardPanel)
            .overlay(Rectangle().strokeBorder(GameTheme.boardLine,lineWidth:2))
            .onAppear {withAnimation(reduced ? nil:.easeInOut(duration:0.9)){entered=true}}
    }
}

// These intervals affect presentation only; input windows, pitch speed and saved outcomes stay unchanged.
/// Field-space projection for a foul without a recorded batted-ball path.
/// All coordinates are screen-relative. This never generates a game event or changes a count.
enum InplayFoulTrace {
    static let trackingLabel = "타구 추적"
    static let trackingProgress = trackingLabel + " 중…"

    // Test both presentation paths independently of the QA host's accessibility settings.
    static func reducedMotion(system: Bool) -> Bool {
        #if DEBUG
        if Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa" {
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-qa-ordinary-foul") || args.contains("-app-entry-verification") {
                if args.contains("-qa-foul-reduced") { return true }
                if args.contains("-qa-foul-full") { return false }
            }
        }
        #endif
        return system
    }

    // A foul with no saved path has a display-only flight. The last point
    // is on the foul side of the line, in the same park projection as the players.
    static let duration = 1.2
    static let hold = 0.7

    struct Flight {
        let startedAt: Double
        let origin: CGPoint
        let right: Bool
        let bunt: Bool
        let reduced: Bool
    }

    struct Sample {
        let ball: CGPoint
        let ground: CGPoint
        let trail: [CGPoint]
        let elapsed: Double
        let reduced: Bool
        let bunt: Bool
        var landed: Bool { elapsed >= duration }
    }

    static func sample(at elapsed: Double, from contact: CGPoint, towardRight: Bool,
                       bunt: Bool = false, reduced: Bool = false, variant: Int = 0,
                       layout: InplayFieldLayout = .portrait) -> Sample? {
        guard elapsed.isFinite, elapsed >= 0, elapsed < duration + hold else { return nil }
        let distance = Double(variant % 3)
        let depth = bunt ? 3.5 : 14 + distance * 2.5
        let lateral = depth + (bunt ? 2.6 : 6.2)
        let size = layout.sceneSize
        let target = InplayFieldProjection.point(.init(x: towardRight ? lateral : -lateral, y: depth), size: size)
        let landing = CGPoint(x: target.x / size.width, y: target.y / size.height)
        let home = InplayFieldProjection.point(DetailedFieldRules.bases[0], size: size)
        let lift = bunt ? 0.044 : 0.165 + 0.023 * distance
        func mix(_ a: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint {
            CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }
        func ball(_ t: Double) -> CGPoint {
            var p = mix(contact, landing, t)
            p.y -= lift * 4 * t * (1 - t)
            return p
        }
        let t = reduced ? 1 : min(1, elapsed / duration)
        let shadow = mix(CGPoint(x: home.x / size.width, y: home.y / size.height), landing, t)
        let trail: [CGPoint] = reduced || t == 1 ? [] : (1...4).reversed().compactMap { index in
            let age = elapsed - Double(index) / 30
            return age >= 0 ? ball(age / duration) : nil
        }
        return Sample(ball: t == 1 ? landing : ball(t), ground: t == 1 ? landing : shadow, trail: trail, elapsed: elapsed, reduced: reduced, bunt: bunt)
    }

    /// The field, players, shadow and path use the same transform. Pin at the
    /// park edge instead of exposing empty canvas while following a foul.
    static func camera(focus: CGPoint, field: CGSize, viewport: CGSize, zoom: CGFloat) -> CGAffineTransform {
        let scale = max(viewport.width / field.width, viewport.height / field.height) * zoom
        let x = min(0, max(viewport.width - field.width * scale, viewport.width * 0.5 - focus.x * scale))
        let y = min(0, max(viewport.height - field.height * scale, viewport.height * 0.49 - focus.y * scale))
        return CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: x, ty: y)
    }

    @MainActor static func savedCamera(_ play: MatchDetailedPlay, time: Double, size: CGSize) -> CGAffineTransform {
        guard let ruling = play.review?.ruling, ruling.kind == .foul,
              time > 0, time < play.duration, size.width > 0, size.height > 0 else { return .identity }
        let point = InplayReplay.field(play).ballPoint(time: min(time, ruling.at), size: size, leftIndex: nil)
        let weight = min(1, time / 0.45, (play.duration - time) / 0.35)
        return camera(focus: point, field: size, viewport: size, zoom: 1 + 0.6 * weight)
    }

    @MainActor static func transform(_ sample: Sample, field: CGSize, viewport: CGSize) -> CGAffineTransform {
        guard field.width > 0, field.height > 0, viewport.width > 0, viewport.height > 0 else { return .identity }
        func smooth(_ value: Double) -> Double {
            let t = min(1, max(0, value))
            return t * t * (3 - 2 * t)
        }
        let move = smooth(sample.elapsed / 0.68)
        let reset = smooth((sample.elapsed - duration - 0.36) / 0.34)
        let zoom = sample.reduced ? 1 : 1 + (sample.bunt ? 0.32 : 0.72) * move * (1 - reset)
        let focus = CGPoint(x: sample.ball.x * field.width, y: sample.ball.y * field.height)

        // Hold both batter boxes in the frame. The swing sheet also covers the
        // smaller bunt pose, so switching sides never changes the camera path.
        func box(_ side: ManagerBattingSide) -> CGRect {
            let stance = ManagerBatterPresentation.stance(for: side)
            return HitRunArt.rect(foot: InplayFieldProjection.point(stance, size: field),
                                  scale: InplayFieldProjection.actorScale(stance, size: field))
        }
        // Reserve the full ring from the start to avoid a jump on touchdown.
        let radius = max(3.2, field.width * 0.009)
        let marker = landingRing(at: focus, radius: radius, impact: 1).insetBy(dx: -0.8, dy: -0.8)
        let action = box(.left).union(box(.right)).union(marker)
        let margin = max(9, min(viewport.width, viewport.height) * 0.03)
        let fit = max(viewport.width / field.width, viewport.height / field.height)
        let limit = min((viewport.width - 2 * margin) / action.width,
                        (viewport.height - 2 * margin) / action.height)
        var view = camera(focus: focus, field: field, viewport: viewport, zoom: min(zoom, max(1, limit / fit)))
        // Pan only until the trailing edge of the swing reaches the safe area.
        // On very narrow crops keep the ball visible without exposing empty canvas.
        let scale = view.a
        func pan(_ proposed: CGFloat, _ start: CGFloat, _ end: CGFloat, _ length: CGFloat,
                 footer: CGFloat = 0) -> CGFloat {
            let spare = length - (end - start) * scale
            guard spare >= 0 else { return proposed }
            let inset = min(margin, spare / 2)
            let trailing = min(spare - inset, max(inset, footer))
            return min(length - trailing - end * scale, max(inset - start * scale, proposed))
        }
        view.tx = pan(view.tx, action.minX, action.maxX, viewport.width)
        // Keep the batter above the pitch caption and skip button when space allows.
        view.ty = pan(view.ty, action.minY, action.maxY, viewport.height,
                      footer: min(64, viewport.height * 0.15))
        return view
    }

    private static func landingRing(at point: CGPoint, radius: CGFloat, impact: CGFloat) -> CGRect {
        let x = radius * (2.5 + impact)
        let y = radius * (1.46 + impact * 0.5)
        return CGRect(x: point.x - x, y: point.y - y, width: 2 * x, height: 2 * y)
    }

    // Work in the same field coordinates as the ball, before camera zoom and pan.
    struct Head {
        let center: CGPoint
        let scale: CGFloat

        init(_ point: FieldPoint, in size: CGSize, offset: CGPoint = .zero) {
            let foot = InplayFieldProjection.point(point, size: size)
            scale = InplayFieldProjection.actorScale(point, size: size)
            center = CGPoint(x: foot.x + offset.x, y: foot.y + offset.y - 19 * scale)
        }

        func overlap(at point: CGPoint) -> Double {
            let distance = hypot(point.x - center.x, point.y - center.y)
            let t = min(1, max(0, (21 - distance / scale) / 10))
            return Double(t * t * (3 - 2 * t))
        }
    }

    @MainActor static func marker(_ sample: Sample, field: CGSize, heads: [Head]) -> InplayBallLook {
        func location(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * field.width, y: p.y * field.height) }
        let ground = location(sample.ground)
        let ball = location(sample.ball)
        let path = sample.trail.map(location) + [ball]
        let flying = !sample.landed && !sample.reduced
        let overlap = flying ? heads.reduce(0.0) { max($0, $1.overlap(at: ball)) } : 0
        // The tail crosses a cap later than the ball. Fade it independently so
        // the ball can return to full size as soon as it clears the player.
        let wake = flying ? path.dropLast().reduce(0.0) { prior, p in
            heads.reduce(prior) { max($0, $1.overlap(at: p)) }
        } : 0
        return InplayBallLook(size: field, ball: ball, ground: ground, path: path,
                              remaining: duration - sample.elapsed, reduced: sample.reduced,
                              markerOverlap: overlap, faceOverlap: overlap, trailOverlap: wake)
    }

    @MainActor static func draw(_ sample: Sample, in context: GraphicsContext, field: CGSize, heads: [Head]) {
        let ball = CGPoint(x: sample.ball.x * field.width, y: sample.ball.y * field.height)
        let look = marker(sample, field: field, heads: heads)
        if sample.landed {
            let radius = max(3.2, field.width * 0.009)
            let ground = look.ground
            let impact = sample.reduced ? 1 : min(1, (sample.elapsed - duration) / 0.20)
            let ring = landingRing(at: ground, radius: radius, impact: impact)
            context.stroke(Path(ellipseIn: ring), with: .color(GameTheme.gold), lineWidth: 1.6)
        }
        look.draw(in: context, at: ball)
    }
}

enum DeliveryPresentation {
    static func flight(_ duration: Double, reduced: Bool, role: PlayerRole = .batter) -> Double { duration }
    static func receipt(reduced: Bool, match: Bool = false) -> Double { (reduced ? 0.8 : 1.1) + (match ? 1:0) }
    static func trainingMotion(reduced: Bool) -> Double { reduced ? 0.15 : 0.9 }
    static func trainingRead(reduced: Bool) -> Double { reduced ? 0.8 : 1.1 }
    static func call(_ outcome: String) -> String {
        outcome == "루킹 스트라이크" ? "스트라이크" : outcome
    }
}

struct PitchJudgmentToast: View {
    let title: String
    var detail: String? = nil
    var body: some View {
        VStack(spacing: 3) {
            Text(title).font(.system(.headline, design: .monospaced, weight: .heavy))
            if let detail { Text(detail).font(.caption2.monospaced().bold()) }
        }.foregroundStyle(GameTheme.paper).padding(.horizontal, 14).padding(.vertical, 8)
            .background(GameTheme.board).overlay(Rectangle().strokeBorder(GameTheme.gold, lineWidth: 2))
            .overlay(alignment: .bottom) {
                Rectangle().fill(GameTheme.gold).frame(width: 8, height: 4).offset(y: 4)
            }.fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine).accessibilityAddTraits(.updatesFrequently)
            .allowsHitTesting(false)
    }
}

struct PitchLocationBoard: View {
    let result: ManualMatchResult?
    let side: OpponentBatterSide
    @Environment(\.dynamicTypeSize) private var typeSize
    nonisolated static func marker(x: Double, y: Double, size: CGSize) -> CGPoint {
        CGPoint(x: size.width * (0.08 + 0.84 * min(1, max(0, x))),
                y: size.height * (0.08 + 0.84 * min(1, max(0, y))))
    }
    var body: some View {
        VStack(spacing: 3) {
            Text(side.label).foregroundStyle(GameTheme.gold)
            Canvas { context, size in
                let a = Self.marker(x: 0.2, y: 0.2, size: size), b = Self.marker(x: 0.8, y: 0.8, size: size)
                context.stroke(Path(CGRect(x: a.x, y: a.y, width: b.x-a.x, height: b.y-a.y)), with: .color(GameTheme.boardInk), lineWidth: 1)
                for value in [0.4,0.6] {
                    let x = Self.marker(x:value,y:0,size:size).x, y = Self.marker(x:0,y:value,size:size).y
                    var line = Path(); line.move(to:CGPoint(x:x,y:a.y)); line.addLine(to:CGPoint(x:x,y:b.y))
                    line.move(to:CGPoint(x:a.x,y:y)); line.addLine(to:CGPoint(x:b.x,y:y))
                    context.stroke(line,with:.color(GameTheme.boardLine),lineWidth:0.5)
                }
                if let result {
                    let p = Self.marker(x:result.x,y:result.y,size:size)
                    PixelBaseball.draw(in:context,at:p,diameter:8)
                }
            }.aspectRatio(1,contentMode:.fit).accessibilityHidden(true)
            Text(result == nil ? "도착 대기" : "실제 도착 코스")
                .foregroundStyle(GameTheme.boardInk)
        }.font(typeSize.isAccessibilitySize ? .caption2 : .system(size:10,weight:.bold,design:.monospaced))
            .padding(5).background(GameTheme.board.opacity(0.94))
            .overlay(Rectangle().strokeBorder(GameTheme.boardLine))
            .accessibilityElement(children:.ignore)
            .accessibilityLabel("\(side.label) · \(side.mapOnRight ? "오른쪽" : "왼쪽") 코스 보드")
            .accessibilityValue(result.map { "실제 도착 가로 \(Int(($0.x*100).rounded())), 세로 \(Int(($0.y*100).rounded())), \(ManualMatchRules.isStrike(x:$0.x,y:$0.y) ? "존 안" : "존 밖")" } ?? "도착 대기")
            .accessibilityIdentifier("pitchLocationBoard")
            .allowsHitTesting(false)
    }
}

// One code-drawn pixel asset shared by SpriteKit and SwiftUI; transparent corners keep it round.
@MainActor enum PixelBaseball {
    static let rows = ["....oooo....","..oowwwwoo..",".owrwwwwrwo.",".owwrwwrwwwo","owwwwrrwwwwo","owwwwwwwwwwo","owwwwwwwwwwo","owwwwrrwwwwo",".owwrwwrwwwo",".owrwwwwrwo.","..oossssoo..","....oooo...."]
    static let image: UIImage = {
        let format=UIGraphicsImageRendererFormat();format.scale=1;format.opaque=false
        return UIGraphicsImageRenderer(size:CGSize(width:12,height:12),format:format).image {renderer in
            let colors:[Character:UIColor] = ["o":UIColor(red:0.26,green:0.34,blue:0.39,alpha:1),"w":UIColor(red:0.98,green:0.98,blue:0.93,alpha:1),"r":UIColor(red:0.78,green:0.24,blue:0.22,alpha:1),"s":UIColor(red:0.72,green:0.78,blue:0.78,alpha:1)]
            for (y,row) in rows.enumerated() {for (x,key) in row.enumerated() {
                guard let color=colors[key] else {continue};renderer.cgContext.setFillColor(color.cgColor)
                renderer.cgContext.fill(CGRect(x:x,y:y,width:1,height:1))
            }}
        }
    }()
    static let texture: SKTexture = {let t=SKTexture(image:image);t.filteringMode = .nearest;return t}()
    // Keep the pitch location visible when the closed mitt moves away.
    static let location: SKTexture = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let ring = UIGraphicsImageRenderer(size: CGSize(width: 12, height: 12), format: format).image { renderer in
            let context = renderer.cgContext
            let path = CGRect(x: 2, y: 2, width: 8, height: 8)
            context.setLineWidth(3)
            context.setStrokeColor(UIColor.black.withAlphaComponent(0.52).cgColor)
            context.strokeEllipse(in: path)
            context.setLineWidth(1.5)
            context.setStrokeColor(UIColor.white.withAlphaComponent(0.86).cgColor)
            context.strokeEllipse(in: path)
        }
        let texture = SKTexture(image: ring)
        texture.filteringMode = .nearest
        return texture
    }()
    static func draw(in context: GraphicsContext, at point: CGPoint, diameter: CGFloat) {
        let transform=context.transform
        let scaleX=hypot(transform.a,transform.b),scaleY=hypot(transform.c,transform.d)
        let height=scaleY > 0 ? diameter*scaleX/scaleY:diameter
        context.draw(Image(uiImage:image).interpolation(.none),in:CGRect(x:point.x-diameter/2,y:point.y-height/2,width:diameter,height:height))
    }
}

// Presentation version 1 is fixed for persisted home-run inputs; no result or reward mutation here.
enum HomeRunPresentation {
    enum Stage: Int, CaseIterable {
        case flight, fence, rounding, confirmed

        var title: String {
            switch self {
            case .flight: "타구 비행"
            case .fence: "담장 통과"
            case .rounding: "주자 일주"
            case .confirmed: "득점 확정"
            }
        }
    }

    static let fenceDuration = 1.1

    static func stage(_ event: MatchHomeRun, time: Double, finished: Bool) -> Stage {
        if finished { return .confirmed }
        if time < event.flight { return .flight }
        if time < event.flight + fenceDuration { return .fence }
        return .rounding
    }

    static func resultFrame(size: CGSize) -> CGRect {
        CGRect(x: size.width * 0.175, y: size.height * (size.height>size.width ? 0.38:0.269),
               width: size.width * 0.65, height: max(46, min(64, size.width * 0.156)))
    }

    static func ballPoint(_ event:MatchHomeRun,time:Double,size:CGSize) -> CGPoint {
        let world=event.ball(at:time),point=InplayFieldProjection.point(world,size:size)
        let beyond=max(0,min(1,(hypot(world.x,world.y)-65)/max(1,Double(event.distance)-65)))
        return CGPoint(x:point.x,y:point.y-event.height(at:time)*size.height*0.003-beyond*size.height*0.11)
    }
    static func sourcePoint(_ event:MatchHomeRun,time:Double,origin:CGPoint,size:CGSize) -> CGPoint {
        let start=ballPoint(event,time:0,size:size),point=ballPoint(event,time:max(0,time),size:size)
        return CGPoint(x:origin.x+(point.x-start.x)/size.width,y:origin.y+(point.y-start.y)/size.height)
    }
    static func time(_ event:MatchHomeRun,elapsed:Double,reduced:Bool) -> Double {
        let t=max(0,min(event.duration,elapsed))
        guard reduced else {return t}
        let moments:[Double]=[0,event.flight/2,event.flight,event.duration]+event.runners.flatMap {$0.nodes.map(\.at)}
        return moments.filter {$0<=t}.max() ?? 0
    }
    static func runner(_ runner:DetailedRunner,time:Double,reduced:Bool) -> (FieldPoint,FieldSpriteMotion) {
        let sample=FieldSpriteAnimation.homeRunRunner(runner,time:time,reduced:reduced)
        return (sample.point,sample.motion)
    }
}

struct HomeRunReplayBoard:View {
    let event:MatchHomeRun
    let appearance:PlayerAppearance
    var jerseyNumber=1
    var ownPosition:String?=nil
    var throwingHand="right"
    var ownTeamFielding=false
    var cast = InplayCast()
    var stadium:StadiumIdentity = .legacy
    var scoreText="IN PLAY"
    var handoff:FieldContactHandoff?=nil
    var animated=true
    var previewTime:Double?=nil
    var reduceMotionOverride:Bool?=nil
    var playbackMode:FieldPlaybackMode = .system
    var preparesMotion=false
    var preparation:FieldReplayPreparation?=nil
    var playsSound=false
    var canvasWidth: CGFloat? = nil
    var layout:InplayFieldLayout = .wide
    var fillsAvailableHeight=false
    var replayScoreboard: PlayerInplayScoreboard? = nil
    var cameraMode: InplayFairCamera = .fixed
    var onFieldReady: @MainActor () -> Void = {}
    var onProgress:@MainActor (Double) -> Void = { _ in }
    var onResolved:@MainActor () -> Void = {}
    var complete:@MainActor () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var systemReduced
    @Environment(\.accessibilityDimFlashingLights) private var dimFlashingLights
    @Environment(\.dynamicTypeSize) private var typeSize
    private var reduced:Bool {playbackMode.reducesMovement(system:systemReduced)}
    private var replay:InplayReplay {.homeRun(event)}
    private var effectsReduced:Bool {dimFlashingLights || (reduceMotionOverride ?? (systemReduced || reduced))}
    @State private var scene:InplayFieldScene?
    @State private var prepared:FieldRasterArt.Prepared?
    @State private var preparationDelay=0.0
    @State private var start:Double?
    @State private var resolved=false
    @State private var scoreboardOverride: Bool?
    private var sprites:FieldReplaySprites {FieldReplaySprites(appearance:appearance,jerseyNumber:jerseyNumber,ownPosition:ownPosition,throwingHand:throwingHand,ownTeamFielding:ownTeamFielding,cast:cast)}
    private var usesSpriteKit:Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-field-canvas-comparison") {return false}
        #endif
        return true
    }
    private var playbackHandoff:FieldContactHandoff? {handoff?.delayed(by:preparationDelay)}
    private var phaseDates:[Date] {
        guard let start else {return [.now]}
        let elapsed=playbackHandoff?.elapsed(at:start) ?? 0
        let origin=Date(timeIntervalSinceNow:start-ProcessInfo.processInfo.systemUptime)
        return Set(replay.phaseMoments).sorted().map { origin.addingTimeInterval(max(0, $0 - elapsed) + 0.001) }
    }
    var body:some View {
        Group {
            if usesSpriteKit {
                TimelineView(.explicit(phaseDates)) {_ in frame(now:ProcessInfo.processInfo.systemUptime)}
            } else {
                TimelineView(.animation(minimumInterval:reduced ? 0.15:1.0/30,paused:previewTime != nil || !animated || resolved || prepared == nil)) {_ in frame(now:ProcessInfo.processInfo.systemUptime)}
            }
        }
        .task(id:replay.eventID+(animated ? ":live":":still")) {
            let began=ProcessInfo.processInfo.systemUptime
            #if DEBUG
            MatchRenderMetrics.mark("requestBegin")
            #endif
            let images:FieldRasterArt.Prepared?
            if let preparation,preparation.eventID==replay.eventID,preparation.layout==layout {images=await preparation.images(for:replay.eventID)}
            else {
                guard let requests = await sprites.timelineRequests(for: replay, layout: layout,
                                                                     backupRoutes: replay.backupRoutes) else { return }
                images=await FieldRasterArt.prepare(requests)
            }
            #if DEBUG
            MatchRenderMetrics.mark("requestsReady")
            #endif
            guard let images,!Task.isCancelled else {return}
            #if DEBUG
            MatchRenderMetrics.mark("imagesReady")
            #endif
            if usesSpriteKit {
                let next = InplayFieldScene(replay: replay, sprites: sprites, prepared: images, scoreText: scoreText,
                                            stadium: stadium, layout: layout, hasInningBoard: replayScoreboard != nil)
                if playsSound,animated,previewTime == nil {
                    next.onHomeRunFenceCrossed={GameSound.shared.play(.crowd)}
                }
                #if DEBUG
                MatchRenderMetrics.mark("sceneCreated")
                #endif
                await next.preload()
                #if DEBUG
                MatchRenderMetrics.mark("texturesReady")
                #endif
                guard !Task.isCancelled else {return}
                let initialTime=replay.time(elapsed:handoff?.elapsed(at:began) ?? 0,reduced:reduced)
                next.display(time:initialTime,finished:false)
                scene=next
                #if DEBUG
                MatchRenderMetrics.mark("scenePublished")
                #endif
                if animated,previewTime == nil {
                    guard await next.waitForStartup(),!Task.isCancelled else {return}
                }
            }
            prepared=images;preparationDelay=ProcessInfo.processInfo.systemUptime-began
            #if DEBUG
            MatchRenderMetrics.motionPolicy=MatchRenderMetrics.MotionPolicy(effectiveReduced:reduced,effectsReduced:effectsReduced,swiftUIReduced:systemReduced,uiReduced:UIAccessibility.isReduceMotionEnabled,lowPower:ProcessInfo.processInfo.isLowPowerModeEnabled)
            MatchRenderMetrics.prepared(seconds:preparationDelay,images:images)
            #endif
            onFieldReady()
            start=ProcessInfo.processInfo.systemUptime;resolved=false
            scene?.setClock(start:start!,handoff:playbackHandoff,reduced:reduced)
            guard animated,previewTime == nil else {return}
            var elapsed=playbackHandoff?.elapsed(at:start!) ?? 0
            if event.review != nil {
                for moment in event.reviewDisplayTimes {
                    do {try await Task.sleep(for:.seconds(max(0,moment-elapsed)))} catch {return}
                    guard !Task.isCancelled else {return}
                    onProgress(moment);elapsed=max(elapsed,moment)
                }
            }
            do {try await Task.sleep(for:.seconds(max(0,replay.playbackSeconds-elapsed)))} catch {return}
            guard !Task.isCancelled else {return}
            resolved=true;onResolved()
            let receipt = DeliveryPresentation.receipt(reduced: effectsReduced, match: true)
            let hold = replayScoreboard?.timeline?.window.map { max(0, $0.end - replay.playbackSeconds + 0.35) } ?? 0
            do {try await Task.sleep(for: .seconds(max(receipt, hold)))} catch {return}
            if !Task.isCancelled {complete()}
        }
        .onDisappear {if playsSound {GameSound.shared.stop()}}
    }
    @ViewBuilder private func frame(now:Double) -> some View {
        let elapsed=FieldReplayPresentation.elapsed(start:start,handoff:playbackHandoff,now:now)
        let time=previewTime.map {max(0,min(event.duration,$0))} ?? (resolved || !animated ? event.duration:replay.time(elapsed:elapsed,reduced:reduced))
        let finished=previewTime.map {$0>=event.duration} ?? (resolved || !animated)
        let phaseTime = previewTime ?? (start == nil ? 0 : elapsed)
        let stage = HomeRunPresentation.stage(event, time: phaseTime, finished: finished)
        let fieldLabel = finished ? "홈런 · \(event.distance)m · \(event.runs)점" : "타구 비행과 주자 베이스 일주"
        let specialTitle = stage == .confirmed ? event.celebrationKind.title : nil
        VStack(spacing:8) {
            let statusLayout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
            statusLayout {
                Text(stage.title)
                    .font(stage == .flight ? .headline : .caption)
                    .foregroundStyle(stage == .flight ? GameTheme.boardInk : GameTheme.boardMuted)
                    .accessibilityIdentifier("homeRunPhase")
                if stage != .flight {
                    let team = ownTeamFielding ? "상대 팀" : "우리 팀"
                    Text(stage == .confirmed ? "\(team) 득점 · \(event.runs)점" : "\(team) 홈런")
                        .font(.subheadline.bold().monospacedDigit())
                        .foregroundStyle(ownTeamFielding ? ManagementTheme.Palette.error : GameTheme.gold)
                        .accessibilityIdentifier("homeRunScoringTeam")
                }
            }
            GeometryReader {geometry in
                if usesSpriteKit {
                    if let scene {InplayFieldSurface(scene:scene,scoreText:scoreText,finished:finished,reduced:reduced,effectsReduced:effectsReduced,previewTime:previewTime ?? (!animated ? event.duration:nil), cameraMode:cameraMode)}
                    else {InplayPreparationView(stadium:stadium,scoreText:scoreText,homeRun:true,layout:layout)}
                } else {
                    #if DEBUG
                    if fillsAvailableHeight {
                        InplayGraphicOverlay(layout:layout) {GeometryReader { fitted in legacyFrame(geometry:fitted,now:now,time:time,finished:finished) }}
                    } else {legacyFrame(geometry:geometry,now:now,time:time,finished:finished)}
                    #endif
                }
            }.modifier(InplayCanvasLayout(layout:layout,width:canvasWidth,fillsHeight:fillsAvailableHeight))
                .accessibilityElement(children:.ignore)
                .accessibilityLabel(specialTitle.map { "\($0) · \(fieldLabel)" } ?? fieldLabel)
                .accessibilityValue(finished ? "홈 도착 완료":"진행 \(Int(time/event.duration*100))%")
                .overlay {
                    // In the compact replay the fence marker shares space with the result banner.
                    if event.review != nil, time >= event.fenceCrossedAt,
                       cameraMode != .replay || stage == .flight || stage == .fence {
                        InplayGraphicOverlay(layout: layout) {
                            TimelineView(.animation(minimumInterval: 1.0 / 30,
                                paused: time >= event.flight + HomeRunPresentation.fenceDuration || finished || effectsReduced)) { _ in
                                MatchHomeRunRulingOverlay(event: event, time: time, camera: scene?.fieldTransform ?? .identity,
                                                         fieldSize: layout.sceneSize)
                            }
                        }
                    }
                }
                .accessibilityIdentifier("homeRunCanvas").id("fieldGraphic")
                .overlay {
                    if resolved, animated, previewTime == nil, !effectsReduced,
                       let reaction = InplayReaction.homeRun(event, cast: cast) {
                        CareerReactionPlayback(reaction: reaction).id(event.eventID)
                    }
                }
                .overlay {
                    if let replayScoreboard {
                        InplayGraphicOverlay(layout: layout, interactive: true) {
                            GeometryReader { field in
                                PlayerInplayScoreboardOverlay(scoreboard: replayScoreboard, stadium: stadium, size: field.size,
                                    origin: start.map { playbackHandoff?.startedAt ?? $0 },
                                    fixedTime: previewTime ?? (animated ? nil : event.duration),
                                    resolved: finished, homeRun: true, manual: $scoreboardOverride)
                                    .environment(scene?.boardCamera)
                            }
                        }
                    }
                }
            progress(for: stage)
        }.padding(4).background(GameTheme.board).overlay(Rectangle().strokeBorder(GameTheme.boardLine,lineWidth:2))
    }

    private func progress(for stage: HomeRunPresentation.Stage) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            switch stage {
            case .flight:
                Text("비거리 측정 중").font(.caption).foregroundStyle(GameTheme.boardMuted)
            case .fence:
                Text("비거리 \(event.distance)m").font(.caption.monospacedDigit()).foregroundStyle(GameTheme.boardInk)
            case .rounding:
                Text("주자 \(event.runners.count)명").font(.caption.monospacedDigit()).foregroundStyle(GameTheme.boardInk)
            case .confirmed:
                Text("\(ownTeamFielding ? "상대 팀" : "우리 팀") \(event.runs)점 · 비거리 \(event.distance)m")
                    .font(.caption.bold().monospacedDigit()).foregroundStyle(GameTheme.gold)
                    .accessibilityIdentifier("homeRunCelebration")
            }
            if !typeSize.isAccessibilitySize {
                HStack(alignment: .top, spacing: 4) {
                    ForEach(HomeRunPresentation.Stage.allCases, id: \.rawValue) { step in
                        VStack(alignment: .leading, spacing: 4) {
                            Rectangle().fill(step.rawValue <= stage.rawValue ? GameTheme.gold : GameTheme.boardLine)
                                .frame(height: 2)
                            Text(step.title).font(.caption2.weight(step == stage ? .bold : .regular))
                                .foregroundStyle(step == stage ? GameTheme.gold : GameTheme.boardMuted)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GameTheme.boardPanel)
    }
    #if DEBUG
    private func legacyFrame(geometry:GeometryProxy,now:Double,time:Double,finished:Bool) -> some View {
        Canvas {context,size in
                        #if DEBUG
                        let measuredAt=MatchRenderMetrics.begin()
                        defer {MatchRenderMetrics.end("homeRun",started:measuredAt)}
                        #endif
                        if preparesMotion && prepared == nil && previewTime == nil {
                            let board=InplayStadiumArt.draw(in:context,size:size,stadium:stadium)
                            if let board {InplayStadiumArt.drawScore(scoreText,in:context,size:size,board:board,homeRun:true)}
                        context.draw(Text("선수 모션 준비 중").font(.headline.monospaced()).foregroundStyle(GameTheme.paper),at:CGPoint(x:size.width/2,y:size.height/2));return
                        }
                        var context=context
                        if let handoff=playbackHandoff {
                            let cut=max(0,min(event.duration,handoff.cutAt-handoff.startedAt))
                            let offset=FieldContactPresentation.cameraOffset(handoff,fieldPoint:HomeRunPresentation.ballPoint(event,time:cut,size:size),canvas:geometry.frame(in:.global),now:now,reduced:effectsReduced)
                            context.clip(to:Path(CGRect(origin:.zero,size:size)));context.translateBy(x:offset.x,y:offset.y)
                        }
                        let board=InplayStadiumArt.draw(in:context,size:size,stadium:stadium)
                        let ownKit=appearance.uniformColor,opponent=appearance.opponentUniformColor
                        let actors=sprites.actors(event,time:time,reduced:reduced)
                        for actor in actors.sorted(by:{$0.point.y>$1.point.y}) {
                            if sprites.drawHitRun(actor, in: context, size: size) { continue }
                            let (p,motion,own,teamOwn,number,kind)=(actor.point,actor.motion,actor.own,actor.teamOwn,actor.number,actor.kind)
                            _=FieldRasterArt.draw(in:context,at:InplayFieldProjection.point(p,size:size),scale:InplayFieldProjection.actorScale(p,size:size),motion:InplayFieldProjection.motion(motion,at:p,size:size),kind:kind,
                                kit:teamOwn ? ownKit:opponent,skin:actor.colors.skin,
                                hair:actor.colors.hair,number:number,left:own && throwingHand == "left",selected:own,out:false,style:teamOwn ? appearance.uniformStyle:appearance.opponentUniformStyle,prepared:prepared,cut:actor.colors.cut)
                        }
                        InplayStadiumArt.drawScore(scoreText,in:context,size:size,board:board,homeRun:true)
                        if time<=event.flight {
                            let p=HomeRunPresentation.ballPoint(event,time:time,size:size)
                            InplayBallLook.frame(.homeRun(event), at: time, size: size, ball: p, actors: actors,
                                                 leftIndex: nil, swingLeft: nil, reduced: effectsReduced)
                                .draw(in: context, at: p)
                        }
                        if finished {
                            let banner = HomeRunPresentation.resultFrame(size: size)
                            context.fill(Path(banner),with:.color(GameTheme.navy.opacity(0.97)))
                            context.stroke(Path(banner),with:.color(GameTheme.gold),lineWidth:1)
                            context.draw(Text(event.resultTitle).font(.system(size: max(16, min(22, size.width * 0.055)), weight: .bold, design: .monospaced)).foregroundStyle(GameTheme.gold),at:CGPoint(x:banner.midX,y:banner.minY+banner.height*0.36))
                            context.draw(Text(event.resultDistance).font(.system(size:13,weight:.bold,design:.monospaced)).foregroundStyle(GameTheme.paper),at:CGPoint(x:banner.midX,y:banner.minY+banner.height*0.75))
                        }
                    }
    }
    #endif
}

private struct InplayPreparationView:View {
    let stadium:StadiumIdentity
    let scoreText:String
    let homeRun:Bool
    var layout:InplayFieldLayout = .wide
    var body:some View {
        ZStack {
            if layout == .portrait,let image=InplayStadiumArt.backgroundImage(for:stadium,layout:layout) {
                Image(uiImage:image).resizable().interpolation(.none)
            } else if stadium.backdrop != nil {
                Canvas {context,size in
                    let board=InplayStadiumArt.draw(in:context,size:size,stadium:stadium)
                    InplayStadiumArt.drawScore(scoreText,in:context,size:size,board:board,homeRun:homeRun)
                }
            } else if let image=InplayStadiumArt.backgroundImage(for:stadium) {
                Image(uiImage:image).resizable().interpolation(.none).scaledToFit()
            }
            Text("선수 모션 준비 중").font(.headline.monospaced()).foregroundStyle(GameTheme.paper).padding(8).background(GameTheme.navy)
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
}

#if DEBUG
/// Tracks NSCache-owned pixel costs, not process/GPU memory. NSCache limits are advisory.
final class FieldCacheMetrics:NSObject,NSCacheDelegate,@unchecked Sendable {
    struct Snapshot:Codable {let hits:Int;let misses:Int;let entries:Int;let bytes:Int;let peakBytes:Int;let generatedBytes:Int;let evictions:Int}
    private let lock=NSLock()
    private var live:[ObjectIdentifier:Int]=[:]
    private var hits=0,misses=0,bytes=0,peak=0,generated=0,evictions=0
    func hit() {lock.withLock {hits+=1}}
    func miss() {lock.withLock {misses+=1}}
    func insert(_ image:UIImage,cost:Int) {
        lock.withLock {live[ObjectIdentifier(image)]=cost;bytes+=cost;generated+=cost;peak=max(peak,bytes)}
    }
    func cache(_ cache:NSCache<AnyObject,AnyObject>,willEvictObject object:Any) {
        lock.withLock {if let cost=live.removeValue(forKey:ObjectIdentifier(object as AnyObject)) {bytes-=cost;evictions+=1}}
    }
    func reset() {lock.withLock {live=[:];hits=0;misses=0;bytes=0;peak=0;generated=0;evictions=0}}
    var snapshot:Snapshot {lock.withLock {Snapshot(hits:hits,misses:misses,entries:live.count,bytes:bytes,peakBytes:peak,generatedBytes:generated,evictions:evictions)}}
}
@MainActor enum MatchRenderMetrics {
    struct Environment:Codable {
        let thermalState:Int
        let lowPower:Bool
        init() {thermalState=ProcessInfo.processInfo.thermalState.rawValue;lowPower=ProcessInfo.processInfo.isLowPowerModeEnabled}
    }
    private static var environmentStart=Environment()
    struct Frame:Codable {let kind:String;let at:Double;let milliseconds:Double;var playbackTime:Double?=nil}
    struct Lifecycle:Codable {let name:String;let at:Double}
    static var lifecycle:[Lifecycle]=[]
    private static let startupLog=OSLog(subsystem:"dev.bm.career.rendering",category:"PointsOfInterest")
    static func mark(_ name:String) {
        guard enabled else {return}
        if lifecycle.count<256 {lifecycle.append(Lifecycle(name:name,at:ProcessInfo.processInfo.systemUptime))}
        os_signpost(.event,log:startupLog,name:"InplayStartup","%{public}@",name as NSString)
    }
    struct Preparation:Codable {let endedAt:Double;let seconds:Double;let images:Int;let bytes:Int}
    struct Memory:Codable {let at:Double;let bytes:UInt64}
    static var memory:[Memory]=[]
    static func footprint()->UInt64? {
        var info=task_vm_info_data_t(),count=mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size/MemoryLayout<integer_t>.size)
        let result=withUnsafeMutablePointer(to:&info) {pointer in
            pointer.withMemoryRebound(to:integer_t.self,capacity:Int(count)) {task_info(mach_task_self_,task_flavor_t(TASK_VM_INFO),$0,&count)}
        }
        return result == KERN_SUCCESS ? info.phys_footprint:nil
    }
    private static func sampleMemory(force:Bool=false) {
        let now=ProcessInfo.processInfo.systemUptime
        guard force || now-(memory.last?.at ?? 0)>=3 else {return}
        if let bytes=footprint() {memory.append(Memory(at:now,bytes:bytes))}
    }
    static var preparations:[Preparation]=[]
    static var preparedHits=0,preparedMisses=0
    static var spriteTextureCount=0,spriteTextureSwaps=0,spriteFallbacks=0
    struct Cadence:Codable {let at:Double;let requested:Int;let scene:String;let time:Double}
    static var cadence:[Cadence]=[]
    static func recordCadence(_ fps:Int,scene:InplayFieldScene) {
        guard enabled else {return}
        cadence.append(Cadence(at:ProcessInfo.processInfo.systemUptime,requested:fps,scene:String(describing:ObjectIdentifier(scene)),time:scene.displayedTime))
        mark("cadence.request.\(fps)")
    }
    struct MotionPolicy:Codable {let effectiveReduced:Bool;let effectsReduced:Bool;let swiftUIReduced:Bool;let uiReduced:Bool;let lowPower:Bool}
    static var motionPolicy:MotionPolicy?
    static var enabled=false
    static var bodyEvaluations:[String:Int]=[:]
    static func bodyEvaluated(_ name:String) {if enabled {bodyEvaluations[name,default:0]+=1}}
    static func prepared(seconds:Double,images:FieldRasterArt.Prepared) {
        guard enabled else {return}
        preparations.append(Preparation(endedAt:ProcessInfo.processInfo.systemUptime,seconds:seconds,images:images.images.count,bytes:images.bytes))
    }
    private static var exportIndex=0
    static func exportLive(role:String) {
        guard enabled else {return}
        struct Report:Encodable {let role:String;let lifecycle:[Lifecycle];let motionPolicy:MotionPolicy?;let preparations:[Preparation];let frames:[Frame];let cadence:[Cadence];let memory:[Memory];let preparedHits:Int;let preparedMisses:Int;let spriteTextureCount:Int;let spriteTextureSwaps:Int;let spriteFallbacks:Int;let bodyEvaluations:[String:Int];let environmentStart:Environment;let environmentEnd:Environment;let drawable:MatchDrawableProbe.Snapshot}
        sampleMemory(force:true)
        let report=Report(role:role,lifecycle:lifecycle,motionPolicy:motionPolicy,preparations:preparations,frames:frames,cadence:cadence,memory:memory,preparedHits:preparedHits,preparedMisses:preparedMisses,spriteTextureCount:spriteTextureCount,spriteTextureSwaps:spriteTextureSwaps,spriteFallbacks:spriteFallbacks,bodyEvaluations:bodyEvaluations,environmentStart:environmentStart,environmentEnd:Environment(),drawable:MatchDrawableProbe.shared.snapshot())
        exportIndex+=1
        if let data=try? JSONEncoder().encode(report) {
            try? data.write(to:FileManager.default.temporaryDirectory.appending(path:"match-live-\(role)-\(exportIndex).json"),options:.atomic)
        }
    }
    private(set) static var frames:[Frame]=[]
    static func begin() -> Double? {enabled ? ProcessInfo.processInfo.systemUptime:nil}
    static func end(_ kind:String,started:Double?,playbackTime:Double?=nil) {
        guard enabled,let started else {return}
        sampleMemory()
        guard frames.count<12_000 else {return}
        frames.append(Frame(kind:kind,at:started,milliseconds:(ProcessInfo.processInfo.systemUptime-started)*1000,playbackTime:playbackTime))
    }
    static func reset() {MatchDrawableProbe.shared.reset();environmentStart=Environment();bodyEvaluations=[:];cadence=[];lifecycle=[];motionPolicy=nil;frames=[];preparations=[];preparedHits=0;preparedMisses=0;spriteTextureCount=0;spriteTextureSwaps=0;spriteFallbacks=0;memory=[];sampleMemory(force:true)}
}
#endif

// Rendering input only. All positions/times/results belong to the saved simulation.
@MainActor enum InplayReplay {
    case field(MatchDetailedPlay), homeRun(MatchHomeRun)
    var backupRoutes: [Int: FieldBackupRoutes.Route] {
        if case .field(let play) = self, play.pitchEvent == nil && play.runningEvent == nil, play.review?.ruling.map({$0.kind != .fairBase}) != true { return FieldBackupRoutes.make(play) }
        return [:]
    }
    var eventID:String {switch self {case .field(let p):p.eventID;case .homeRun(let h):h.eventID}}
    var duration:Double {switch self {case .field(let p):p.duration;case .homeRun(let h):h.duration}}
    var playbackSeconds:Double {switch self {case .field: max(3,duration);case .homeRun:duration}}
    var phaseMoments:[Double] {
        switch self {
        case .field(let p):FieldReplayPhaseSchedule.moments(p)
        case .homeRun(let h):[0, h.flight, min(h.duration, h.flight + HomeRunPresentation.fenceDuration), h.duration] + (h.review != nil ? h.reviewDisplayTimes:[])
        }
    }
    func time(elapsed:Double,reduced:Bool) -> Double {
        switch self {
        case .field(let p):FieldReplayPresentation.time(p,elapsed:elapsed,reduced:reduced,animated:true)
        case .homeRun(let h):HomeRunPresentation.time(h,elapsed:elapsed,reduced:reduced)
        }
    }
    typealias ActorSampler = @MainActor (_ time: Double, _ reduced: Bool, _ finished: Bool) -> [FieldReplaySprites.Actor]

    // Only immutable inputs are shared across samples. Pose, clock and accessibility policy stay frame-local.
    func actorSampler(_ sprites: FieldReplaySprites, backupRoutes: [Int: FieldBackupRoutes.Route]) -> ActorSampler {
        switch self {
        case .field(let play): sprites.sampler(for: play, routes: backupRoutes)
        case .homeRun(let event): sprites.sampler(for: event)
        }
    }

    func actors(_ sprites:FieldReplaySprites,time:Double,reduced:Bool,finished:Bool,backupRoutes:[Int:FieldBackupRoutes.Route]? = nil) -> [FieldReplaySprites.Actor] {
        switch self {
        case .field(let p):sprites.actors(p,time:time,reduced:reduced,finished:finished,backupRoutes:backupRoutes)
        case .homeRun(let h):sprites.actors(h,time:time,reduced:reduced)
        }
    }
    func ballPoint(time:Double,size:CGSize,leftIndex:Int?, swingLeft: Bool? = nil) -> CGPoint {
        let raw: CGPoint
        let flight: Double
        switch self {
        case .field(let p):
            raw = FieldBallPresentation.point(p,time:time,size:size,leftIndex:leftIndex)
            flight = p.battedBall?.firstBounceAt ?? p.flight
        case .homeRun(let h):
            raw = HomeRunPresentation.ballPoint(h,time:time,size:size)
            flight = h.flight
        }
        // In the continuous spectator camera the pitch ends above home, at the bat.
        // Retire the screen offset before the first bounce or catch.
        let join = min(0.48, flight)
        guard let swingLeft, join > 0, time < join else { return raw }
        let tip = HitRunArt.fieldContact(left: swingLeft, size: size)
        let home = InplayFieldProjection.point(DetailedFieldRules.bases[0], size: size)
        let t = max(0, time / join)
        let weight = 1 - t * t * (3 - 2 * t)
        return CGPoint(x: raw.x + (tip.x - home.x) * weight, y: raw.y + (tip.y - home.y) * weight)
    }
}

// Finish mounting/render setup before starting the saved movement clock.
// Two settled frame intervals give initial rendering time to settle, not a GPU fence;
// a six-frame budget prevents a slow device from holding the start indefinitely.
struct InplayStartupReadiness {
    private(set) var frameCount=0
    private(set) var settledIntervals=0
    private(set) var isReady=false
    private var lastFrame:Double?
    mutating func observe(at time:Double) {
        guard !isReady else {return}
        if let lastFrame {settledIntervals = time>lastFrame && time-lastFrame<=1.0/20+0.000001 ? settledIntervals+1:0}
        lastFrame=time;frameCount+=1
        isReady=settledIntervals>=2 || frameCount>=6
    }
}

/// Top-left field coordinates. Only the saved play clock drives framing, including seeks and pauses.
enum InplayFairCamera {
    case fixed, live, replay

    private static func ease(_ amount: Double) -> Double {
        let t = min(1, max(0, amount))
        return t * t * (3 - 2 * t)
    }

    /// Translate only within the artwork. In live play keep the runners in the same shot as the ball.
    private static func frame(size: CGSize, focus: CGPoint, zoom: Double, keep: CGRect) -> CGAffineTransform {
        let scale = min(zoom, size.width / max(1, keep.width), size.height / max(1, keep.height))
        guard scale > 1 else { return .identity }
        func pan(_ length: CGFloat, _ target: CGFloat, _ near: CGFloat, _ far: CGFloat) -> CGFloat {
            let lower = max(length * (1 - scale), -near * scale)
            let upper = min(0, length - far * scale)
            let anchor = min(length, max(0, length / 2 + (target - length / 2) * 2.2))
            return min(0, max(length * (1 - scale), min(upper, max(lower, (1 - scale) * anchor))))
        }
        return CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
            tx: pan(size.width, focus.x, keep.minX, keep.maxX),
            ty: pan(size.height, focus.y, keep.minY, keep.maxY))
    }

    fileprivate static func playerBounds(_ foot: CGPoint) -> CGRect {
        CGRect(x: foot.x - 18, y: foot.y - 43, width: 36, height: 54)
    }

    /// Retain the contact across the transfer. The camera only follows a second throw that was recorded.
    private static func hold(_ time: Double, from start: Double, through end: Double,
                             lead: Double, tail: Double) -> Double {
        ease(1 + (time - start) / lead) * ease(1 + (end - time) / tail)
    }

    // Frame the receiving glove before the ball reaches it. Use only the
    // current leg, so the cutoff never pans straight through to home.
    private static func leadThrow(_ play: MatchDetailedPlay, time: Double, size: CGSize,
                                  focus: inout CGPoint, keep: inout CGRect) {
        guard play.misplay == nil, play.releaseAt > play.pickupAt,
              play.ballAt > play.releaseAt, time < play.ballAt + 0.26 else { return }
        let release: Double, receive: Double, start: Double, target: FieldPoint
        if let relay = play.relay, time < relay.receiveAt {
            start = play.pickupAt
            release = play.releaseAt
            receive = relay.receiveAt
            target = relay.point
        } else {
            start = play.relay?.receiveAt ?? play.pickupAt
            release = play.relay?.releaseAt ?? play.releaseAt
            receive = play.ballAt
            target = FieldNode.sample(play.ball, at: receive)
        }
        guard time > start, receive > release else { return }
        let foot = InplayFieldProjection.point(target, size: size)
        let next = CGPoint(x: foot.x, y: foot.y - 16)
        let open = ease((time - start) / max(0.24, release - start))
        let progress = ease((time - release) / (receive - release))
        let lead = open * (1 - progress) * 0.48
        let reserve = open * (1 - ease((time - receive) / 0.26))
        let window = playerBounds(foot)
        keep = keep.union(CGRect(x: focus.x + (window.minX - focus.x) * reserve,
                                 y: focus.y + (window.minY - focus.y) * reserve,
                                 width: window.width * reserve, height: window.height * reserve))
        focus.x += (next.x - focus.x) * lead
        focus.y += (next.y - focus.y) * lead
    }

    func homeRun(time: Double, flight: Double, size: CGSize, ball: CGPoint) -> CGAffineTransform {
        guard self != .fixed, time > 0.52, time < flight + 0.85 else { return .identity }
        let tracking = Self.ease((time - 0.52) / 1.05) * Self.ease((flight + 0.85 - time) / 0.85)
        var keep = CGRect(origin: ball, size: .zero).insetBy(dx: -10, dy: -10)
        // A runner disappearing after a score must not pull the camera away from the fence.
        for base in DetailedFieldRules.bases.prefix(4) {
            let foot = InplayFieldProjection.point(base, size: size)
            keep = keep.union(Self.playerBounds(foot))
        }
        // The waiting corner fielders stand outside the bases during a lap.
        // Reserve the cap and glove before panning toward either foul pole.
        for index in [2, 4] {
            let start = DetailedFieldRules.positions[index]
            let foot = InplayFieldProjection.point(start, size: size)
            let step = FieldSpriteMotion.waitingOffset(for: index)
            let scale = InplayFieldProjection.actorScale(start, size: size)
            let anchor = CGPoint(x: foot.x + step.x * scale, y: foot.y + step.y * scale)
            keep = keep.union(CGRect(origin: anchor, size: .zero).insetBy(dx: -14 * scale, dy: -4 * scale))
        }
        return Self.frame(size: size, focus: ball, zoom: 1 + 0.54 * tracking, keep: keep)
    }

    func field(_ play: MatchDetailedPlay, time: Double, end: Double, size: CGSize,
               ball: CGPoint, ground: CGPoint, defenseCoverage: CGRect = .null) -> CGAffineTransform {
        guard self != .fixed, time > 0.52, time < end,
              play.pitchEvent == nil, play.runningEvent == nil, play.special == nil,
              play.review?.ruling == nil, play.appeal == nil else { return .identity }
        let depth = hypot(play.landing.x, play.landing.y)
        let airborne = play.battedBall?.kind.airborne ?? (play.fly != nil)
        let outfield = depth > 48 && (airborne || play.relay != nil || depth > 72)
        let home = play.targetBase == 4 && play.targetRunner != nil && play.releaseAt < play.ballAt
        if self == .replay, let second = play.secondThrow {
            let weight = Self.hold(time, from: play.ballAt, through: second.controlAt, lead: 0.72, tail: 0.50)
            let pivot = InplayFieldProjection.point(DetailedFieldRules.bases[2], size: size)
            let first = InplayFieldProjection.point(DetailedFieldRules.bases[1], size: size)
            // Only the replay pans during a pivot. The live shot keeps the entire infield.
            let start = max(play.ballAt, second.releaseAt - 0.23)
            let move = Self.ease((time - start) / max(0.01, second.ballAt - start))
            let center = CGPoint(x: pivot.x + (first.x - pivot.x) * move, y: pivot.y + (first.y - pivot.y) * move)
            let keep = Self.playerBounds(pivot).union(Self.playerBounds(first))
                .union(CGRect(origin: ball, size: .zero).insetBy(dx: -10, dy: -10))
            let ramp = Self.ease((time - 0.52) / 0.6) * Self.ease((end - time) / 0.68)
            return Self.frame(size: size, focus: center, zoom: 1 + 0.68 * weight * ramp, keep: keep)
        }
        // A short pop has no outfield tracking window. Start on the arc, then
        // settle on the glove. Never sacrifice the runner or the landing spot.
        if airborne, !outfield, depth > 12, play.flight > 1.2, play.misplay == nil, play.secondThrow == nil {
            let landing = InplayFieldProjection.point(play.landing, size: size)
            let catchPoint = CGPoint(x: landing.x, y: landing.y - 18)
            let approach = Self.ease((time - play.pickupAt + 1.16) / 1.04)
            let weight = 0.22 + 0.72 * approach
            let center = CGPoint(x: ball.x + (catchPoint.x - ball.x) * weight,
                                 y: ball.y + (catchPoint.y - ball.y) * weight)
            let open = Self.ease((time - 0.52) / 0.94)
            let close = Self.ease((min(end, play.pickupAt + 0.63) - time) / 0.83)
            let zoom = (0.21 + 0.23 * approach) * (self == .live ? 1 : 1.45)
            var keep = Self.playerBounds(landing).union(CGRect(origin: ball, size: .zero).insetBy(dx: -16, dy: -16))
            // On a corner pop keep both lines visible, even if the batter
            // has not yet reached first and the opposite bag is unoccupied.
            for base in [1, 3] {
                keep = keep.union(Self.playerBounds(InplayFieldProjection.point(DetailedFieldRules.bases[base], size: size)))
            }
            for runner in play.runners {
                let point = FieldNode.sample(runner.nodes, at: time)
                keep = keep.union(Self.playerBounds(InplayFieldProjection.point(point, size: size)))
            }
            return Self.frame(size: size, focus: center, zoom: 1 + zoom * open * close, keep: keep)
        }
        guard outfield || (self == .replay && home) else { return .identity }

        // Let the contact handoff settle first. Open the shot for the throw, even on a relay.
        let start = Self.ease((time - 0.52) / 0.9)
        // A short force play may end only 0.4 s after the catch. Start pulling
        // back during the approach rather than dropping the full zoom in the last frames.
        let finish = Self.ease((end - time) / (self == .replay && home ? 0.76 : 0.40))
        let carry = outfield ? Self.ease((depth - 48) / 17) : 0
        let deep = Self.ease((depth - 85) / 19)
        let pickup = Self.ease((play.pickupAt + 0.45 - time) / 0.9)
        let flank = Self.ease((abs(play.landing.x) - 22) / 22)
        let flightZoom = carry * (0.18 + 0.27 * deep + 0.09 * flank)
        let throwZoom = 0.14 * max(carry, home ? Self.ease((time - play.releaseAt) / 0.65) : 0)
        var amount = flightZoom * pickup + throwZoom * (1 - pickup)
        var focus = CGPoint(x: ground.x, y: ground.y * 0.35 + ball.y * 0.65)
        var keep = CGRect(origin: ball, size: .zero).insetBy(dx: -10, dy: -10)
        if self == .live, outfield {
            // Ease toward the recorded catch before the throw, then leave space
            // for the cutoff man without a sudden shift at the release frame.
            let handoff = Self.hold(time, from: play.pickupAt, through: min(play.pickupAt + 0.18, play.releaseAt),
                                    lead: 1.05, tail: 0.86)
            let foot = InplayFieldProjection.point(play.landing, size: size)
            focus.x += (foot.x - focus.x) * handoff
            focus.y += (foot.y - 16 - focus.y) * handoff
            amount += 0.14 * handoff
            Self.leadThrow(play, time: time, size: size, focus: &focus, keep: &keep)
            keep = keep.union(defenseCoverage)
            if let relay = play.relay {
                let transfer = Self.hold(time, from: relay.receiveAt, through: relay.releaseAt, lead: 0.75, tail: 0.74)
                let cutoff = InplayFieldProjection.point(relay.point, size: size)
                focus.x += (cutoff.x - focus.x) * transfer
                focus.y += (cutoff.y - 16 - focus.y) * transfer
                amount += 0.12 * transfer
            }
        }
        if self == .replay {
            // A close-up belongs to an explicit replay, never to an automatic live result.
            if outfield {
                let transfer = min(0.18, max(0, play.releaseAt - play.pickupAt))
                let weight = Self.hold(time, from: play.pickupAt, through: play.pickupAt + transfer,
                                       lead: 1.0, tail: 0.96)
                let foot = InplayFieldProjection.point(play.landing, size: size)
                focus.x += (foot.x - focus.x) * weight
                focus.y += (foot.y - focus.y) * weight
                amount += (1.24 - amount) * weight
            }
            if let relay = play.relay {
                let weight = Self.hold(time, from: relay.receiveAt, through: relay.releaseAt, lead: 0.65, tail: 0.68)
                let handoff = InplayFieldProjection.point(relay.point, size: size)
                focus.x += (handoff.x - focus.x) * weight
                focus.y += (handoff.y - focus.y) * weight
                amount += (0.84 - amount) * weight
            }
            if home {
                let weight = Self.hold(time, from: play.ballAt, through: play.controlAt + 0.13,
                                       lead: 0.94, tail: 0.82)
                let plate = InplayFieldProjection.point(DetailedFieldRules.bases[0], size: size)
                focus.x += (plate.x - focus.x) * weight
                focus.y += (plate.y - focus.y) * weight
                amount += (1.0 - amount) * weight
            }
        }
        if outfield {
            keep = keep.union(CGRect(origin: ground, size: .zero).insetBy(dx: -9, dy: -9))
        }
        for runner in play.runners where self == .live ||
            (home && runner.from == play.targetRunner && time >= play.releaseAt) {
            let foot = InplayFieldProjection.point(FieldNode.sample(runner.nodes, at: time), size: size)
            // Let the catch close-up open out before the runner constrains the shot.
            let weight = self == .live ? 1 : Self.ease((time - play.releaseAt) / 0.30)
            let player = Self.playerBounds(foot)
            let bounds = CGRect(x: ball.x + (player.minX - ball.x) * weight,
                                y: ball.y + (player.minY - ball.y) * weight,
                                width: player.width * weight, height: player.height * weight)
            keep = keep.union(bounds)
        }
        return Self.frame(size: size, focus: focus, zoom: 1 + amount * start * finish, keep: keep)
    }
}

@MainActor final class InplayFieldScene:SKScene {
    static let fieldSize=CGSize(width:600,height:400)
    static func isOrdinaryGround(_ play:MatchDetailedPlay) -> Bool {
        play.runningEvent == nil && play.fly == nil && play.secondThrow == nil && play.relay == nil && play.misplay == nil && (play.battedBall == nil || play.battedBall?.kind == .ground)
    }
    @MainActor private final class ActorNode {
        let artwork = SKNode()
        let root=SKNode(),body=SKSpriteNode(),shadow=SKShapeNode(ellipseOf:CGSize(width:14,height:3)),selection=SKShapeNode(ellipseOf:CGSize(width:16,height:4))
        let dust=(0..<3).map {_ in SKSpriteNode(color:UIColor(red:0.76,green:0.60,blue:0.38,alpha:1),size:CGSize(width:2,height:1))}
        var textureID: FieldRasterArt.Request.TextureID?
        var pixelScale: InplayPixelScale?
        #if DEBUG
        let contact=SKShapeNode(circleOfRadius:3)
        #endif
        init() {
            shadow.fillColor=UIColor.black.withAlphaComponent(0.25);shadow.strokeColor = .clear;shadow.position.y = -0.5
            selection.fillColor = .clear;selection.strokeColor=UIColor(GameTheme.gold);selection.lineWidth=1
            shadow.zPosition = -3;selection.zPosition = -2
            root.addChild(artwork)
            artwork.addChild(shadow);artwork.addChild(selection)
            for node in dust {node.zPosition = -1;node.anchorPoint=CGPoint(x:0,y:1);artwork.addChild(node)}
            artwork.addChild(body)
            #if DEBUG
            contact.fillColor = .clear;contact.strokeColor=UIColor(GameTheme.gold);contact.lineWidth=1;contact.zPosition=3;contact.isHidden=true;root.addChild(contact)
            #endif
        }
    }
    private let replay:InplayReplay,sprites:FieldReplaySprites,prepared:FieldRasterArt.Prepared
    private let sampleActors: InplayReplay.ActorSampler
    private let homeRunFenceTime: Double?
    private let layout:InplayFieldLayout
    private let content=SKNode(),score=SKLabelNode(fontNamed:"Menlo-Bold")
    private let target=SKShapeNode(ellipseOf:CGSize(width:20,height:10))
    private let discardedBat = SKSpriteNode()
    private let ball=SKSpriteNode(texture:PixelBaseball.texture),ballShadow=SKShapeNode(ellipseOf:CGSize(width:6,height:2))
    private let rim = SKShapeNode(circleOfRadius: 1)
    private let halo = SKShapeNode(path: InplayBallLook.halo)
    private let haloEdge = SKShapeNode(path: InplayBallLook.halo)
    private let trail = (0..<4).map { _ in SKSpriteNode(color: UIColor(GameTheme.gold), size: .zero) }
    private let result=SKNode()
    private let hitSafe = SKNode()
    private let stadium:StadiumIdentity
    private let officialRecordLabel:String?
    private var venueScoreboard:InplayStadiumArt.Scoreboard?
    let boardCamera: InplayBoardCamera?
    private var boardBounds: CGRect = .zero
    var closeScore = false
    var parkBeats: [BallparkMotion.Beat] = []
    private var lastParkTime = 0.0
    private var crowds: [SKSpriteNode] = []
    private var stadiumDress:StadiumSceneDress?
    private var actors:[ActorNode]=[]
    private var textures: [String: InplaySpritePixels] = [:]
    private var started=0.0,handoff:FieldContactHandoff?
    private var cameraMode: InplayFairCamera = .fixed
    private var cameraStop: Double?
    private(set) var fieldTransform: CGAffineTransform = .identity
    var onHomeRunFenceCrossed: (@MainActor () -> Void)?
    private var fenceSignaled=false
    private var reduced=false,effectsReduced=false,finished=false
    private var previewTime:Double?
    private var startup=InplayStartupReadiness()
    private var startupWaiter:CheckedContinuation<Bool,Never>?
    func waitForStartup() async -> Bool {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {continuation.resume(returning:false)}
                else if startup.isReady {continuation.resume(returning:true)}
                else {startupWaiter=continuation}
            }
        } onCancel: {
            Task {@MainActor [weak self] in self?.cancelStartup()}
        }
    }
    private func cancelStartup() {startupWaiter?.resume(returning:false);startupWaiter=nil}
    override func didFinishUpdate() {
        #if DEBUG
        if diagnosticUpdates<=4 {MatchRenderMetrics.mark("frameEnd.\(diagnosticUpdates)")}
        #endif
        guard started == 0,startupWaiter != nil else {return}
        startup.observe(at:ProcessInfo.processInfo.systemUptime)
        if startup.isReady {
            #if DEBUG
            MatchRenderMetrics.mark(startup.settledIntervals>=2 ? "rendererReady.settled":"rendererReady.frameBudget")
            #endif
            startupWaiter?.resume(returning:true);startupWaiter=nil
        }
    }
    #if DEBUG
    private var showsContactPoints=false
    private var diagnosticUpdates=0
    override func didMove(to view:SKView) {
        MatchDrawableProbe.shared.register(view,surface:"field")
        MatchRenderMetrics.mark("sceneAttached")
    }
    func setContactPoints(_ value:Bool) {showsContactPoints=value;display(time:displayedTime,finished:finished)}
    #endif
    var canvasFrame:CGRect = .zero
    private var hasDisplayedFrame = false
    private(set) var displayedTime=0.0
    private(set) var textureChanges=0
    private(set) var fallbackTextures=0
    convenience init(play:MatchDetailedPlay,sprites:FieldReplaySprites,prepared:FieldRasterArt.Prepared,scoreText:String,stadium:StadiumIdentity = .legacy) {
        self.init(replay:.field(play),sprites:sprites,prepared:prepared,scoreText:scoreText,stadium:stadium)
    }
    convenience init(event:MatchHomeRun,sprites:FieldReplaySprites,prepared:FieldRasterArt.Prepared,scoreText:String,stadium:StadiumIdentity = .legacy) {
        self.init(replay:.homeRun(event),sprites:sprites,prepared:prepared,scoreText:scoreText,stadium:stadium)
    }
    init(replay:InplayReplay,sprites:FieldReplaySprites,prepared:FieldRasterArt.Prepared,scoreText:String,stadium:StadiumIdentity = .legacy,
         backupRoutes:[Int:FieldBackupRoutes.Route]? = nil, officialRecordLabel:String? = nil, layout:InplayFieldLayout = .wide,
         hasInningBoard: Bool = false) {
        let layout=InplayStadiumArt.layout(for:stadium,requested:layout)
        self.layout=layout
        self.replay=replay;self.sprites=sprites;self.prepared=prepared;self.stadium=stadium
        let routes = backupRoutes ?? replay.backupRoutes
        sampleActors = replay.actorSampler(sprites, backupRoutes: routes)
        if case .homeRun(let event) = replay { homeRunFenceTime = event.fenceCrossedAt }
        else { homeRunFenceTime = nil }
        self.officialRecordLabel = officialRecordLabel
        boardCamera = hasInningBoard ? InplayBoardCamera() : nil
        super.init(size:layout.sceneSize)
        scaleMode = .aspectFit;backgroundColor=UIColor(GameTheme.board);addChild(content)
        if let texture=InplayStadiumArt.backgroundTexture(for:stadium,layout:layout) {
            addBackdrop(texture,frame:CGRect(origin:.zero,size:size),depth:-1000,name:"inplay-field-base")
        }
        if !sprites.cast.fixtureKey.isEmpty {
            let light = BallparkAtmosphere(fixture: sprites.cast.fixtureKey, half: 0, close: false)
            let tint = SKSpriteNode(color: UIColor(Color(hex: light.color)), size: size)
            tint.position = CGPoint(x: size.width / 2, y: size.height / 2)
            tint.zPosition = -990
            tint.alpha = light.opacity
            content.addChild(tint)
        }
        venueScoreboard=InplayStadiumArt.scoreboard(stadium,in:size)
        let isHomeRun:Bool
        switch replay {case .field:isHomeRun=false;case .homeRun:isHomeRun=true}
        let scoreFrame=venueScoreboard?.frame ?? InplayStadiumArt.legacyScoreFrame(in:size,homeRun:isHomeRun)
        boardBounds = scoreFrame.insetBy(dx: -7, dy: -7)
        // 이닝표가 있는 경기에서는 홈런 문구도 전광판과 같은 고정 좌표계를 쓴다.
        let dress = StadiumSceneDress(stadium: stadium, size: size, camera: .field,
                                      hasVenueBackdrop: venueScoreboard != nil, scoreboardFrame: scoreFrame,
                                      bannerLayer: isHomeRun && hasInningBoard ? self : nil)
        dress.zPosition = 10;content.addChild(dress);stadiumDress=dress
        if case .field = replay {
            let w = min(scoreFrame.minX, size.width - scoreFrame.maxX) - 10
            if w > 20 {
                for x in [w / 2, size.width - w / 2] {
                    let crowd = SKSpriteNode()
                    crowd.size = CGSize(width: w, height: w * 36 / 224)
                    crowd.position = convertPoint(CGPoint(x: x, y: scoreFrame.midY))
                    crowd.zPosition = 11
                    crowd.isHidden = true
                    content.addChild(crowd)
                    crowds.append(crowd)
                }
            }
        }
        if !hasInningBoard { installStandaloneBoard(frame: scoreFrame, text: scoreText) }
        target.strokeColor=UIColor(GameTheme.gold).withAlphaComponent(0.8);target.lineWidth=1;target.zPosition=2;content.addChild(target)
        for _ in sampleActors(0, false, false) {let node=ActorNode();actors.append(node);content.addChild(node.root)}
        discardedBat.zPosition = 850
        discardedBat.name = "releasedBat"
        discardedBat.anchorPoint = HitRunArt.pivot
        discardedBat.size = HitRunArt.rect(foot: .zero, scale: InplayFieldProjection.actorScale(DetailedFieldRules.bases[0], size: size)).size
        content.addChild(discardedBat)
        ballShadow.fillColor = .black
        ballShadow.strokeColor = .clear
        ballShadow.zPosition = 1900
        content.addChild(ballShadow)
        for node in trail {
            node.anchorPoint = CGPoint(x: 0, y: 0.5)
            node.zPosition = 1996
            content.addChild(node)
        }
        for node in [haloEdge, halo] {
            node.strokeColor = UIColor(node === halo ? GameTheme.gold : GameTheme.navy)
            node.lineWidth = node === halo ? 1.6 : 3
            node.lineCap = .round
            node.zPosition = node === halo ? 1998 : 1997
            content.addChild(node)
        }
        rim.fillColor = UIColor(GameTheme.navy)
        rim.strokeColor = .clear
        rim.zPosition = 1999
        content.addChild(rim)
        ball.zPosition=2000;content.addChild(ball);configureResult();result.name="finalPlayResult";result.zPosition=3000;result.isHidden=true;content.addChild(result)
        configureHitSafe()
    }
    required init?(coder:NSCoder) {fatalError("init(coder:) has not been implemented")}
    private func addBackdrop(_ texture:SKTexture,frame:CGRect,depth:CGFloat,name:String) {
        let backdrop=SKSpriteNode(texture:texture)
        backdrop.name=name;backdrop.position=convertPoint(CGPoint(x:frame.midX,y:frame.midY))
        backdrop.size=frame.size;backdrop.zPosition=depth;content.addChild(backdrop)
    }
    private func configureHitSafe() {
        guard case .field(let play) = replay, FieldReplayPresentation.confirmedHitLabel(play) != nil,
              let batter = play.runners.first(where: { $0.from == 0 }), !batter.out,
              (1...3).contains(batter.destination) else { return }
        let layout = FieldReplayPresentation.hitSafeLayout(base: batter.destination, size: size)
        let bag = SKShapeNode(ellipseOf: layout.bag.size)
        bag.position = convertPoint(CGPoint(x: layout.bag.midX, y: layout.bag.midY))
        bag.strokeColor = UIColor(GameTheme.growth)
        bag.lineWidth = 1.5
        hitSafe.addChild(bag)

        let connector = CGMutablePath()
        let first = batter.destination == 1
        connector.move(to: convertPoint(CGPoint(x: first ? layout.badge.maxX - 5 : layout.badge.minX + 5,
                                                y: layout.badge.maxY - 1)))
        connector.addLine(to: convertPoint(CGPoint(x: first ? layout.bag.minX + 2 : layout.bag.maxX - 2,
                                                    y: layout.bag.minY + 1)))
        let leader = SKShapeNode(path: connector)
        leader.strokeColor = UIColor(GameTheme.growth)
        hitSafe.addChild(leader)

        let panel = SKShapeNode(rectOf: layout.badge.size)
        panel.position = convertPoint(CGPoint(x: layout.badge.midX, y: layout.badge.midY))
        panel.fillColor = UIColor(GameTheme.boardPanel)
        panel.strokeColor = UIColor(GameTheme.growth)
        panel.zPosition = 1
        let title = SKLabelNode(fontNamed: "AppleSDGothicNeo-Bold")
        title.text = "세이프"
        title.fontSize = 14
        title.fontColor = UIColor(GameTheme.growth)
        title.verticalAlignmentMode = .center
        title.zPosition = 1
        panel.addChild(title)
        hitSafe.addChild(panel)
        hitSafe.name = "hitSafeArrival"
        hitSafe.zPosition = 2800
        hitSafe.isHidden = true
        content.addChild(hitSafe)
    }
    private func configureResult() {
        var frame:CGRect
        let title:String,detail:String?,home:Bool
        switch replay {
        case .field(let p):
            guard FieldReplayPresentation.confirmedHitLabel(p) == nil else { return }
            let doublePlay=p.secondThrow?.out == true
            detail=doublePlay ? "2루 아웃 → 1루 아웃" : FieldReplayPresentation.errorDetail(p,ownTeamFielding:sprites.ownTeamFielding ?? !p.ownBatter,officialRecordLabel:officialRecordLabel)
            frame = FieldReplayPresentation.resultFrame(p, size: size, detail: detail)
            title=doublePlay ? "DOUBLE PLAY · 병살" : FieldReplayPresentation.resultTitle(p,officialRecordLabel:officialRecordLabel);home=false
        case .homeRun(let h):
            frame = HomeRunPresentation.resultFrame(size: size)
            title = h.resultTitle
            detail = h.resultDistance
            home = true
        }
        let panel=SKShapeNode(rectOf:frame.size);panel.position=convertPoint(CGPoint(x:frame.midX,y:frame.midY));panel.fillColor=UIColor(Color(hex:stadium.panelColor));panel.strokeColor=UIColor(home ? GameTheme.gold:Color(hex:stadium.trimColor));panel.lineWidth=home ? 1:2;result.addChild(panel)
        let label=SKLabelNode(fontNamed:"Menlo-Bold");label.text=title;label.fontSize=home ? max(16,min(22,size.width*0.055)):18;label.fontColor=UIColor(home ? GameTheme.gold:GameTheme.paper);label.verticalAlignmentMode = .center
        if home { label.name = "home-run-result-title" }
        label.position=convertPoint(CGPoint(x:frame.midX,y:detail == nil ? frame.midY:frame.minY+(home ? frame.height*0.36:16)));label.zPosition=1;result.addChild(label)
        if let detail {
            let note=SKLabelNode(fontNamed:"Menlo-Bold");note.text=detail;note.fontSize=home ? 13:12;note.fontColor=UIColor(GameTheme.paper);note.verticalAlignmentMode = .center;note.numberOfLines=0;note.preferredMaxLayoutWidth=frame.width-12
            if home { note.name = "home-run-result-distance" }
            note.position=convertPoint(CGPoint(x:frame.midX,y:home ? frame.minY+frame.height*0.75:frame.minY+50));note.zPosition=1;result.addChild(note)
        }
    }
    func preload(displayTime: Double? = nil, finished: Bool? = nil) async {
        #if DEBUG
        MatchRenderMetrics.mark("scenePreload.begin")
        #endif
        for (key, image) in prepared.images { textures[key] = InplaySpritePixels(image) }
        let values = textures.values.map { $0.texture } + content.children.compactMap { ($0 as? SKSpriteNode)?.texture }
        #if DEBUG
        if MatchRenderMetrics.enabled {MatchRenderMetrics.spriteTextureCount=values.count}
        #endif
        await withCheckedContinuation {continuation in SKTexture.preload(values) {continuation.resume()}}
        display(time: displayTime ?? displayedTime, finished: finished ?? self.finished)
    }
    func setClock(start:Double,handoff:FieldContactHandoff?,reduced:Bool) {
        started=start;self.handoff=handoff;self.reduced=reduced
        #if DEBUG
        MatchRenderMetrics.mark("clockStarted")
        #endif
    }
    func setCamera(_ mode: InplayFairCamera, stop: Double? = nil) {
        guard mode != cameraMode || cameraStop != stop else { return }
        cameraMode = mode
        cameraStop = stop
        display(time: displayedTime, finished: finished)
    }
    func setReduced(_ value:Bool) {
        guard reduced != value else { return }
        reduced = value
        // A frozen replay only owns its saved poses. Let preload select its first time.
        guard hasDisplayedFrame else { return }
        display(time: displayedTime, finished: finished)
    }
    func setEffectsReduced(_ value:Bool) {
        guard effectsReduced != value else {return}
        effectsReduced=value
        if value {content.position = .zero;stadiumDress?.reduceEffects()}
        display(time:displayedTime,finished:finished)
    }
    private func installStandaloneBoard(frame scoreFrame: CGRect, text scoreText: String) {
        let scoreboard = SKNode()
        addChild(scoreboard)
        let board=SKShapeNode(rectOf:scoreFrame.size)
        board.name="inplay-scoreboard"
        board.position=convertPoint(CGPoint(x:scoreFrame.midX,y:scoreFrame.midY))
        board.fillColor=UIColor(venueScoreboard?.fill ?? Color(hex:stadium.theme.panel))
        board.strokeColor=UIColor(venueScoreboard?.trim ?? Color(hex:stadium.theme.trim))
        board.lineWidth=venueScoreboard == nil ? 2:1
        scoreboard.addChild(board)
        if let venueScoreboard {
            let name=SKLabelNode(fontNamed:"AppleSDGothicNeo-Bold")
            name.name=venueScoreboard.venue.logoAsset == nil ? "inplay-school-name":"inplay-club-name"
            name.text=venueScoreboard.venue.name
            name.fontSize=venueScoreboard.nameFontSize;name.fontColor=UIColor(GameTheme.paper);name.verticalAlignmentMode = .center
            name.position=convertPoint(venueScoreboard.namePosition);name.zPosition=1;scoreboard.addChild(name)
            if let asset=venueScoreboard.venue.logoAsset,let frame=venueScoreboard.logoFrame {
                let logo=SKSpriteNode(imageNamed:asset)
                logo.name="inplay-club-logo";logo.size=frame.size
                logo.texture?.filteringMode = .nearest
                logo.position=convertPoint(CGPoint(x:frame.midX,y:frame.midY));logo.zPosition=1;scoreboard.addChild(logo)
            }
            score.position=convertPoint(venueScoreboard.scorePosition)
        } else {
            score.position=board.position
        }
        score.name="inplay-score";score.fontSize=max(12,size.width*0.028);score.fontColor=UIColor(GameTheme.paper);score.verticalAlignmentMode = .center;score.zPosition=1;scoreboard.addChild(score);setScore(scoreText)
    }

    func setScore(_ text:String) {
        score.text=text
        if let venueScoreboard {score.fontSize=venueScoreboard.scoreFontSize(text)}
        else {
            let frame=InplayStadiumArt.legacyScoreFrame(in:size,homeRun:false)
            score.fontSize=min(frame.height*0.45,frame.width*0.9/CGFloat(max(1,text.count))*1.5)
        }
    }
    func setFinished(_ value:Bool) {finished=value;display(time:previewTime ?? (value ? replay.duration:displayedTime),finished:value)}
    func setPreviewTime(_ value:Double?) {
        previewTime=value
        if let value {display(time:max(0,min(replay.duration,value)),finished:finished || value>=replay.duration)}
    }
    private func convertPoint(_ point:CGPoint) -> CGPoint {CGPoint(x:point.x,y:size.height-point.y)}
    override func update(_ currentTime:TimeInterval) {
        #if DEBUG
        diagnosticUpdates+=1
        if diagnosticUpdates<=4 {MatchRenderMetrics.mark("update.\(diagnosticUpdates)")}
        #endif
        guard started>0,!finished,previewTime == nil else {return}
        #if DEBUG
        let measured=MatchRenderMetrics.begin()
        defer {MatchRenderMetrics.end(replay.metricKind,started:measured,playbackTime:displayedTime)}
        #endif
        let now=ProcessInfo.processInfo.systemUptime
        let elapsed=FieldReplayPresentation.elapsed(start:started,handoff:handoff,now:now)
        display(time:replay.time(elapsed:elapsed,reduced:reduced),finished:false)
        if !parkBeats.isEmpty {
            for beat in parkBeats where beat.crossed(from: lastParkTime, to: elapsed) {
                GameSound.shared.play(beat.sound)
            }
            lastParkTime = elapsed
        }
        emitHomeRunFeedbackIfNeeded(time:displayedTime)
        if let handoff, now < handoff.cutAt + FieldContactPresentation.cameraDuration,
           canvasFrame.width>0,canvasFrame.height>0 {
            let frame=layout.frame(in:canvasFrame.size),scale=frame.width/size.width
            let source=replay.ballPoint(time:max(0,handoff.cutAt-handoff.startedAt),size:size,leftIndex:leftIndex)
            let point=CGPoint(x:frame.minX+source.x*scale,y:frame.minY+source.y*scale)
            let offset=FieldContactPresentation.cameraOffset(handoff,fieldPoint:point,canvas:canvasFrame,now:now,reduced:effectsReduced)
            content.position=CGPoint(x:offset.x/scale,y:-offset.y/scale)
        }
    }
    func emitHomeRunFeedbackIfNeeded(time:Double) {
        guard started>0,previewTime == nil,!finished,!fenceSignaled,
              case .homeRun(let event)=replay,time>=event.flight else {return}
        fenceSignaled=true;onHomeRunFenceCrossed?()
    }
    private var leftIndex:Int? {
        guard case .field(let play)=replay,sprites.throwingHand == "left",sprites.ownTeamFielding ?? !play.ownBatter else {return nil}
        return play.fielders.indices.first {index in sprites.ownPosition.map {DetailedFieldRules.names[index] == $0} ?? (play.ownDefense && index == play.fielder)}
    }
    func display(time:Double,finished:Bool) {
        hasDisplayedFrame = true
        displayedTime=time
        if case .field(let play) = replay {
            let moving = closeScore && !effectsReduced && !reduced && !finished && time > 0 && play.pickupAt > 0
            for (index, crowd) in crowds.enumerated() {
                crowd.isHidden = !moving
                if moving {
                    crowd.alpha = min(1, time * 5, max(0, play.duration - time) * 5)
                    let phase = min(1, time / play.pickupAt)
                    let wave = play.half >= 12 ? 1 - abs(1 - 2 * phase) : phase
                    if let team = index == 0 ? sprites.cast.visitingClub : stadium.key {
                        crowd.texture = StandArt.frame(.flags, wave, team: team)?.texture
                    } else {
                        BallparkArt.pose(crowd, .flags, wave)
                    }
                }
            }
        }
        let samples = sampleActors(time, reduced, finished)
        let ballVisible:Bool
        switch replay {
        case .field(let play):
            let targetBase=time >= (play.secondThrow?.releaseAt ?? .infinity) ? 1:play.targetBase
            let safeBase = FieldReplayPresentation.hitSafeBase(play, time: time, finished: finished)
            hitSafe.isHidden = safeBase == nil
            target.isHidden=time<play.pickupAt || play.releaseAt<=play.pickupAt || safeBase == targetBase
            target.position=convertPoint(InplayFieldProjection.point(DetailedFieldRules.bases[targetBase],size:size))
            ballVisible=play.pitchEvent?.kind != .hitByPitch
        case .homeRun(let event):
            target.isHidden=true
            ballVisible=time<=event.flight
            if time >= event.flight || finished {
                stadiumDress?.celebrate(.homeRun, reduced: effectsReduced || previewTime != nil,
                                        homeRunStyle: event.celebrationKind, resultConfirmed: finished)
            }
        }
        let swingLeft = sprites.swingContact(reduced: reduced)
        ball.isHidden = !ballVisible
        let point = replay.ballPoint(time: time, size: size, leftIndex: leftIndex, swingLeft: swingLeft)
        ball.position = convertPoint(point)
        let look = InplayBallLook.frame(replay, at: time, size: size, ball: point, actors: samples,
                                        leftIndex: leftIndex, swingLeft: swingLeft,
                                        reduced: effectsReduced || reduced || finished || !ballVisible,
                                        homeRunFenceTime: homeRunFenceTime)
        updateBall(look)
        updateCamera(at: time, ball: point, actors: samples, finished: finished)
        updateActors(samples)
        result.isHidden = !finished || result.children.isEmpty
        if finished, case .field(let play) = replay, play.secondThrow?.out == true {
            stadiumDress?.celebrate(.doublePlay, reduced: effectsReduced)
        }
    }
    private func updateCamera(at time: Double, ball: CGPoint, actors: [FieldReplaySprites.Actor], finished: Bool) {
        let mode: InplayFairCamera = finished || reduced || effectsReduced ? .fixed : cameraMode
        switch replay {
        case .field(let play):
            // The live throw includes the pitcher backing up home. Reuse the
            // displayed defensive routes, even when seeking past the catch.
            var coverage = CGRect.null
            let throwHome = play.targetBase == 4 && play.targetRunner != nil && play.ballAt > play.releaseAt
            if mode == .live, play.relay != nil || throwHome {
                for fielder in actors.prefix(9) {
                    let foot = InplayFieldProjection.point(fielder.point, size: size)
                    coverage = coverage.union(InplayFairCamera.playerBounds(foot))
                }
            }
            fieldTransform = mode.field(play, time: time, end: cameraStop ?? play.duration,
                                        size: size, ball: ball, ground: convertPoint(ballShadow.position),
                                        defenseCoverage: coverage)
        case .homeRun(let event):
            fieldTransform = mode.homeRun(time: time, flight: event.flight, size: size, ball: ball)
        }
        // 공과 원화 슬롯은 같은 카메라를 따르므로 둘의 교차는 변환 전 좌표로 확인한다.
        let crosses = mode != .fixed && !self.ball.isHidden && boardBounds.contains(ball)
        boardCamera?.update(fieldTransform, size: size, crossing: crosses)
        content.setScale(fieldTransform.a)
        // SpriteKit measures y from the bottom, whereas the projection measures it from the top.
        content.position = CGPoint(x: fieldTransform.tx, y: size.height * (1 - fieldTransform.d) - fieldTransform.ty)
    }
    private func updateBall(_ look: InplayBallLook) {
        ball.size = CGSize(width: look.diameter, height: look.diameter)
        ballShadow.position = convertPoint(look.ground)
        ballShadow.isHidden = ball.isHidden || look.shadow <= 0
        ballShadow.alpha = look.shadow
        ballShadow.setScale(look.diameter / 6)
        ball.alpha = look.ballOpacity
        rim.alpha = look.ballOpacity
        let radius = look.rimRadius
        rim.position = ball.position
        rim.isHidden = ball.isHidden
        rim.setScale(radius)
        for node in [haloEdge, halo] {
            node.position = ball.position
            node.isHidden = look.arc <= 0
            node.alpha = look.arc
            node.setScale((radius + 2.2) / 7)
            node.yScale = -node.xScale
        }
        for (index, node) in trail.enumerated() {
            node.isHidden = index >= look.strokes.count
            guard !node.isHidden else { continue }
            let line = look.strokes[index]
            let dx = line.to.x - line.from.x, dy = line.from.y - line.to.y
            node.position = convertPoint(line.from)
            node.size = CGSize(width: hypot(dx, dy), height: line.width)
            node.zRotation = atan2(dy, dx)
            node.alpha = line.opacity
        }
    }

    private func updateActors(_ samples:[FieldReplaySprites.Actor]) {
        discardedBat.isHidden = true
        let ownKit=sprites.appearance.uniformColor
        let opponentKit=sprites.appearance.opponentUniformColor
        let ownStyle=sprites.appearance.uniformStyle,opponentStyle=sprites.appearance.opponentUniformStyle
        let pixelsPerPoint = InplayPixelScale.fieldPixels(size: size, view: view) * fieldTransform.a
        for (index,node) in actors.enumerated() {node.root.isHidden = index >= samples.count}
        for (index,actor) in samples.enumerated() {
            let node=actors[index],scale=InplayFieldProjection.actorScale(actor.point,size:size)
            let motion=InplayFieldProjection.motion(actor.motion,at:actor.point,size:size)
            node.root.position=convertPoint(InplayFieldProjection.point(actor.point,size:size));node.root.zPosition=1000-FieldReplaySprites.depth(actor)+Double(index)*0.0001;node.root.alpha = motion.opacity(retired: actor.out)
            let lane = InplayFieldProjection.runnerOffset(actor, size: size)
            node.artwork.position = CGPoint(x: lane.x + motion.waitingOffset.x * scale,
                                            y: -lane.y - motion.waitingOffset.y * scale)
            node.shadow.setScale(scale);node.selection.setScale(scale);node.selection.isHidden = !actor.own
            let left=actor.own && sprites.throwingHand == "left"
            if let frame = motion.hitRun, let sprite = sprites.art(actor, frame: frame) {
                node.root.position = convertPoint(frame.foot(at: actor.point, size: size))
                node.textureID = nil
                let box = HitRunArt.rect(foot: .zero, scale: scale)
                let detail = InplayPixelScale(coverage: box.width * pixelsPerPoint / sprite.image.size.width)
                node.pixelScale = detail
                node.body.texture = sprite.pixels.sampled(detail).texture
                node.body.anchorPoint = HitRunArt.pivot
                node.body.size = box.size
                node.body.position = .zero
                node.body.setScale(1)
                if let bat = frame.bat(size: size), let wood = sprites.art(actor, frame: .init(left: frame.left, index: 107)) {
                    discardedBat.isHidden = false
                    discardedBat.texture = wood.texture
                    discardedBat.position = convertPoint(bat.point)
                    discardedBat.zRotation = -bat.angle
                    discardedBat.setScale(bat.scale)
                    discardedBat.alpha = bat.alpha
                }
            } else if let sample=FieldRasterArt.samples(motion,kind:actor.kind,left:left).first {
                let back=motion.facing.back && actor.kind != "catcher"
                let request=FieldRasterArt.Request(sample:sample,kit:actor.teamOwn ? ownKit:opponentKit,skin:actor.colors.skin,hair:actor.colors.hair,number:actor.number,back:back,style:actor.teamOwn ? ownStyle:opponentStyle,cut:actor.colors.cut)
                let textureID = request.textureID
                let detail = InplayPixelScale(coverage: sample.unit * scale * pixelsPerPoint)
                if node.textureID != textureID || node.pixelScale != detail {
                    let key = textureID.key
                    if textures[key] == nil,
                       let image = FieldRasterArt.image(sample, kit: request.kit, skin: request.skin, hair: request.hair,
                                                        number: actor.number, back: back, style: request.style, cut: request.cut) {
                        textures[key] = InplaySpritePixels(image)
                        fallbackTextures += 1
                    }
                    node.body.texture = textures[key]?.sampled(detail).texture
                    node.pixelScale = detail
                    node.textureID = textureID
                    textureChanges += 1
                    #if DEBUG
                    if MatchRenderMetrics.enabled {MatchRenderMetrics.spriteTextureSwaps+=1;MatchRenderMetrics.spriteFallbacks=fallbackTextures}
                    #endif
                }
                let f=sample.frame,u=sample.unit*scale,offset=sample.bodyOffset(for:motion)
                node.body.anchorPoint=CGPoint(x:f.pivot[0]/f.rect[2],y:1-f.pivot[1]/f.rect[3]);node.body.size=CGSize(width:f.rect[2]*u,height:f.rect[3]*u)
                node.body.position=CGPoint(x:offset.x*scale,y:-offset.y*scale);node.body.xScale=sample.mirrored ? -1:1;node.body.yScale=actor.kind == "runner" ? 1 - motion.runnerCompression : 1
            }
            #if DEBUG
            node.contact.isHidden=true
            if showsContactPoints,actor.kind != "runner",let contact=FieldRasterArt.contact(motion,kind:actor.kind,left:left,hand:motion.ballInThrowingHand) {
                node.contact.position=CGPoint(x:(contact.x+motion.bodyOffset.x)*scale,y:-(contact.y+motion.bodyOffset.y)*scale);node.contact.isHidden=false
            }
            #endif
            for (i,dust) in node.dust.enumerated() {
                dust.isHidden = effectsReduced || actor.kind != "runner" || ![.slide,.decelerate].contains(motion.runnerPose)
                dust.position=CGPoint(x:-motion.facing.vector.x*Double(i+1)*3*scale,y:-Double(i%2)*scale);dust.setScale(scale);dust.alpha=(1-motion.arrivalProgress)*0.55
            }
        }

    }
    #if DEBUG
    var visibleActorCount:Int {actors.filter {!$0.root.isHidden}.count}
    var actorPixelScales: [InplayPixelScale?] { actors.map { $0.pixelScale } }
    var ballDiameter: CGFloat { ball.size.width }
    var actorIDs:[ObjectIdentifier] {actors.map {ObjectIdentifier($0.root)}}
    var actorPositions:[CGPoint] {actors.map {$0.root.position}}
    var actorFrames: [CGRect] {
        actors.filter { !$0.root.isHidden }.map {
            $0.body.frame.offsetBy(dx: $0.root.position.x + $0.artwork.position.x,
                                  dy: $0.root.position.y + $0.artwork.position.y)
        }
    }
    var ballPosition:CGPoint {ball.position}
    var ballVisible:Bool {!ball.isHidden}
    var resultVisible:Bool {!result.isHidden}
    var hitSafeVisible: Bool { hitSafe.parent != nil && !hitSafe.isHidden }
    var effectsVisible:Bool {!halo.isHidden || trail.contains {!$0.isHidden} || actors.contains {$0.dust.contains {!$0.isHidden}}}
    var targetPosition:CGPoint {target.position}
    var contactPointCount:Int {actors.filter {!$0.contact.isHidden}.count}
    #endif
}

private struct InplayFieldSurface:View {
    @State private var lowPower=ProcessInfo.processInfo.isLowPowerModeEnabled
    private var frameRate:Int {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-inplay-30hz-comparison") {return 30}
        if ProcessInfo.processInfo.arguments.contains("-ground-60hz-comparison") {return 60}
        #endif
        return FieldReplayPresentation.framesPerSecond(finished: finished, previewTime: previewTime, reduced: reduced)
    }
    let scene:InplayFieldScene
    let scoreText:String
    let finished:Bool
    let reduced:Bool
    let effectsReduced:Bool
    let previewTime:Double?
    var showsContactPoints=false
    let cameraMode: InplayFairCamera
    var cameraStop: Double? = nil
    var body:some View {
        GeometryReader {geometry in
            SpriteView(scene:scene,preferredFramesPerSecond:frameRate,options:[.ignoresSiblingOrder])
                .clipped()
                .onAppear {
                    #if DEBUG
                    MatchRenderMetrics.mark("surfaceAppeared")
                    MatchRenderMetrics.recordCadence(frameRate,scene:scene)
                    #endif
                    lowPower=ProcessInfo.processInfo.isLowPowerModeEnabled
                    scene.canvasFrame=geometry.frame(in:.global);scene.isPaused=false;scene.setScore(scoreText)
                    scene.setCamera(cameraMode, stop: cameraStop)
                    scene.setReduced(reduced);scene.setEffectsReduced(effectsReduced || lowPower);scene.setPreviewTime(previewTime);scene.setFinished(finished)
                    #if DEBUG
                    scene.setContactPoints(showsContactPoints)
                    #endif
                }
                .onReceive(NotificationCenter.default.publisher(for:.NSProcessInfoPowerStateDidChange).receive(on:RunLoop.main)) {_ in
                    lowPower=ProcessInfo.processInfo.isLowPowerModeEnabled
                    scene.setEffectsReduced(effectsReduced || lowPower)
                }
                .onChange(of:geometry.frame(in:.global)) {_,frame in scene.canvasFrame=frame}
                .onChange(of:scoreText) {_,value in scene.setScore(value)}
                .onChange(of:cameraMode) {_,value in scene.setCamera(value, stop: cameraStop)}
                .onChange(of:cameraStop) {_,value in scene.setCamera(cameraMode, stop: value)}
                .onChange(of:finished) {_,value in scene.setFinished(value)}
                .onChange(of:previewTime) {_,value in scene.setPreviewTime(value)}
                .onChange(of:reduced) {_,value in scene.setReduced(value);scene.setEffectsReduced(effectsReduced || lowPower)}
                .onChange(of:effectsReduced) {_,value in scene.setEffectsReduced(value || lowPower)}
                #if DEBUG
                .onChange(of:showsContactPoints) {_,value in scene.setContactPoints(value)}
                .onChange(of:frameRate) {_,value in MatchRenderMetrics.recordCadence(value,scene:scene)}
                #endif
                .onDisappear {scene.isPaused=true}
        }
    }
}

// All text boundaries, including chained throws/errors, use the same saved clock.
enum FieldReplayPhaseSchedule {
    static func moments(_ play:MatchDetailedPlay) -> [Double] {
        let base=[0,play.flight,play.pickupAt,play.releaseAt,play.ballAt,play.controlAt,play.duration]
        let relay=play.relay.map {[$0.receiveAt,$0.releaseAt]} ?? []
        let second=play.secondThrow.map {[$0.releaseAt,$0.ballAt,$0.controlAt]} ?? []
        let errors=play.misplay.map {[$0.at,$0.scatteredAt,$0.recoveredAt]} ?? []
        return Array(Set(base+relay+second+errors+(play.review != nil ? play.reviewDisplayTimes:[])+FieldMisplayAnimation.moments(play)+FieldRelayTransfer.moments(play))).sorted()
    }
}

#if DEBUG
extension InplayReplay {
    var metricKind:String {switch self {case .field:"fieldSprite";case .homeRun:"homeRunSprite"}}
}
#endif

/// The wide and close cameras share the same tinted cells. Never recolor the leather as team fabric.
@MainActor final class PlateCatcherArt {
    private static let cache = NSCache<NSString, PlateCatcherArt>()
    let body: UIImage
    let received: UIImage
    let openMitt: UIImage
    let closedMitt: UIImage
    let sleeve: UIColor
    lazy var textures = [body, received, openMitt, closedMitt].map { image in
        let texture = SKTexture(image: image)
        texture.filteringMode = .nearest
        return texture
    }

    static func resolve(_ appearance: PlayerAppearance, ownFielding: Bool) -> PlateCatcherArt? {
        let color = ownFielding ? appearance.uniformColor : appearance.opponentUniformColor
        let style = ownFielding ? appearance.uniformStyle : appearance.opponentUniformStyle
        let key = "\(style?.id ?? "legacy")/\(color)" as NSString
        if let art = cache.object(forKey: key) { return art }
        guard let art = PlateCatcherArt(color: color, style: style) else { return nil }
        cache.countLimit = 4
        cache.setObject(art, forKey: key)
        return art
    }

    private init?(color: Int, style: GameUniformStyle?) {
        func cell(_ frame: Int) -> UIImage? {
            OpponentMotionArt.image("catcher-parts", frame: frame, columns: 2, rows: 2, kit: color, style: style)
        }
        guard let set = cell(0), let caught = cell(1), let open = cell(2), let closed = cell(3) else { return nil }
        body = set
        received = caught
        openMitt = open
        closedMitt = closed
        let rgb = style?.sleeves ?? color
        sleeve = UIColor(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                         blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}

@MainActor enum OpponentMotionArt {
    private static let cache = NSCache<NSString,NSArray>()
    // Front-camera garment regions; glove, face and catcher armour remain separate layers.
    static func torso(_ name: String, frame: Int) -> CGRect {
        let rects: [[Double]]
        if name == "opponent-pitcher-v52" {
            rects = [[0.32,0.42,0.35,0.20],[0.37,0.40,0.30,0.20],[0.40,0.40,0.30,0.23],[0.40,0.42,0.30,0.22],
                     [0.43,0.45,0.30,0.18],[0.46,0.48,0.26,0.14],[0.42,0.43,0.27,0.17],[0.37,0.40,0.30,0.20]]
        } else if name == "opponent-batter-v116" {
            rects = [[0.32,0.39,0.25,0.21],[0.31,0.40,0.25,0.20],[0.15,0.40,0.27,0.22],
                     [0.36,0.39,0.27,0.23],[0.25,0.38,0.25,0.20],[0.19,0.37,0.27,0.22]]
        } else if name == "opponent-batter-v52" {
            rects = [[0.34,0.39,0.19,0.18],[0.32,0.41,0.20,0.18],[0.15,0.43,0.23,0.17],[0.42,0.33,0.26,0.19],[0.25,0.38,0.21,0.17],[0.15,0.37,0.24,0.17]]
        } else {
            rects = [[0.22,0.46,0.57,0.27],[0.19,0.48,0.58,0.27],[0,0,0,0],[0,0,0,0]]
        }
        let r=rects[min(frame,rects.count-1)]
        return CGRect(x:r[0],y:r[1],width:r[2],height:r[3])
    }
    // 헬멧과 어깨가 같은 높이에 있어도 상의를 모자 색으로 칠하지 않는다.
    static func batterHelmet(frame: Int) -> CGRect {
        let rects: [[Double]] = [[0.40,0.14,0.34,0.24],[0.33,0.14,0.34,0.24],[0.22,0.16,0.34,0.26],
                                [0.40,0.10,0.35,0.26],[0.32,0.16,0.34,0.23],[0.23,0.16,0.34,0.23]]
        let r=rects[min(frame,rects.count-1)]
        return CGRect(x:r[0],y:r[1],width:r[2],height:r[3])
    }
    static func image(_ name:String, frame:Int, columns:Int, rows:Int, kit:Int, style:GameUniformStyle?, mirrored: Bool = false, colors: InplayColors? = nil) -> UIImage? {
        guard let source=MatchArt.cell(name,column:frame%columns,row:frame/columns,columns:columns,rows:rows)?.cgImage else {return nil}
        // Only the top row contains the uniform. Keep the open and closed leather mitts intact.
        if name == "catcher-parts", frame >= columns { return UIImage(cgImage: source) }
        let w=source.width,h=source.height,format=CGBitmapInfo.byteOrder32Big.rawValue|CGImageAlphaInfo.premultipliedLast.rawValue
        var data=[UInt8](repeating:0,count:w*h*4),fabric=[Bool](repeating:false,count:w*h)
        let decoded=data.withUnsafeMutableBytes { buffer -> Bool in
            guard let c=CGContext(data:buffer.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:format) else {return false}
            c.draw(source,in:CGRect(x:0,y:0,width:w,height:h));return true
        }
        guard decoded else {return nil}
        let turn = name == BatterTurn.sheet ? BatterTurn.garment(frame) : nil
        let take = name == PlateTake.sideSheet
        let shirt = turn?.shirt ?? (take ? CGRect(x: 0.30, y: 0.41, width: 0.30, height: 0.20) : torso(name,frame:frame))
        let catcher=name == "catcher-parts", batter=name.hasPrefix("opponent-batter-")
        let helmet = turn?.helmet ?? (take ? CGRect(x: 0.30, y: 0.10, width: 0.43, height: 0.31) : batterHelmet(frame:frame))
        let head = batter ? helmet : CGRect(x: shirt.midX - 0.13, y: shirt.minY - 0.26, width: 0.26, height: 0.26)
        let pro = style?.pro != nil
        let garmentMirrored = pro && mirrored
        let legs = shirt.insetBy(dx: -0.12, dy: 0)
        for y in 0..<h {for x in 0..<w {
            let index=(y*w+x)*4,a=Int(data[index+3]);guard a>16 else {continue}
            let r=Double(data[index])*255/Double(a),g=Double(data[index+1])*255/Double(a),b=Double(data[index+2])*255/Double(a)
            let p=CGPoint(x:Double(x)/Double(w),y:Double(y)/Double(h))
            let blue=b>36 && b>r*1.35 && b>g*1.1
            let white=min(r,g,b)>110 && max(r,g,b)-min(r,g,b)<65
            var color:Int?,shade=1.0
            if blue {
                fabric[y*w+x]=true
                if let style {
                    if batter {
                        if helmet.contains(p) {color=p.y > helmet.maxY-0.035 ? style.brim:style.cap}
                        else if shirt.contains(p) {color=style.shirt(x:(p.x-shirt.minX)/shirt.width,y:(p.y-shirt.minY)/shirt.height,mirrored:garmentMirrored)}
                        else if p.y > shirt.maxY+0.035 && p.y < 0.81 {
                            color = pro ? style.leg(base: style.pants, x: (p.x - legs.minX) / legs.width,
                                                    y: (p.y - shirt.maxY) / 0.24, mirrored: garmentMirrored) : style.trim
                        } else {color = p.y >= 0.81 ? style.gear ?? style.sleeves : style.sleeves}
                    } else if catcher { color = style.gear ?? style.sleeves }
                    else if p.y < shirt.minY {color=p.y > shirt.minY-0.09 ? style.brim:style.cap}
                    else if shirt.contains(p) { color=style.shirt(x:(p.x-shirt.minX)/shirt.width,y:(p.y-shirt.minY)/shirt.height) }
                    else {color = p.y >= 0.81 ? style.gear ?? style.sleeves : style.sleeves}
                } else {color=kit}
                shade=max(0.25,min(1.45,b/135))
            } else if let colors, !catcher, head.insetBy(dx: 0, dy: -0.03).contains(p),
                      r > 150, g > 72, r > g*1.10, g > b*1.08 {
                color = colors.skin
                shade = min(1.1, max(0.5, r/235))
            } else if let colors, !catcher, head.contains(p), r < 68, abs(r-g) < 25, abs(g-b) < 25,
                      abs(p.x - head.midX) > head.width * 0.30, p.y > head.midY {
                let depth = PlayerMotionArt.napeDepth(style: colors.cut ?? 0, x: (p.x - head.minX)/head.width)
                if (p.y - head.midY)/head.height < depth * 0.5 { color = colors.hair }
            } else if let style, white {
                if pro && catcher && frame < 2 {
                    let sleeve = (0.47...0.66).contains(p.y) && ((0.22...0.33).contains(p.x) || (0.67...0.78).contains(p.x))
                    if sleeve { color = style.sleeve(base: style.sleeves, y: (p.y - 0.47) / 0.19) }
                    else if (0.78...0.86).contains(p.y) && (0.36...0.63).contains(p.x) { color = style.pants }
                } else if pro && batter && shirt.contains(p) && !helmet.contains(p) {
                    // The opponent atlas has a painted light band on each sleeve.
                    color = style.sleeve(base: style.sleeves, y: 1)
                } else if catcher && frame < 2 && shirt.contains(p) {
                    color=style.shirt(x:(p.x-shirt.minX)/shirt.width,y:(p.y-shirt.minY)/shirt.height)
                } else if !catcher && p.y > shirt.maxY+0.035 && p.y < 0.81 {
                    color = pro ? style.leg(base: style.pants, x: (p.x - legs.minX) / legs.width,
                                            y: (p.y - shirt.maxY) / 0.24, mirrored: garmentMirrored) : style.pants
                }
                shade=max(0.35,min(1.1,(r+g+b)/735))
            }
            if let color {for c in 0..<3 {data[index+c]=UInt8(min(255,Int(Double((color >> ((2-c)*8))&255)*shade))*a/255)}}
        }}
        if let style, !catcher {
            // Only paint onto original cloth pixels, never across the glove or exposed skin.
            let chest=CGPoint(x:(shirt.midX+(garmentMirrored ? -0.055 : 0.055))*Double(w),y:(shirt.minY+0.07)*Double(h))
            style.drawMark(at:chest,unit:1,mirrored:garmentMirrored,eligible:fabric,bytes:&data,width:w,height:h)
            let capCenters: [[Double]] = name == "opponent-pitcher-v52"
                ? [[0.49,0.19],[0.51,0.17],[0.56,0.22],[0.59,0.20],[0.64,0.26],[0.68,0.36],[0.66,0.33],[0.52,0.15]]
                : [[0.58,0.25],[0.51,0.26],[0.38,0.28],[0.60,0.20],[0.51,0.27],[0.40,0.27]]
            let cap: [Double] = turn != nil || take
                ? [Double(helmet.midX) + 0.075, Double(helmet.midY) - 0.035]
                : capCenters[frame]
            style.drawMark(at:CGPoint(x:cap[0]*Double(w),y:cap[1]*Double(h)),unit:1,mirrored:garmentMirrored,eligible:fabric,bytes:&data,width:w,height:h)
        }
        guard let provider=CGDataProvider(data:Data(data) as CFData),let image=CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:w*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo(rawValue:format),provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent) else {return nil}
        return UIImage(cgImage:image)
    }
    static func textures(_ name:String,columns:Int,rows:Int,ownKit:Int,opponent:Bool = true,teamColor:Int? = nil,style:GameUniformStyle? = nil,mirrored: Bool = false,colors: InplayColors? = nil, finish: InplayForm? = nil) -> [SKTexture] {
        let kit=teamColor ?? (opponent ? FieldReplayPresentation.opponentKit(ownKit):ownKit)
        let garmentMirrored = style?.pro != nil && mirrored
        let orientation = garmentMirrored ? ":mirrored-garment" : ""
        let row = name == BatterTurn.sheet ? BatterTurn.row(finish) : 0
        let key="\(name):\(kit):\(style?.id ?? "legacy")\(orientation)\(colors?.key ?? ""):\(row)" as NSString
        if let result=cache.object(forKey:key) as? [SKTexture] {return result}
        // Materialize only this batter's finish row. Keep sheet offsets stable on failure.
        let frames = row == 0 ? Array(0..<(columns * rows)) : Array(0..<columns) + Array((row * columns)..<((row + 1) * columns))
        let result = frames.compactMap { frame -> SKTexture? in
            guard let image=image(name,frame:frame,columns:columns,rows:rows,kit:kit,style:style,mirrored:garmentMirrored,colors:colors) else {return nil}
            let texture=SKTexture(image:image);texture.filteringMode = .nearest;return texture
        }
        cache.totalCostLimit=24*1024*1024
        guard result.count == frames.count else { return [] }
        let pixels = result.reduce(0) { $0 + Int($1.size().width * $1.size().height) }
        cache.setObject(result as NSArray,forKey:key,cost:pixels * 4)
        return result
    }
}

/// A walk has no batted-ball path. Only animate the identities in this plate appearance.
@MainActor struct WalkAdvance {
    struct Leg: Equatable {
        let id: String
        let from: Int
        let to: Int
    }
    let legs: [Leg]
    static let cut = 0.90

    init?(batter: String, before: [String?], after: [String?], scored: [String]) {
        guard before.count == 3, after.count == 3, after[0] == batter else { return nil }
        var moves = [Leg(id: batter, from: 0, to: 1)]
        var forced = true
        for index in before.indices {
            guard let id = before[index] else { forced = false; continue }
            moves.append(Leg(id: id, from: index + 1, to: index + (forced ? 2 : 1)))
        }
        guard Set(moves.map(\.id)).count == moves.count,
              moves.filter({ $0.to == 4 }).map(\.id) == scored,
              (1...3).map({ base in moves.first { $0.to == base }?.id }) == after else { return nil }
        legs = moves
    }

    // A direct command can also resolve later CPU turns before returning to the camera.
    static func manual(before: CareerMatch, after: CareerMatch) -> Self? {
        guard after.lastManual?.outcome == "볼넷", let start = before.playerRecords?.plateTrace?.count,
              let trace = after.playerRecords?.plateTrace else { return nil }
        return recorded(in: trace, start: start, half: before.half,
                        order: before.half.isMultiple(of: 2) ? before.awayOrder : before.homeOrder)
    }

    static func recorded(in trace: [MatchPlateTrace], start: Int, half: Int, order: Int) -> Self? {
        guard trace.indices.contains(start) else { return nil }
        let play = trace[start]
        guard play.half == half, play.order == order, play.result == "볼넷" else { return nil }
        return Self(batter: play.batter, before: play.beforeRunners, after: play.afterRunners,
                    scored: play.scoring.map(\.id))
    }

    static func spectator(_ event: ManagerMatchEvent?, pitch: ManagerSpectatorPlayback.PitchFrame?,
                          reduced: Bool) -> Self? {
        guard !reduced, let event, let scene = event.presentation, scene.play == nil,
              event.outcome == .walk, event.pitches.last == .ball, let pitch,
              pitch.index == event.pitches.count - 1, let age = pitch.callAge(in: event),
              age >= cut, age < scene.stopAt else { return nil }
        return Self(batter: event.batterID.uuidString, before: event.basesBefore.map { $0?.uuidString },
                    after: event.basesAfter.map { $0?.uuidString }, scored: event.scored.map(\.uuidString))
    }

    static func sample(_ leg: Leg, age: Double, left: Bool) -> (FieldPoint, FieldSpriteMotion) {
        let end = DetailedFieldRules.bases[leg.to]
        if leg.from == leg.to { return (end, FieldSpriteAnimation.lead(at: leg.to)) }
        let start = leg.from == 0 ? ManagerBatterPresentation.stance(for: left ? .left : .right)
            : DetailedFieldRules.bases[leg.from]
        let arrival = leg.to == 4 ? 2.0 : 1.89 - Double(leg.from) * 0.055
        let t = min(1, max(0, (age - cut) / (arrival - cut)))
        if t == 1 && leg.to < 4 { return (end, FieldSpriteAnimation.lead(at: leg.to)) }
        let travel = t + 0.52 * t * (1 - t) * (2 * t - 1)
        let point = start.towards(end, fraction: travel)
        let stride = FieldRunnerStride(distance: start.distance(to: point), weight: 0.74)
        let facing = FieldFacing.direction(dx: end.x - start.x, dy: end.y - start.y)
        return (point, .init(facing: facing, stage: .run, gait: stride.angle, runnerPose: .stride))
    }

    func fielders(_ original: [FieldPoint], age: Double) -> [FieldPoint] {
        var positions = original
        let t = min(1, max(0, (age - Self.cut) / 0.54))
        for (base, index) in [(1, 2), (3, 4)] where legs.contains(where: { $0.to == base && $0.from != base }) {
            let point = original[index]
            guard point.distance(to: DetailedFieldRules.bases[base]) < 6 else { continue }
            positions[index].y += 6 * t * t * (3 - 2 * t)
        }
        return positions
    }

    func draw(in context: GraphicsContext, size: CGSize, age: Double, cast: InplayCast,
              look: PlayerAppearance, defending: Bool, left: Bool) {
        for leg in legs {
            let (point, motion) = Self.sample(leg, age: age, left: left)
            let id = cast.runners[leg.id]
            let colors = InplayColors(id?.appearance)
            FieldRasterArt.draw(in: context, at: InplayFieldProjection.point(point, size: size),
                scale: InplayFieldProjection.actorScale(point, size: size),
                motion: InplayFieldProjection.motion(motion, at: point, size: size), kind: "runner",
                kit: defending ? look.opponentUniformColor : look.uniformColor, skin: colors.skin, hair: colors.hair,
                number: id?.number ?? -1, left: false, selected: false, out: false,
                style: defending ? look.opponentUniformStyle : look.uniformStyle, cut: colors.cut)
        }
    }
}
