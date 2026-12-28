import Foundation
import Observation

@MainActor
@Observable
final class PlaybackQueue {
    static let shared = PlaybackQueue()

    private(set) var items: [VideoCard] = [] {
        didSet { syncDerivedState() }
    }
    private(set) var currentIndex: Int = 0 {
        didSet { syncDerivedState() }
    }
    private(set) var title: String = "播放队列"
    private(set) var currentVideo: VideoCard?
    private(set) var hasNext: Bool = false
    private(set) var hasPrevious: Bool = false
    private(set) var isEmpty: Bool = true

    private var removedCurrentNextIndex: Int?

    init() {}

    @discardableResult
    func start(
        videos: [VideoCard],
        title: String = "播放队列",
        startIndex: Int = 0,
        reversed: Bool = false
    ) -> VideoCard? {
        var seen = Set<String>()
        let unique = videos.filter { !$0.bvid.isEmpty && seen.insert($0.bvid).inserted }
        guard !unique.isEmpty else {
            clear()
            return nil
        }

        let ordered = reversed ? Array(unique.reversed()) : unique
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = trimmedTitle.isEmpty ? "播放队列" : trimmedTitle
        removedCurrentNextIndex = nil
        self.items = ordered
        self.currentIndex = min(max(0, startIndex), ordered.count - 1)
        return currentVideo
    }

    @discardableResult
    func nextVideo() -> VideoCard? {
        let nextIndex = removedCurrentNextIndex ?? (currentIndex + 1)
        guard items.indices.contains(nextIndex) else { return nil }
        removedCurrentNextIndex = nil
        currentIndex = nextIndex
        return currentVideo
    }

    @discardableResult
    func previousVideo() -> VideoCard? {
        let previousIndex = (removedCurrentNextIndex ?? currentIndex) - 1
        guard items.indices.contains(previousIndex) else { return nil }
        removedCurrentNextIndex = nil
        currentIndex = previousIndex
        return currentVideo
    }

    @discardableResult
    func jump(to index: Int) -> VideoCard? {
        guard items.indices.contains(index) else { return nil }
        removedCurrentNextIndex = nil
        currentIndex = index
        return currentVideo
    }

    func remove(at offsets: IndexSet) {
        let valid = offsets.filter { items.indices.contains($0) }
        guard !valid.isEmpty else { return }
        let anchor = removedCurrentNextIndex ?? currentIndex
        let removedBeforeCurrent = valid.filter { $0 < anchor }.count
        let removesCurrent = removedCurrentNextIndex == nil && valid.contains(currentIndex)
        var updated = items
        for index in valid.sorted(by: >) {
            updated.remove(at: index)
        }
        if removesCurrent || removedCurrentNextIndex != nil {
            removedCurrentNextIndex = max(0, anchor - removedBeforeCurrent)
            items = updated
            currentIndex = -1
        } else {
            items = updated
            currentIndex = max(0, currentIndex - removedBeforeCurrent)
        }
    }

    func reverseOrder() {
        guard items.count > 1 else { return }
        let activeBVID = currentVideo?.bvid
        if let nextIndex = removedCurrentNextIndex {
            removedCurrentNextIndex = items.count - nextIndex
            items = Array(items.reversed())
            currentIndex = -1
            return
        }
        items = Array(items.reversed())
        if let activeBVID, let newIndex = items.firstIndex(where: { $0.bvid == activeBVID }) {
            currentIndex = newIndex
        } else {
            currentIndex = 0
        }
    }

    func syncCurrent(bvid: String) {
        guard let index = items.firstIndex(where: { $0.bvid == bvid }) else { return }
        removedCurrentNextIndex = nil
        currentIndex = index
    }

    func clear() {
        removedCurrentNextIndex = nil
        items = []
        currentIndex = 0
        title = "播放队列"
    }

    private func syncDerivedState() {
        isEmpty = items.isEmpty
        if let nextIndex = removedCurrentNextIndex {
            currentVideo = nil
            hasNext = items.indices.contains(nextIndex)
            hasPrevious = nextIndex > 0 && !items.isEmpty
        } else if items.indices.contains(currentIndex) {
            currentVideo = items[currentIndex]
            hasNext = currentIndex + 1 < items.count
            hasPrevious = currentIndex > 0
        } else {
            currentVideo = nil
            hasNext = false
            hasPrevious = false
        }
    }
}
