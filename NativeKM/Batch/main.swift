import Foundation
import CryptoKit

@MainActor func run() throws {
    let store = BatchStore()
    let old = Data([42])
    store.commit([.init(["報告"], nil), .init(["報告","A.txt"],old),
                  .init(["報告","keep.txt"],old), .init(["B.txt"],old)])
    let tree: [BatchEntry] = [
        .init(parent:0,name:"報告",bytes:nil), .init(parent:1,name:"A.txt",bytes:3),
        .init(parent:1,name:"子目錄",bytes:nil), .init(parent:3,name:"empty",bytes:0),
        .init(parent:3,name:"空目錄",bytes:nil), .init(parent:0,name:"B.txt",bytes:Fragment.capacity+7)
    ]
    let payloads = [1:Data([1,2,3]),3:Data(),5:Data(repeating:97,count:Fragment.capacity+7)]
    func plan(_ list:[BatchEntry]) throws -> BatchPlan {
        try BatchPlan(list,destination:store,validName: { !$0.contains("?") })
    }
    func refuses(_ error:BatchError,_ fn:() throws -> Void) {
        do { try fn(); fatalError("unexpected acceptance") }
        catch let actual as BatchError { precondition(actual == error) }
        catch { fatalError("unexpected error") }
    }
    var reads = 0
    func transfer(_ batch:BatchPlan, corrupt:Bool=false, guardSession:() throws -> Void = {},
                  decide:(BatchPlan.Item)->BatchDecision) throws {
        try batch.receive(into:store,decide:decide,guardSession:guardSession,read:{ i, offset, n in
            reads += 1
            return payloads[i]!.subdata(in:offset..<(offset+n))
        },proof:{ i in
            if corrupt && i == 5 { return Data() }
            return Data(SHA256.hash(data:payloads[i]!))
        })
    }
    for invalid in ["", ".", "..", "../a", "a/b", "a\\b", "e:x", "a\0b", "a?", "a.", " x"] {
        refuses(.invalid) { _ = try plan([.init(parent:0,name:invalid,bytes:1)]) }
    }
    refuses(.invalid) { _ = try plan([.init(parent:1,name:"self",bytes:1)]) }
    refuses(.invalid) { _ = try plan([tree[5],tree[1]]) }
    refuses(.duplicate) { _ = try plan([tree[5],.init(parent:0,name:"b.TXT",bytes:2)]) }
    refuses(.typeConflict) { _ = try plan([.init(parent:0,name:"報告",bytes:2)]) }
    refuses(.typeConflict) { _ = try plan([.init(parent:0,name:"B.txt",bytes:nil)]) }
    let batch = try plan(tree)
    var decisions = 0
    refuses(.cancelled) {
        try transfer(batch) { _ in decisions += 1; return decisions == 1 ? .overwrite : .cancel }
    }
    precondition(decisions == 2 && reads == 0)
    refuses(.changed) {
        try transfer(batch) { _ in store.commit([.init(["B.txt"],old)]);return .overwrite }
    }
    precondition(originalsUnchanged(store,old) && reads == 0)
    let fresh = try plan(tree)
    refuses(.integrity) { try transfer(fresh,corrupt:true) { _ in .overwrite } }
    precondition(originalsUnchanged(store,old) && store.lookup(["報告","子目錄"]) == nil)
    reads = 0
    refuses(.cancelled) {
        try transfer(fresh,guardSession:{ if reads >= 2 { throw BatchError.cancelled } }) { _ in .overwrite }
    }
    precondition(originalsUnchanged(store,old) && store.lookup(["報告","子目錄"]) == nil)
    reads = 0
    decisions = 0
    try transfer(fresh) { _ in decisions += 1;return .overwrite }
    precondition(reads == 3 && decisions == 2)
    precondition(store.lookup(["報告","A.txt"])?.payload == payloads[1])
    precondition(store.lookup(["報告","keep.txt"])?.payload == old)
    precondition(store.lookup(["B.txt"])?.payload == payloads[5])
    precondition(store.lookup(["報告","子目錄","empty"])?.payload == Data())
    precondition(store.lookup(["報告","子目錄","空目錄"]) != nil)
    refuses(.changed) { try transfer(fresh) { _ in .overwrite } }
    print("PASS synthetic batch: nested folders, empty entries, per-file approval, cancellation, identity, integrity, interruption, replay")
}

@MainActor func originalsUnchanged(_ store:BatchStore,_ old:Data) -> Bool {
    store.lookup(["報告","A.txt"])?.payload == old && store.lookup(["B.txt"])?.payload == old
}
try run()
