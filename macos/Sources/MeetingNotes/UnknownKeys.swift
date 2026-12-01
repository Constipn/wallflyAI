import Foundation

/// Which JSON keys this app's models declare for one file type. Everything else in a stored file was
/// written by another app sharing the library format and is carried over on save.
struct KnownKeySchema {
    var keys: Set<String>
    /// Nested objects: their undeclared keys are kept only while the declared part is unchanged,
    /// so state another writer attached to an older result never survives a new result.
    var objects: [String: Set<String>] = [:]
    /// Arrays of objects matched by `id`: undeclared keys of an entry that still exists are kept.
    var arraysByID: [String: Set<String>] = [:]
    /// Declared keys whose malformed value must not fail loading. Such a value stays in the file as stored.
    var lenient: Set<String> = []

    static func labels(of value: Any) -> Set<String> {
        Set(Mirror(reflecting: value).children.compactMap(\.label))
    }
}

/// Carries undeclared keys of library files across saves. Arrays are never merged by position.
/// A file without undeclared keys is written exactly as encoded.
final class UnknownKeys: @unchecked Sendable {
    static let shared = UnknownKeys()

    private struct Residue {
        var top: [String: Any] = [:]
        var objects: [String: (known: NSDictionary, extra: [String: Any])] = [:]
        var entries: [String: [String: [String: Any]]] = [:]
        var isEmpty: Bool { top.isEmpty && objects.isEmpty && entries.isEmpty }
    }
    private struct Entry { var modified: Date?; var size: Int?; var residue: Residue }

    private let lock = NSLock()
    private var cache: [String: Entry] = [:]
    private var written: [String: Residue] = [:]
    /// Declared keys dropped while loading a file; never forgotten, so the stored value is kept.
    private var dropped: [String: Set<String>] = [:]

