// Offline endpoints only. An offer owns synthetic bytes for a single simulated
// transfer; a remote token is never converted to a filesystem path.
struct ImageOffer {
    let notification: [UInt8]
    private var peer: MemoryPeer?

    init(source: ImageNotice, raster: Raster) throws {
        let files: [ImageKey:[UInt8]]
        switch source {
        case .mac:
            files = [.macOriginal: try raster.encoded(as: "public.tiff"),
                     .macBitmap: try Bitmap.encode(raster, topDown: false)]
        case .windows:
            files = [.windowsBitmap: try Bitmap.encode(raster, topDown: false, dib: true, bits: 32)]
        }
        notification = try Fragment(serial: 3, message: 3, index: 0, count: 1,
                                    payload: source.command()).encoded()
        peer = MemoryPeer(files)
    }

    var released: Bool { peer == nil }
    mutating func consume(into target: inout ImageBoard) throws {
        guard var source = peer else { throw ImageProblem.session }
        peer = nil
        try target.receive(notification) { key, request in
            try source.fetch(request, allowed:key)
        }
    }
}

struct ImageBoard {
    let side: ImageNotice
    private(set) var current: Raster?
    private var localChange = false
    init(_ side: ImageNotice) { self.side = side }

    mutating func copyGenerated(_ raster: Raster) {
        current = raster
        localChange = true
    }

    mutating func takeOffer() throws -> ImageOffer? {
        guard localChange, let current else { return nil }
        let offer = try ImageOffer(source:side, raster:current)
        localChange = false
        return offer
    }

    mutating func receive(_ notification: [UInt8], fetch: (ImageKey,[UInt8]) throws -> [UInt8]) throws {
        let from = try ImageNotice.parse(notification)
        guard from != side, !localChange else { throw ImageProblem.session }
        let key: ImageKey = from == .mac ? .macBitmap : .windowsBitmap
        let request = try Fragment(serial: 4, message: 4, index: 0, count: 1,
                                   payload: Transfer.request(key)).encoded()
        let bytes = try fetch(key,request)
        let pixels = try Bitmap.decode(bytes)
        // Commit only the fully decoded image. Remote updates do not start a new transfer.
        current = pixels
    }
}
