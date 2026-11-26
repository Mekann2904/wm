import AppKit
import CoreGraphics
import Foundation
@preconcurrency import ScreenCaptureKit

public struct CornerScanBitmap {
    public let width: Int
    public let height: Int
    public let bytesPerRow: Int
    public let pixels: [UInt8]

    public init(width: Int, height: Int, bytesPerRow: Int? = nil, pixels: [UInt8]) {
        self.width = width
        self.height = height
        self.bytesPerRow = bytesPerRow ?? width * 4
        self.pixels = pixels
    }

    init(image: CGImage) {
        let width = image.width
        let height = image.height
        let bytesPerRow = width * 4
        var data = [UInt8](repeating: 0, count: bytesPerRow * height)
        data.withUnsafeMutableBytes { buffer in
            if let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
        }
        self.init(width: width, height: height, bytesPerRow: bytesPerRow, pixels: data)
    }

    func alpha(x: Int, y: Int) -> Int {
        guard x >= 0, x < width, y >= 0, y < height else { return 0 }
        let base = y * bytesPerRow + x * 4
        guard base + 3 < pixels.count else { return 0 }
        return Int(pixels[base + 3])
    }
}

public enum CornerMeasurement {
    static let scanSize = 160
    static let minimumPoints = 8
    static let maximumFitError = 2.0

    static func estimateRadius(
        _ bitmap: CornerScanBitmap,
        pixelsPerPoint: Double = 1
    ) -> Double? {
        var radii: [Double] = []
        for corner in Corner.allCases {
            if let radius = fitCorner(corner, in: bitmap) {
                radii.append(radius)
            }
        }
        guard !radii.isEmpty else { return nil }
        let mean = radii.reduce(0, +) / Double(radii.count) / max(pixelsPerPoint, 0.0001)
        return (mean * 2).rounded() / 2
    }

    private enum Corner: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight

        func point(_ u: Int, _ v: Int, width: Int, height: Int) -> (x: Int, y: Int) {
            switch self {
            case .topLeft: (u, v)
            case .topRight: (width - 1 - u, v)
            case .bottomLeft: (u, height - 1 - v)
            case .bottomRight: (width - 1 - u, height - 1 - v)
            }
        }
    }

    private static func fitCorner(_ corner: Corner, in bitmap: CornerScanBitmap) -> Double? {
        let limit = min(scanSize, bitmap.width, bitmap.height)
        guard limit > 4 else { return nil }

        func alpha(_ u: Int, _ v: Int) -> Int {
            let p = corner.point(u, v, width: bitmap.width, height: bitmap.height)
            return bitmap.alpha(x: p.x, y: p.y)
        }

        guard alpha(0, 0) < 128 else { return 0 }

        var points: [(u: Double, fy: Double)] = []
        for u in 0..<limit {
            var fy: Int?
            for v in 0..<limit where alpha(u, v) >= 128 {
                fy = v
                break
            }
            if let fy {
                points.append((Double(u), Double(fy)))
                if fy == 0, u > 4 { break }
            }
        }
        guard points.count >= minimumPoints else { return nil }

        var best: (radius: Double, error: Double)?
        for radius in stride(from: 1.0, through: Double(limit), by: 0.5) {
            var residual = 0.0
            for point in points {
                let inside = radius * radius - (point.u - radius) * (point.u - radius)
                let model = inside >= 0 ? radius - inside.squareRoot() : 0
                residual += (point.fy - model) * (point.fy - model)
            }
            let error = (residual / Double(points.count)).squareRoot()
            if best == nil || error < best!.error {
                best = (radius, error)
            }
        }
        guard let best, best.error <= maximumFitError else { return nil }
        return best.radius
    }
}

extension Engine {
    func measureCornerRadii(completion: @escaping (String) -> Void) {
        guard CaptureManager.requestAuthorization() else {
            completion(
                "measure-corners requires Screen Recording permission; grant it (open the overview once) and retry"
            )
            return
        }

        struct Target {
            let id: WindowId
            let owner: String
            let bundle: String?
            let title: String
            let frame: Box
        }
        let targets = catalog.records.values
            .filter { $0.classification != .unmanaged }
            .sorted { $0.ownerName < $1.ownerName }
            .map { Target(id: $0.windowID, owner: $0.ownerName, bundle: $0.resolvedBundleIdentifier(), title: $0.title, frame: $0.frame) }
        guard !targets.isEmpty else {
            completion("no managed windows to measure")
            return
        }

        Task(priority: .userInitiated) {
            var lines: [String] = []
            var suggestions: [(key: String, radius: Double)] = []
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(
                    false,
                    onScreenWindowsOnly: false
                )
                let windows = Dictionary(
                    content.windows.map { (WindowId($0.windowID), $0) },
                    uniquingKeysWith: { first, _ in first }
                )
                for target in targets {
                    let label = target.owner
                        + (target.bundle.map { " (\($0))" } ?? "")
                        + (target.title.isEmpty ? "" : " — \(target.title)")
                    guard let scWindow = windows[target.id] else {
                        lines.append("\(label): not in capture list (closed or minimized)")
                        continue
                    }
                    let filter = SCContentFilter(desktopIndependentWindow: scWindow)
                    let configuration = SCStreamConfiguration()
                    configuration.width = max(Int(target.frame.width.rounded()), 1)
                    configuration.height = max(Int(target.frame.height.rounded()), 1)
                    configuration.showsCursor = false
                    do {
                        let image = try await SCScreenshotManager.captureImage(
                            contentFilter: filter,
                            configuration: configuration
                        )
                        if let radius = CornerMeasurement.estimateRadius(CornerScanBitmap(image: image)) {
                            lines.append("\(label): \(radius) pt")
                            let key = target.bundle ?? (target.owner.isEmpty ? nil : target.owner)
                            if let key, !suggestions.contains(where: { $0.key == key }) {
                                suggestions.append((key, radius))
                            }
                        } else {
                            lines.append("\(label): unknown (capture kept no corner alpha)")
                        }
                    } catch {
                        lines.append("\(label): capture failed (\(error.localizedDescription))")
                    }
                }
            } catch {
                lines.append("SCShareableContent failed: \(error.localizedDescription)")
            }

            var report = lines.joined(separator: "\n")
            if !suggestions.isEmpty {
                let entries = suggestions
                    .sorted { $0.key < $1.key }
                    .map { "\"\($0.key)\" = \($0.radius)" }
                    .joined(separator: "\n")
                report += "\n\nsuggested overrides:\n[border.corner-radius-overrides]\n\(entries)"
            }
            DispatchQueue.main.async {
                completion(report)
            }
        }
    }
}

extension Engine {
    static func resolvedCornerRadius(
        defaultRadius: Double,
        overrides: [String: Double],
        serverRadius: Double?,
        bundleIdentifier: String?,
        ownerName: String?
    ) -> Double {
        if let bundleIdentifier, let radius = overrides[bundleIdentifier] {
            return radius
        }
        if let ownerName, let radius = overrides[ownerName] {
            return radius
        }
        if let serverRadius {
            return serverRadius
        }
        return defaultRadius
    }

    func cornerRadius(for id: WindowId?) -> Double {
        guard let id, let record = catalog.records[id] else {
            return config.border.cornerRadius
        }
        return Engine.resolvedCornerRadius(
            defaultRadius: config.border.cornerRadius,
            overrides: config.border.cornerRadiusOverrides,
            serverRadius: record.serverCornerRadius(),
            bundleIdentifier: record.resolvedBundleIdentifier(),
            ownerName: record.ownerName
        )
    }
}
