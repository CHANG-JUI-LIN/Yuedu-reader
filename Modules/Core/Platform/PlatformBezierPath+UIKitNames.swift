//
//  PlatformBezierPath+UIKitNames.swift
//  yuedu app
//
//  `UIBezierPath`'s curves on the Mac, so a drawing's path is built by the same code. Its lines and
//  rounded rectangles are YueduCoreTextTypography's.
//

#if canImport(AppKit) && !canImport(UIKit)
import AppKit

extension NSBezierPath {
    func addCurve(to end: CGPoint, controlPoint1: CGPoint, controlPoint2: CGPoint) {
        curve(to: end, controlPoint1: controlPoint1, controlPoint2: controlPoint2)
    }

    func addQuadCurve(to end: CGPoint, controlPoint: CGPoint) {
        curve(to: end, controlPoint: controlPoint)
    }
}
#endif
