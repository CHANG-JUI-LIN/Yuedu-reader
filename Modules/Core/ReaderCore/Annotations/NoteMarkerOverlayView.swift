import UIKit

/// 畫「這段有筆記」的圓圈標記。位置由 `AnnotationRenderer.noteMarkers` 算好後交進來。
///
/// 和 `InteractionOverlayView` 分開的原因：標註 overlay 是以 (樣式, 顏色) 分層重用的，
/// 而筆記圓圈屬於單一標註、必須畫在所有標註層之上，混進去會被顏色分層切碎。
final class NoteMarkerOverlayView: UIView {
    var markers: [AnnotationRenderer.NoteMarker] = [] {
        didSet {
            guard markers != oldValue else { return }
            isHidden = markers.isEmpty
            setNeedsDisplay()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        // 命中判定由宿主 view 在 handleTap 裡做（它要同時和連結、圖片、註解競爭優先序），
        // 這層只負責畫。
        isUserInteractionEnabled = false
        isHidden = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not used")
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        for marker in markers {
            // `label`，所以夜間主題與各種閱讀底色都能跟著走。
            AnnotationRenderer.drawNoteBadge(in: marker.badgeRect, ink: .label, context: ctx)
        }
    }
}
