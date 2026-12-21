import UIKit

/// Placeholder ViewController shown when a chapter's layout has not yet been computed (displays chapter title + loading indicator).
final class PlaceholderPageViewController: UIViewController {
    private let titleLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private(set) var globalPageIndex: Int
    private(set) var coreTextReadingPosition: CoreTextReadingPosition?
    /// VoiceOver-originated reader commands — see `configureAccessibility`.
    var onAccessibilityAction: ((TouchAction) -> Void)?
    /// Where VoiceOver lands when the page appears (`ReaderPageVoiceOverFocus`).
    weak var voiceOverFocus: ReaderPageVoiceOverFocus?

    private let themeBackgroundColor: UIColor
    private let themeTextColor: UIColor
    /// The reader background artwork, when one is set. A laid-out page draws it
    /// itself (`BrowserLayoutPageView.draw`), so without it here the 載入中 page was the
    /// one surface in the book still painted a flat colour.
    private let readerBackgroundImage: UIImage?

    init(
        chapterTitle: String = "",
        globalPage: Int = 0,
        readingPosition: CoreTextReadingPosition? = nil,
        themeBackgroundColor: UIColor = .systemBackground,
        themeTextColor: UIColor = .label,
        readerBackgroundImage: UIImage? = nil
    ) {
        self.globalPageIndex = globalPage
        self.coreTextReadingPosition = readingPosition
        self.themeBackgroundColor = themeBackgroundColor
        self.themeTextColor = themeTextColor
        self.readerBackgroundImage = readerBackgroundImage
        super.init(nibName: nil, bundle: nil)
        titleLabel.text = chapterTitle
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not used")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = themeBackgroundColor
        installBackgroundImageIfNeeded()

        titleLabel.font = .systemFont(ofSize: 16, weight: .medium)
        titleLabel.textColor = themeTextColor.withAlphaComponent(0.5)
        titleLabel.textAlignment = .center
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        spinner.color = themeTextColor.withAlphaComponent(0.6)
        spinner.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(titleLabel)
        view.addSubview(spinner)

        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            titleLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            titleLabel.topAnchor.constraint(equalTo: spinner.bottomAnchor, constant: 12),
            titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            titleLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
        ])
        spinner.startAnimating()
        configureAccessibility()
    }

    /// Aspect-fill and centred, matching `ReaderPageBackground.imageRect`
    /// exactly so the artwork does not jump when the real page replaces this one.
    private func installBackgroundImageIfNeeded() {
        guard let readerBackgroundImage else { return }
        let imageView = UIImageView(image: readerBackgroundImage)
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.isAccessibilityElement = false
        view.addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: view.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    /// Read as one element so VoiceOver announces "<chapter> 載入中…" instead of
    /// landing on a silent spinner, and keep the reader commands reachable — a
    /// blind user must not be stranded on a loading page with no way back to the
    /// toolbar. Mirrors `BrowserLayoutPageView`'s accessibility contract.
    private func configureAccessibility() {
        view.isAccessibilityElement = true
        view.accessibilityTraits = .staticText
        let title = titleLabel.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let loading = localized("載入中…")
        view.accessibilityLabel = title.isEmpty ? loading : "\(title)，\(loading)"
        view.accessibilityHint = localized("點兩下展開閱讀工具，三指左右滑動翻頁")
        view.accessibilityCustomActions = [
            accessibilityAction(named: localized("選單"), action: .toggleMenu),
            accessibilityAction(named: localized("目錄"), action: .tableOfContents),
        ]
    }

    private func accessibilityAction(
        named name: String,
        action: TouchAction
    ) -> UIAccessibilityCustomAction {
        UIAccessibilityCustomAction(name: name) { [weak self] _ in
            guard let handler = self?.onAccessibilityAction else { return false }
            handler(action)
            return true
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        voiceOverFocus?.pageDidAppear(view, at: coreTextReadingPosition, isPlaceholder: true)
    }
}

extension PlaceholderPageViewController: PageIndexProviding {}
extension PlaceholderPageViewController: CoreTextReadingPositionProviding {}
