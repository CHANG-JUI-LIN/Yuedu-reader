import Foundation
import Nuke

/// The comic pages a book read online leaves behind outside `StorageLocations.mangaCache`.
///
/// `FixedPageImageLoader` loads image pages through Nuke's shared pipeline. Its data loader
/// keeps every page it downloads in an HTTP cache (`URLCache`, 150 MB by default), and the
/// decoded pages stay in the pipeline's memory cache. Neither lives under a directory
/// 快取管理 walks, so they are counted and cleared with 漫畫圖片快取 through this
/// (feedback #331: after 清除所有快取 the pages read online still opened offline).
protocol ComicPageImageCaching: Sendable {
    /// Bytes the HTTP cache holds on disk.
    func diskUsage() -> Int64
    /// Empties the HTTP cache and the decoded pages kept in memory.
    func removeAll()
}

/// The caches of `ImagePipeline.shared`, which only `FixedPageImageLoader` uses: covers go
/// through `CoverImagePipeline` and its own NetworkCovers directory.
struct NukeComicPageImageCache: ComicPageImageCaching {
    let pipeline: ImagePipeline

    init(pipeline: ImagePipeline = .shared) {
        self.pipeline = pipeline
    }

    func diskUsage() -> Int64 {
        Int64(httpCache?.currentDiskUsage ?? 0)
    }

    func removeAll() {
        httpCache?.removeAllCachedResponses()
        pipeline.cache.removeAll()
    }

    /// The pipeline's HTTP cache. Nil when its data loader keeps none: the app never
    /// configures `ImagePipeline.shared`, so today this is `DataLoader.sharedUrlCache`.
    private var httpCache: URLCache? {
        (pipeline.configuration.dataLoader as? DataLoader)?.session.configuration.urlCache
    }
}
