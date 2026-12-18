import AppKit

enum CaptureColorSpace {
    static func name(isWideGamut: Bool) -> CFString {
        isWideGamut ? CGColorSpace.displayP3 : CGColorSpace.sRGB
    }

    @MainActor
    static func isWideGamut(windowFrame: CGRect) -> Bool {
        let screens = NSScreen.screens.map { (frame: $0.frame, isWideGamut: $0.canRepresent(.p3)) }
        return isWideGamut(windowFrame: windowFrame, screens: screens)
    }

    static func isWideGamut(windowFrame: CGRect, screens: [(frame: CGRect, isWideGamut: Bool)]) -> Bool {
        guard let primary = screens.first else { return false }
        // SCWindow uses Quartz coordinates. NSScreen measures Y from the bottom of the primary display.
        let bounds = ScreenCaptureCoordinateConverter.adjustedRect(for: windowFrame, screenFrame: primary.frame)
        return screens.contains { $0.isWideGamut && !bounds.intersection($0.frame).isEmpty }
    }
}
