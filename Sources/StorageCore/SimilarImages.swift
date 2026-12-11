import Foundation
import Vision
import ImageIO

/// Pictures that look nearly the same: bursts, re-saves, resized copies. Computed on this Mac only.
public enum SimilarImages {
    static let endings: Set<String> = ["jpg", "jpeg", "png", "heic", "tif", "tiff"]
    public static let limit = 3000
    /// Measured on test pictures: resized or re-saved copies stay under 0.2, and unrelated ones came as close as 0.236.
    /// Crops and burst shots can therefore be missed.
    public static let strict: Float = 0.2

    private static func print_(_ path: String) -> VNFeaturePrintObservation? {
        autoreleasepool {
            // A small version is enough and much faster.
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceThumbnailMaxPixelSize: 320,
                                            kCGImageSourceCreateThumbnailWithTransform: true]
            guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            let request = VNGenerateImageFeaturePrintRequest()
            try? VNImageRequestHandler(cgImage: image).perform([request])
            return request.results?.first
        }
    }

    /// Groups by distance to the first picture of a group, so unlike pictures cannot chain together.
    static func group(count: Int, distance: (Int, Int) -> Float, threshold: Float) -> [[Int]] {
        var used = Set<Int>()
        var groups: [[Int]] = []
        for i in 0..<count where !used.contains(i) {
            var members = [i]
            for j in (i + 1)..<max(count, i + 1) where !used.contains(j) && distance(i, j) <= threshold {
                members.append(j)
                used.insert(j)
            }
            if members.count > 1 { groups.append(members) }
        }
        return groups
    }

    public static func find(_ roots: [String], excluded: Exclusions = Exclusions(), threshold: Float = strict,
                            minimum: Int64 = 100_000, cancelled: () -> Bool = { false },
                            progress: (Int, Int) -> Void = { _, _ in }) -> [DuplicateGroup] {
        var files: [FileEntry] = []
        FileSearch.walk(roots, minimum: minimum, excluded: excluded, cancelled: cancelled) { path, st in
            guard endings.contains((path as NSString).pathExtension.lowercased()) else { return }
            files.append(FileEntry(path: path, size: Int64(st.st_size),
                                   date: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)), dateKind: "Changed"))
        }
        // The largest pictures first: if there are too many, those matter most.
        files = Array(files.sorted { $0.size > $1.size }.prefix(limit))
        var kept: [FileEntry] = []
        var prints: [VNFeaturePrintObservation] = []
        for (index, file) in files.enumerated() {
            if cancelled() { return [] }
            if index % 50 == 0 { progress(index, files.count) }
            if let p = print_(file.path) {
                kept.append(file)
                prints.append(p)
            }
        }
        let groups = group(count: kept.count, distance: { i, j in
            var d = Float.greatestFiniteMagnitude
            try? prints[i].computeDistance(&d, to: prints[j])
            return d
        }, threshold: threshold)
        return groups.map { members in
            let list = members.map { kept[$0] }.sorted { $0.size > $1.size }
            return DuplicateGroup(files: list, reclaimable: list.dropFirst().reduce(0) { $0 + $1.size })
        }.sorted { $0.reclaimable > $1.reclaimable }
    }
}
