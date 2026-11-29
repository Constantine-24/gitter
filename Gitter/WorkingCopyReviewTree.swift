import Foundation
import GitCore

struct WorkingCopyReviewFile: Identifiable {
    let id: Data
    let path: String
    var staged: FileStatus?
    var unstaged: FileStatus?
}

struct WorkingCopyReviewNode: Identifiable {
    enum ID: Hashable {
        case folder(Data)
        case file(Data)
    }

    let id: ID
    let name: String
    let children: [Self]?
}

/// Use Git's UTF-8 path bytes throughout. Swift String equality would merge canonically
/// equivalent names, and a file deleted from the index can also name a new folder on disk.
struct WorkingCopyReviewTree {
    let roots: [WorkingCopyReviewNode]
    let folderIDs: Set<Data>
    private let files: [Data: WorkingCopyReviewFile]

    var firstFile: WorkingCopyReviewFile? {
        var node = roots.first
        while let child = node?.children?.first { node = child }
        guard case let .file(id) = node?.id else { return nil }
        return files[id]
    }

    func file(id: Data) -> WorkingCopyReviewFile? { files[id] }

    init(files statuses: [FileStatus]) {
        var files = [Data: WorkingCopyReviewFile]()
        for status in statuses {
            let id = Data(status.path.utf8)
            var file = files[id] ?? WorkingCopyReviewFile(id: id, path: status.path)
            if status.staged != nil { file.staged = status }
            if status.unstaged != nil { file.unstaged = status }
            files[id] = file
        }
        self.init(entries: files)
    }

    init(paths: [String]) {
        var files = [Data: WorkingCopyReviewFile]()
        for path in paths {
            let id = Data(path.utf8)
            files[id] = WorkingCopyReviewFile(id: id, path: path)
        }
        self.init(entries: files)
    }

    private init(entries files: [Data: WorkingCopyReviewFile]) {
        var folders = Set<Data>()
        var childFolders = [Data: [Data]]()
        var childFiles = [Data: [Data]]()
        for id in files.keys {
            var parent = Data()
            // A trailing slash marks a leaf for an embedded repository.
            for index in id.indices where id[index] == 47 && index + 1 < id.endIndex {
                let folder = Data(id[..<index])
                if folders.insert(folder).inserted {
                    childFolders[parent, default: []].append(folder)
                }
                parent = folder
            }
            childFiles[parent, default: []].append(id)
        }

        func nodes(in parent: Data) -> [WorkingCopyReviewNode] {
            let start = parent.isEmpty ? 0 : parent.count + 1
            let directories = (childFolders[parent] ?? []).sorted(by: { $0.lexicographicallyPrecedes($1) })
            let leaves = (childFiles[parent] ?? []).sorted(by: { $0.lexicographicallyPrecedes($1) })
            return directories.map {
                WorkingCopyReviewNode(id: .folder($0), name: String(decoding: $0[start...], as: UTF8.self), children: nodes(in: $0))
            } + leaves.map {
                WorkingCopyReviewNode(id: .file($0), name: String(decoding: $0[start...], as: UTF8.self), children: nil)
            }
        }

        self.files = files
        folderIDs = folders
        roots = nodes(in: Data())
    }
}

struct WorkingCopyReviewDisclosure {
    var expanded = Set<Data>()
    private var knownFolders = Set<Data>()
    private var previousSelection: Data?

    mutating func update(_ tree: WorkingCopyReviewTree, selection: Data?) {
        expanded.formIntersection(tree.folderIDs)
        for root in tree.roots {
            if case let .folder(id) = root.id, !knownFolders.contains(id) { expanded.insert(id) }
        }
        if let selection, selection != previousSelection {
            for index in selection.indices where selection[index] == 47 && index + 1 < selection.endIndex {
                let ancestor = Data(selection[..<index])
                if tree.folderIDs.contains(ancestor) { expanded.insert(ancestor) }
            }
        }
        knownFolders = tree.folderIDs
        previousSelection = selection
    }
}
