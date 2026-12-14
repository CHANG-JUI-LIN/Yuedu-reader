//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import func AVFoundation.AVMakeRect
import Foundation
#if canImport(UIKit)
import UIKit

/// The image type Readium takes and returns: `UIImage` on iOS. (Yuedu patch for macOS.)
public typealias ReadiumImage = UIImage
#elseif canImport(AppKit)
import AppKit

/// The image type Readium takes and returns: `NSImage` on macOS. (Yuedu patch for macOS.)
public typealias ReadiumImage = NSImage
#endif

extension ReadiumImage {
    func scaleToFit(maxSize: CGSize) -> ReadiumImage {
        if size.width <= maxSize.width, size.height <= maxSize.height {
            return self
        }

        let targetRect = AVMakeRect(aspectRatio: size, insideRect: CGRect(origin: .zero, size: maxSize))
        #if canImport(UIKit)
        let renderer = UIGraphicsImageRenderer(size: targetRect.size)
        return renderer.image { _ in
            draw(in: targetRect)
        }
        #else
        // The canvas is targetRect.size, so draw at its origin: targetRect's own origin
        // centres it in maxSize and would shift the cover off this smaller canvas.
        return NSImage(size: targetRect.size, flipped: false) { canvas in
            self.draw(in: canvas)
            return true
        }
        #endif
    }
}

#if !canImport(UIKit) && canImport(AppKit)
extension NSImage {
    /// UIKit's `UIImage(cgImage:)`: one point per pixel. (Yuedu patch for macOS.)
    convenience init(cgImage: CGImage) {
        self.init(cgImage: cgImage, size: .zero)
    }

    /// UIKit's `UIImage.pngData()`. (Yuedu patch for macOS.)
    func pngData() -> Data? {
        guard let cgImage = cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])
    }
}
#endif
