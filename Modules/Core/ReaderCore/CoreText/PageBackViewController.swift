import UIKit

/// Mirrored back of the same logical page for UIKit's double-sided curl.
final class PageBackViewController: UIViewController {
    let virtualIndex: Int
    let logicalPageIndex: Int
    let globalPageIndex: Int
    let coreTextReadingPosition: CoreTextReadingPosition?

    private let pageBackgroundColor: UIColor
    private let renderedPageImage: UIImage?
    private let imageView = UIImageView()

    init(
        virtualIndex: Int,
        logicalPageIndex: Int,
        globalPageIndex: Int,
        backgroundColor: UIColor,
        renderedPageImage: UIImage?,
        readingPosition: CoreTextReadingPosition? = nil
    ) {
        self.virtualIndex = virtualIndex
        self.logicalPageIndex = logicalPageIndex
        self.globalPageIndex = globalPageIndex
        self.coreTextReadingPosition = readingPosition
        self.pageBackgroundColor = backgroundColor
        self.renderedPageImage = renderedPageImage
        super.init(nibName: nil, bundle: nil)
        view.backgroundColor = backgroundColor
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not used")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = pageBackgroundColor
        view.isOpaque = true

        if let renderedPageImage {
            imageView.image = renderedPageImage
            imageView.contentMode = .scaleToFill
            imageView.clipsToBounds = true
            imageView.frame = view.bounds
            imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            imageView.transform = CGAffineTransform(scaleX: -1, y: 1)
            view.addSubview(imageView)
        }

        view.accessibilityElementsHidden = true
    }
}

extension PageBackViewController: PageIndexProviding {}
extension PageBackViewController: CoreTextReadingPositionProviding {}
