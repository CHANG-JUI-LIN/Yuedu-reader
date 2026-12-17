import Foundation
import Nuke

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
