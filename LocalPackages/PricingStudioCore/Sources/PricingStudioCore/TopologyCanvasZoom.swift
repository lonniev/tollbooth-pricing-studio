import Foundation

/// Zoom and fit-to-screen math for the Network Topology canvas.
public enum TopologyCanvasZoom {
    public static let minScale: Double = 0.25
    public static let maxScale: Double = 2.4
    public static let zoomStep: Double = 1.2
    public static let fitPadding: Double = 16

    public static func clamp(_ scale: Double) -> Double {
        min(maxScale, max(minScale, scale))
    }

    public static func zoomedIn(from scale: Double) -> Double {
        clamp(scale * zoomStep)
    }

    public static func zoomedOut(from scale: Double) -> Double {
        clamp(scale / zoomStep)
    }

    /// Scale that fits `content` inside `viewport` with a little padding.
    /// Zero or negative bounds fall back to 1.0, then clamp.
    public static func fitScale(
        viewportWidth: Double,
        viewportHeight: Double,
        contentWidth: Double,
        contentHeight: Double,
        padding: Double = fitPadding
    ) -> Double {
        guard viewportWidth > 0, viewportHeight > 0, contentWidth > 0, contentHeight > 0 else {
            return clamp(1)
        }
        let innerWidth = max(viewportWidth - padding * 2, 1)
        let innerHeight = max(viewportHeight - padding * 2, 1)
        let raw = min(innerWidth / contentWidth, innerHeight / contentHeight)
        return clamp(raw)
    }
}
