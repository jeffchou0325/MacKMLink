import AppKit
import CryptoKit

// Offline model. Parent IDs are one-based indexes into earlier entries.
// Only the local adapter can name the destination root.
enum BatchError: Error { case invalid, duplicate, typeConflict, changed, cancelled, integrity }
enum BatchDecision { case overwrite, cancel }

struct BatchEntry {
    let parent: Int
    let name: String
    // nil = directory. Zero = a real empty file.
    let bytes: Int?
}

struct BatchPlan {
    struct Item {
        let components: [String]
        let bytes: Int?
        let priorID: UUID?
    }
    let items: [Item]

    // Inject the platform's existing single-component validator as well.
    @MainActor init(_ entries: [BatchEntry], destination: BatchStore,
         validName: (String) -> Bool) throws {
        guard !entries.isEmpty else { throw BatchError.invalid }
        var result = [Item]()
        var siblings = [Int: Set<String>]()
        for entry in entries {
            let name = entry.name
            guard entry.parent >= 0, entry.parent <= result.count,
                  (entry.bytes ?? 0) >= 0, (1...200).contains(name.utf8.count),
                  !name.hasPrefix("."), !name.hasPrefix(" "), !name.hasSuffix("."),
                  !name.hasSuffix(" "), !name.contains("/"), !name.contains("\\"),
                  !name.contains(":"), !name.contains("\0"), validName(name)
            else { throw BatchError.invalid }
            let parent = entry.parent == 0 ? nil : result[entry.parent - 1]
            guard parent?.bytes == nil else { throw BatchError.invalid }
            guard siblings[entry.parent, default: []].insert(name.lowercased()).inserted
            else { throw BatchError.duplicate }
            let parts = (parent?.components ?? []) + [name]
            let prior = destination.lookup(parts)
            if let prior, (prior.payload == nil) != (entry.bytes == nil) {
                throw BatchError.typeConflict
            }
            result.append(Item(components: parts, bytes: entry.bytes, priorID: prior?.id))
        }
        items = result
    }

    @MainActor func receive(into store: BatchStore,
                            decide: (Item) -> BatchDecision,
                            guardSession: () throws -> Void,
                            read: (Int, Int, Int) throws -> Data,
                            proof: (Int) throws -> Data) throws {
        func recheck() throws {
            try guardSession()
            for item in items where store.lookup(item.components)?.id != item.priorID {
                throw BatchError.changed
            }
        }
        try recheck()
        for item in items where item.bytes != nil && item.priorID != nil {
            try guardSession()
            guard decide(item) == .overwrite else { throw BatchError.cancelled }
        }
        try recheck()
        var pending = [BatchStore.Node]()
        for (index, item) in items.enumerated() {
            try guardSession()
            guard let length = item.bytes else {
                if item.priorID == nil { pending.append(.init(item.components, nil)) }
                continue
            }
            var data = Data()
            var hash = SHA256()
            while data.count < length {
                try guardSession()
                let size = min(Fragment.capacity, length - data.count)
                let part = try read(index, data.count, size)
                guard part.count == size else { throw BatchError.integrity }
                hash.update(data: part)
                data.append(part)
            }
            guard try proof(index) == Data(hash.finalize()) else { throw BatchError.integrity }
            pending.append(.init(item.components, data))
        }
        try recheck()
        store.commit(pending)
    }
}

// Synthetic store only. Never maps a peer path onto the host file system.
@MainActor final class BatchStore {
    struct Node: Equatable {
        let id = UUID()
        let parts: [String]
        let payload: Data?
        init(_ parts: [String], _ payload: Data?) { self.parts = parts; self.payload = payload }
    }
    private var nodes = [[String]: Node]()
    private func key(_ parts: [String]) -> [String] { parts.map { $0.lowercased() } }
    func lookup(_ parts: [String]) -> Node? { nodes[key(parts)] }
    func commit(_ changes: [Node]) {
        for node in changes { nodes[key(node.parts)] = node }
    }
}

@MainActor func askOverwrite(_ item: BatchPlan.Item) -> BatchDecision {
    let alert = NSAlert()
    alert.messageText = "目的地已有同名檔案"
    alert.informativeText = item.components.joined(separator: " / ") + "\n覆蓋這個檔案，或取消整批傳送？"
    alert.addButton(withTitle: "取消").keyEquivalent = "\r"
    alert.addButton(withTitle: "覆蓋")
    return alert.runModal() == .alertSecondButtonReturn ? .overwrite : .cancel
}