    /// Decodes a file, dropping a malformed lenient key instead of failing. The key's stored value is kept on save.
    func decode<T: Decodable>(_ type: T.Type, from data: Data, at url: URL, schema: KnownKeySchema) throws -> T {
        var data = data
        var removed = Set<String>()
        while true {
            do {
                let value = try JSONDecoder().decode(type, from: data)
                if !removed.isEmpty { lock.withLock { dropped[key(url), default: []].formUnion(removed) } }
                return value
            } catch let error as DecodingError {
                guard let key = Self.topLevelKey(of: error), schema.lenient.contains(key), !removed.contains(key),
                      var raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], raw[key] != nil else { throw error }
                raw[key] = nil
                removed.insert(key)
                data = try JSONSerialization.data(withJSONObject: raw)
            }
        }
    }

    /// Returns `encoded` with the file's undeclared keys laid over it. Call `recordWrite` after writing the result.
    func preserving(_ encoded: Data, at url: URL, schema: KnownKeySchema) -> Data {
        lock.lock(); defer { lock.unlock() }
        let residue = currentResidue(at: url, schema: schema)
        guard !residue.isEmpty, var object = (try? JSONSerialization.jsonObject(with: encoded)) as? [String: Any] else {
            written[key(url)] = Residue()
            return encoded
        }
        // A dropped key this app has since written itself is its own again.
        if let reclaimed = dropped[key(url)]?.filter({ object[$0] != nil }), !reclaimed.isEmpty { dropped[key(url)]?.subtract(reclaimed) }
        for (key, value) in residue.top where object[key] == nil { object[key] = value }
        for (key, nested) in residue.objects {
            guard var current = object[key] as? [String: Any], NSDictionary(dictionary: current).isEqual(nested.known) else { continue }
            for (extraKey, value) in nested.extra where current[extraKey] == nil { current[extraKey] = value }
            object[key] = current
        }
        for (key, extras) in residue.entries {
            guard var array = object[key] as? [[String: Any]] else { continue }
            for index in array.indices {
                guard let id = (array[index]["id"] as? String)?.uppercased(), let extra = extras[id] else { continue }
                for (extraKey, value) in extra where array[index][extraKey] == nil { array[index][extraKey] = value }
            }
            object[key] = array
        }
        guard let merged = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            written[key(url)] = Residue()
            return encoded
        }
        written[key(url)] = Self.residue(of: object, schema: schema, dropped: dropped[key(url)] ?? [])
        return merged
    }

    func recordWrite(_ url: URL) {
        lock.lock(); defer { lock.unlock() }
        let (modified, size) = Self.stamp(url)
        cache[key(url)] = Entry(modified: modified, size: size, residue: written.removeValue(forKey: key(url)) ?? Residue())
    }

    func forget(_ url: URL) {
        lock.withLock { cache[key(url)] = nil; written[key(url)] = nil; dropped[key(url)] = nil }
    }

    private func currentResidue(at url: URL, schema: KnownKeySchema) -> Residue {
        let (modified, size) = Self.stamp(url)
        guard modified != nil else { return Residue() }
        if let entry = cache[key(url)], entry.modified == modified, entry.size == size { return entry.residue }
        guard let data = try? Data(contentsOf: url),
              let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return Residue() }
        let residue = Self.residue(of: raw, schema: schema, dropped: dropped[key(url)] ?? [])
        cache[key(url)] = Entry(modified: modified, size: size, residue: residue)
        return residue
    }

    private static func residue(of raw: [String: Any], schema: KnownKeySchema, dropped: Set<String>) -> Residue {
        var residue = Residue()
        residue.top = raw.filter { !schema.keys.contains($0.key) || dropped.contains($0.key) }
        for (key, known) in schema.objects where !dropped.contains(key) {
            guard let object = raw[key] as? [String: Any] else { continue }
            let extra = object.filter { !known.contains($0.key) }
            guard !extra.isEmpty else { continue }
            // An explicit null of another writer equals a key this app leaves out.
            let declared = object.filter { known.contains($0.key) && !($0.value is NSNull) }
            residue.objects[key] = (NSDictionary(dictionary: declared), extra)
        }
        for (key, known) in schema.arraysByID where !dropped.contains(key) {
            guard let array = raw[key] as? [[String: Any]] else { continue }
            var extras: [String: [String: Any]] = [:]
            for entry in array {
                guard let id = (entry["id"] as? String)?.uppercased() else { continue }
                let extra = entry.filter { !known.contains($0.key) }
                if !extra.isEmpty { extras[id] = extra }
            }
            if !extras.isEmpty { residue.entries[key] = extras }
        }
        return residue
    }

    /// The same file may be named through a symbolic link (`/var` and `/private/var`).
    private func key(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }

    private static func stamp(_ url: URL) -> (Date?, Int?) {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.modificationDate] as? Date, (attributes?[.size] as? NSNumber)?.intValue)
    }

    private static func topLevelKey(of error: DecodingError) -> String? {
        switch error {
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context):
            return context.codingPath.first?.stringValue
        case .keyNotFound(let key, let context):
            return context.codingPath.first?.stringValue ?? key.stringValue
        @unknown default: return nil
        }
    }
}

extension Meeting {
    /// Derived from the stored properties, so a newly declared field leaves the carried-over keys automatically.
    static let keySchema = KnownKeySchema(
        keys: KnownKeySchema.labels(of: Meeting()),
        objects: ["diarization": KnownKeySchema.labels(of: DiarizationRun(engine: "", status: .running))],
        arraysByID: ["recordingSessions": KnownKeySchema.labels(of: RecordingSessionInfo(id: UUID(), startedAt: Date(), meetingOffset: 0, automatic: false)),
                     "attachments": KnownKeySchema.labels(of: MeetingAttachment(fileName: "", addedAt: Date()))],
        lenient: ["recordingSessions", "attachments", "chat"])
}

extension AppSettings {
    static let keySchema = KnownKeySchema(keys: Set(CodingKeys.allCases.map(\.rawValue)))
}
