import UIKit
import SpriteKit
import ImageIO

// Layout only needs the dimensions. Decode the original pixels on first use,
// before SpriteKit tries to allocate an RGBA video buffer for a deferred JPEG.
fileprivate final class StadiumBitmap {
    private let data: Data
    private let original: UIImage

    init?(url: URL, size: CGSize) {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let original = UIImage(data: data), original.size == size else { return nil }
        self.data = data
        self.original = original
    }

    private(set) lazy var image: UIImage = {
        // The decode options belong to the first image request on this source.
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let pixels = CGImageSourceCreateImageAtIndex(source, 0, options) else { return original }
        return UIImage(cgImage: pixels)
    }()
}

/// 홈 구장 자산만 고른다. 경기 ID·판정·저장된 팀 정보는 변경하지 않는다.
@MainActor enum InplayWideStadiumArt {
    struct PixelSize: Decodable {
        let width: Double
        let height: Double
        var size: CGSize { CGSize(width: width, height: height) }
    }
    struct BoardRect: Decodable {
        let x: Double
        let y: Double
        let width: Double
        let height: Double
        var valid: Bool {
            [x,y,width,height].allSatisfy(\.isFinite) && x >= 0 && y >= 0
                && width > 0 && height > 0 && x+width <= 1 && y+height <= 1
        }
        /// 완성 원화의 좌상단 좌표다. SpriteKit 반전은 기존 장면에서 한 번만 한다.
        func topLeftFrame(in canvas: CGSize) -> CGRect {
            CGRect(x:x*canvas.width,y:y*canvas.height,width:width*canvas.width,height:height*canvas.height)
        }
    }
    struct Venue: Decodable {
        let name: String
        let asset: String
        let pixelSize: PixelSize
        let sha256: String
        let boardRect: BoardRect
        var valid: Bool {
            pixelSize.size == CGSize(width:1536,height:1024) && boardRect.valid
                && asset.hasPrefix("venues/") && !asset.contains("..")
        }
    }
    struct Catalog: Decodable {
        let version: Int
        let coordinateOrigin: String
        let rectUnits: String
        let venues: [String:Venue]
        let aliases: [String:String]
        func canonicalID(_ homeID: String) -> String? {
            let id=aliases[homeID] ?? homeID
            return venues[id] == nil ? nil:id
        }
    }
    final class Artwork {
        let canonicalID: String
        let venue: Venue
        private let bitmap: StadiumBitmap
        var image: UIImage { bitmap.image }
        fileprivate init(id:String,venue:Venue,bitmap:StadiumBitmap) {
            canonicalID=id;self.venue=venue;self.bitmap=bitmap
        }
        lazy var texture: SKTexture = {
            let value=SKTexture(image:image);value.filteringMode = .nearest;return value
        }()
    }
    static let directory="MatchArt/WideStadiums"
    static let catalog: Catalog? = {
        guard let url=Bundle.main.url(forResource:"venues",withExtension:"json",subdirectory:directory),
              let data=try? Data(contentsOf:url),let value=try? JSONDecoder().decode(Catalog.self,from:data),
              value.version == 241,value.coordinateOrigin == "topLeft",value.rectUnits == "normalized",
              value.venues.values.allSatisfy(\.valid),value.aliases.values.allSatisfy({value.venues[$0] != nil}) else {return nil}
        return value
    }()
    private static let cache: NSCache<NSString,Artwork> = {
        let value=NSCache<NSString,Artwork>()
        value.countLimit=2;value.totalCostLimit=16*1024*1024
        return value
    }()
    static func venue(for stadium: StadiumIdentity) -> Venue? {
        guard let catalog,let id=catalog.canonicalID(stadium.key) else {return nil}
        return catalog.venues[id]
    }
    static func artwork(for stadium: StadiumIdentity) -> Artwork? {
        guard let catalog,let id=catalog.canonicalID(stadium.key),let venue=catalog.venues[id] else {return nil}
        if let value=cache.object(forKey:id as NSString) {return value}
        let path=URL(fileURLWithPath:venue.asset)
        guard let url=Bundle.main.url(forResource:path.deletingPathExtension().lastPathComponent,
                withExtension:path.pathExtension,subdirectory:directory+"/venues"),
              let bitmap = StadiumBitmap(url: url, size: venue.pixelSize.size) else {return nil}
        let value=Artwork(id:id,venue:venue,bitmap:bitmap)
        // 필요한 구장만 불러온다. 캐시 2개·16MiB는 NSCache의 권고 상한이다.
        cache.setObject(value,forKey:id as NSString,cost:Int(venue.pixelSize.width * venue.pixelSize.height) * 4)
        return value
    }
}

