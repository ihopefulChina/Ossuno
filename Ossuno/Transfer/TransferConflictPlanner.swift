import Foundation

enum TransferConflictResolution: Equatable, Sendable {
    case useOriginal
    case skip
    case renamed(String)
    case ask
}

enum TransferConflictPlanner {
    static func plan(
        keys: [String],
        existing: Set<String>,
        policy: TransferConflictPolicy,
        folderRoots: [String] = [],
        identity: (String) -> String = { $0 },
        isOccupied: (String) -> Bool = { _ in false }
    ) -> [TransferConflictResolution] {
        let existingNames = Set(existing.map(identity))
        var workingKeys = keys
        if policy == .keepBoth {
            let roots = folderRoots.filter { $0.hasSuffix("/") && !$0.isEmpty }
                .sorted { $0.count > $1.count }
            let originalRoots = Set(roots.map(identity))
            var usedRoots = existingNames
            for root in roots {
                let name = identity(root)
                if isOccupied(root) || prefixOccupied(name, existing: usedRoots) {
                    let renamed = availableKey(for: root, existing: usedRoots.union(originalRoots),
                                               identity: identity, isOccupied: isOccupied)
                    usedRoots.insert(identity(renamed))
                    for index in workingKeys.indices {
                        workingKeys[index] = replacePrefix(workingKeys[index], from: root, to: renamed)
                    }
                } else {
                    usedRoots.insert(name)
                }
            }
        }

        // Numbered alternatives may never take an original name from a later item.
        var reserved = existingNames.union(workingKeys.map(identity))
        var assigned = Set<String>()
        return zip(keys, workingKeys).map { original, key in
            let name = identity(key)
            let duplicate = !assigned.insert(name).inserted
            if duplicate || existingNames.contains(name) || isOccupied(key) {
                switch policy {
                case .ask: return .ask
                case .skip: return .skip
                case .replace where !duplicate: break
                case .replace, .keepBoth:
                    let renamed = availableKey(for: key, existing: reserved,
                                               identity: identity, isOccupied: isOccupied)
                    reserved.insert(identity(renamed))
                    return .renamed(renamed)
                }
            }
            return original == key ? .useOriginal : .renamed(key)
        }
    }

    /// Top-level folders represented by keys whose relative path under the
    /// destination prefix contains a slash. A file dropped into the current
    /// folder has no slash and must not be treated as renaming that folder.
    static func folderRoots(for keys: [String], destinationPrefix: String) -> [String] {
        var roots = Set<String>()
        for key in keys {
            let relative = PathTemplate.relative(key, under: destinationPrefix)
            guard relative.contains("/") else { continue }
            guard let first = relative.split(separator: "/").first, !first.isEmpty else { continue }
            roots.insert(PathTemplate.join(destinationPrefix, key: String(first)) + "/")
        }
        return Array(roots)
    }

