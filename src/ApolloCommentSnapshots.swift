//
//  ApolloCommentSnapshots.swift
//  Apollo-Reborn
//
//  Removes posts from Apollo's NewCommentsTracker, which keeps the comment
//  count each post had when its thread was last closed. Apollo has no way to
//  remove one. `snapshots` is an inline OrderedDictionary<String,
//  PostCommentsSnapshot> from a module the tweak cannot name, but Apollo saves
//  it to defaults with a default JSONEncoder and loads it back with a default
//  JSONDecoder, so a filtered copy of that JSON decodes as the property's own
//  type (found through Mirror) and replaces it.
//

import Foundation

private let apolloCommentSnapshotsKey = "PostCommentsSnapshots"

private func apolloFilterCommentSnapshots(_ data: Data, _ removes: (String) -> Bool) -> (data: Data, removed: Int)? {
    // ["abc123", {"totalComments": 42, "timestamp": ...}, ...]
    guard let entries = (try? JSONSerialization.jsonObject(with: data)) as? [Any],
          entries.count % 2 == 0 else { return nil }
    var kept: [Any] = []
    kept.reserveCapacity(entries.count)
    var removed = 0
    for index in stride(from: 0, to: entries.count, by: 2) {
        if let postID = entries[index] as? String, removes(postID) {
            removed += 1
        } else {
            kept.append(entries[index])
            kept.append(entries[index + 1])
        }
    }
    if removed == 0 { return (data, 0) }
    guard let filtered = try? JSONSerialization.data(withJSONObject: kept) else { return nil }
    return (filtered, removed)
}

private func apolloReplaceCommentSnapshots<Snapshots: Codable>(
    _ current: Snapshots,
    _ storage: UnsafeMutableRawPointer,
    _ storageSize: Int,
    _ removes: (String) -> Bool
) -> Int {
    guard MemoryLayout<Snapshots>.size == storageSize,
          let data = try? JSONEncoder().encode(current),
          let result = apolloFilterCommentSnapshots(data, removes) else { return -1 }
    if result.removed == 0 { return 0 }
    guard let replacement = try? JSONDecoder().decode(Snapshots.self, from: result.data) else { return -1 }
    storage.assumingMemoryBound(to: Snapshots.self).pointee = replacement
    // Apollo only writes defaults when it saves a snapshot. The filtered JSON
    // just decoded as its own type, so it loads back the same way.
    UserDefaults.standard.set(result.data, forKey: apolloCommentSnapshotsKey)
    return result.removed
}

// Call on the tracker's queue, with `storage` at its `snapshots` ivar and
// `storageSize` the bytes up to the next ivar. A nil tracker has not been
// created yet, so only the defaults it will load from are filtered. `postIDs`
// is an unretained NSArray of bare IDs; nil removes every snapshot. Returns
// how many were removed, or -1 when nothing could be changed.
@_cdecl("ApolloSwiftRemoveCommentSnapshots")
public func ApolloSwiftRemoveCommentSnapshots(
    _ tracker: UnsafeRawPointer?,
    _ storage: UnsafeMutableRawPointer?,
    _ storageSize: Int,
    _ postIDsArray: UnsafeRawPointer?
) -> Int {
    let postIDs: Set<String>? = postIDsArray.map {
        Set(Unmanaged<NSArray>.fromOpaque($0).takeUnretainedValue().compactMap { $0 as? String })
    }
    let removes: (String) -> Bool = { key in
        guard let postIDs else { return true }
        return postIDs.contains(key.hasPrefix("t3_") ? String(key.dropFirst(3)) : key)
    }

    guard let tracker else {
        let defaults = UserDefaults.standard
        guard let data = defaults.data(forKey: apolloCommentSnapshotsKey) else { return 0 }
        guard let result = apolloFilterCommentSnapshots(data, removes) else { return -1 }
        if result.removed > 0 { defaults.set(result.data, forKey: apolloCommentSnapshotsKey) }
        return result.removed
    }
    let object = Unmanaged<AnyObject>.fromOpaque(tracker).takeUnretainedValue()
    guard let storage,
          let current = Mirror(reflecting: object).children
            .first(where: { $0.label == "snapshots" })?.value as? any Codable else { return -1 }
    return apolloReplaceCommentSnapshots(current, storage, storageSize, removes)
}