/// 승인된 세로 원화만 선택한다. 기존 와이드 목록과 저장된 홈 ID는 보존한다.
@MainActor enum InplayPortraitStadiumArt {
    struct Venue: Decodable {
        let asset: String
        let pixelSize: InplayWideStadiumArt.PixelSize
        let sha256: String
        let boardRect: InplayWideStadiumArt.BoardRect
        var valid: Bool {
            pixelSize.size == CGSize(width:1024,height:1536) && boardRect.valid
                && asset.hasPrefix("venues/") && !asset.contains("..")
        }
    }
    struct Catalog: Decodable {
        let version: Int
        let coordinateOrigin: String
        let rectUnits: String
        let venues: [String:Venue]
        let aliases: [String:String]
        func canonicalID(_ homeID:String) -> String? {
            let id=aliases[homeID] ?? homeID
            return venues[id] == nil ? nil:id
        }
    }
    final class Artwork {
        let canonicalID:String
        let venue:Venue
        private let bitmap: StadiumBitmap
        var image: UIImage { bitmap.image }
        fileprivate init(id:String,venue:Venue,bitmap:StadiumBitmap) {canonicalID=id;self.venue=venue;self.bitmap=bitmap}
        lazy var texture:SKTexture = {
            let value=SKTexture(image:image);value.filteringMode = .nearest;return value
        }()
    }
    static let directory="MatchArt/PortraitStadiums"
    static let catalog:Catalog? = {
        guard let url=Bundle.main.url(forResource:"venues",withExtension:"json",subdirectory:directory),
              let data=try? Data(contentsOf:url),let value=try? JSONDecoder().decode(Catalog.self,from:data),
              value.version == 275,value.coordinateOrigin == "topLeft",value.rectUnits == "normalized",
              value.venues.values.allSatisfy(\.valid),value.aliases.values.allSatisfy({value.venues[$0] != nil}) else {return nil}
        return value
    }()
    private static let cache:NSCache<NSString,Artwork> = {
        let value=NSCache<NSString,Artwork>();value.countLimit=2;value.totalCostLimit=16*1024*1024;return value
    }()
    static func venue(for stadium:StadiumIdentity) -> Venue? {
        guard let catalog,let id=catalog.canonicalID(stadium.key) else {return nil}
        return catalog.venues[id]
    }
    static func artwork(for stadium:StadiumIdentity) -> Artwork? {
        guard let catalog,let id=catalog.canonicalID(stadium.key),let venue=catalog.venues[id] else {return nil}
        if let value=cache.object(forKey:id as NSString) {return value}
        let path=URL(fileURLWithPath:venue.asset)
        guard let url=Bundle.main.url(forResource:path.deletingPathExtension().lastPathComponent,
                withExtension:path.pathExtension,subdirectory:directory+"/venues"),
              let bitmap = StadiumBitmap(url: url, size: venue.pixelSize.size) else {return nil}
        let value=Artwork(id:id,venue:venue,bitmap:bitmap)
        // 현재 홈 구장만 읽고 별칭은 같은 캐시 항목을 공유한다.
        cache.setObject(value,forKey:id as NSString,cost:Int(venue.pixelSize.width * venue.pixelSize.height) * 4)
        return value
    }
}