    /// Date templates rewrite the first path segment, so they must not be
    /// treated as a dropped Finder folder. An empty template still keeps the
    /// dropped folder name, including uploads to the bucket root.
    static func folderRoots(
        for keys: [String],
        destinationPrefix: String,
        applyTemplate: Bool,
        template: String
    ) -> [String] {
        if applyTemplate, !template.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return []
        }
        return folderRoots(for: keys, destinationPrefix: destinationPrefix)
    }

    /// Occupancy used when confirming a folder name after keep-both. Child
    /// destination keys in the same batch must not count: they live under this
    /// folder and would otherwise force an extra " 2".
    static func reservedForConfirmingFolder(
        occupied: Set<String>,
        otherFolderDestinations: [String]
    ) -> Set<String> {
        occupied.union(otherFolderDestinations)
    }

    static func availableKey(
        for key: String, existing: Set<String>,
        identity: (String) -> String = { $0 },
        isOccupied: (String) -> Bool = { _ in false }
    ) -> String {
        let isFolder = key.hasSuffix("/")
        func isTaken(_ candidate: String) -> Bool {
            let name = identity(candidate)
            return isOccupied(candidate) || (isFolder ? prefixOccupied(name, existing: existing) : existing.contains(name))
        }
        guard isTaken(key) else { return key }
        let trimmed = isFolder ? String(key.dropLast()) : key
        let parent = PathTemplate.parentPrefix(trimmed)
        let leaf = PathTemplate.lastComponent(trimmed)
        let stem: String
        let suffix: String
        if isFolder {
            stem = leaf
            suffix = ""
        } else {
            let ns = leaf as NSString
            let ext = ns.pathExtension
            stem = ns.deletingPathExtension
            suffix = ext.isEmpty ? "" : ".\(ext)"
        }
        var number = 2
        while true {
            var candidate = PathTemplate.join(parent, key: "\(stem) \(number)\(suffix)")
            if isFolder { candidate += "/" }
            if !isTaken(candidate) { return candidate }
            number += 1
        }
    }

    /// A folder collides when that prefix already exists, or any child key
    /// lives under it. Finder-style keep-both then renames the whole folder.
    static func prefixOccupied(_ prefix: String, existing: Set<String>) -> Bool {
        if existing.contains(prefix) { return true }
        guard prefix.hasSuffix("/") else { return false }
        return existing.contains { key in
            key.hasPrefix(prefix)
        }
    }

    static func replacePrefix(_ key: String, from: String, to: String) -> String {
        if key == from { return to }
        guard from.hasSuffix("/"), to.hasSuffix("/"), key.hasPrefix(from) else {
            return key
        }
        return to + String(key.dropFirst(from.count))
    }

    /// Keep-both for a mixed file/folder move: rename colliding folders as a
    /// unit, then number remaining file collisions like Finder.
    static func resolveKeepBoth(
        mappings: [(source: String, destination: String)],
        folderMoves: [(source: String, destination: String)],
        existing: Set<String>
    ) -> (
        mappings: [(source: String, destination: String)],
        folderMoves: [(source: String, destination: String)]
    ) {
        var resultMappings = mappings
        var resultFolders = folderMoves

        for folderIndex in resultFolders.indices {
            let pair = resultFolders[folderIndex]
            guard prefixOccupied(pair.destination, existing: existing) else { continue }
            var nameReserved = existing
            for otherIndex in resultFolders.indices where otherIndex != folderIndex {
                nameReserved.insert(resultFolders[otherIndex].destination)
            }
            for mapping in resultMappings {
                let underFolder = mapping.source == pair.source
                    || mapping.source.hasPrefix(pair.source)
                if !underFolder {
                    nameReserved.insert(mapping.destination)
                }
            }
            let renamed = availableKey(for: pair.destination, existing: nameReserved)
            for mappingIndex in resultMappings.indices {
                let source = resultMappings[mappingIndex].source
                if source == pair.source || source.hasPrefix(pair.source) {
                    resultMappings[mappingIndex].destination = replacePrefix(
                        resultMappings[mappingIndex].destination,
                        from: pair.destination,
                        to: renamed
                    )
                }
            }
            resultFolders[folderIndex].destination = renamed
        }

        var reserved = existing.union(Set(resultMappings.map(\.destination)))
        for index in resultMappings.indices {
            let destination = resultMappings[index].destination
            guard existing.contains(destination) else { continue }
            let renamed = availableKey(for: destination, existing: reserved)
            reserved.remove(destination)
            reserved.insert(renamed)
            resultMappings[index].destination = renamed
        }
        return (resultMappings, resultFolders)
    }
}

/// Assign local names one directory at a time. Files and directories share
/// the same namespace on disk, unlike OSS keys and prefixes.
struct LocalDownloadPaths {
    let caseSensitive: Bool

    init(volumeAt root: URL) {
        let values = try? root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        caseSensitive = values?.volumeSupportsCaseSensitiveNames == true
    }

    func identity(_ path: String) -> String {
        caseSensitive ? path : path.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }

    func keepBoth(
        keys: [String], folderRoots: Set<String> = [],
        isOccupied: (String) -> Bool = { _ in false },
        blocksDirectory: (String) -> Bool = { _ in false }
    ) -> [TransferConflictResolution] {
        struct Children {
            var files: [Int] = []
            var directories: Set<String> = []
        }
        var children: [String: Children] = [:]
        for (index, key) in keys.enumerated() {
            var parent = ""
            for component in key.split(separator: "/").dropLast() {
                let leaf = String(component)
                children[parent, default: Children()].directories.insert(leaf)
                parent += leaf + "/"
            }
            children[parent, default: Children()].files.append(index)
        }
        var destinations = ["": ""]
        var result = Array(repeating: TransferConflictResolution.useOriginal, count: keys.count)
        // A prefix sorts before its descendants, so its destination is known.
        for parent in children.keys.sorted() {
            guard let group = children[parent], let destination = destinations[parent] else { continue }
            let fileNames = group.files.map { PathTemplate.lastComponent(keys[$0]) }
            let original = Set((fileNames + group.directories.sorted()).map(identity))
            var assigned = Set<String>()

            func assign(_ leaf: String, directory: Bool) -> String {
                let seed = directory ? leaf + "/" : leaf
                let unique = TransferConflictPlanner.availableKey(for: seed, existing: [], isOccupied: { candidate in
                    let name = directory ? String(candidate.dropLast()) : candidate
                    let id = identity(name)
                    if assigned.contains(id) || (candidate != seed && original.contains(id)) { return true }
                    let path = destination + name
                    if !directory { return isOccupied(path) }
                    if candidate != seed || folderRoots.contains(parent + seed) { return isOccupied(path + "/") }
                    return blocksDirectory(path)
                })
                let name = directory ? String(unique.dropLast()) : unique
                assigned.insert(identity(name))
                return destination + name
            }

            for (index, leaf) in zip(group.files, fileNames) {
                let path = assign(leaf, directory: false)
                if path != keys[index] { result[index] = .renamed(path) }
            }
            for leaf in group.directories.sorted() {
                destinations[parent + leaf + "/"] = assign(leaf, directory: true) + "/"
            }
        }
        return result
    }
}
