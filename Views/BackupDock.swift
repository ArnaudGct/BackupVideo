import AppKit
import SwiftUI

@MainActor
final class BackupDock: NSView {
  static let shared = BackupDock()
  private var fraction: Double?
  private var lastCount = 0

  func update(count: Int, progress: Double?) {
    guard lastCount != count || fraction != progress else { return }
    lastCount = count
    fraction = progress
    guard let app = NSApp else { return }
    let tile = app.dockTile
    tile.badgeLabel = count > 0 ? String(count) : nil
    tile.contentView = count > 0 ? self : nil
    tile.display()
  }

  override func draw(_ dirtyRect: NSRect) {
    NSApp.applicationIconImage.draw(in: bounds)
    let d = bounds.width * 0.37
    let rect = NSRect(x: bounds.width * 0.04, y: bounds.height * 0.04, width: d, height: d)
    NSColor.white.setFill()
    NSBezierPath(ovalIn: rect).fill()
    let inner = rect.insetBy(dx: d * 0.08, dy: d * 0.08)
    NSColor(white: 0.84, alpha: 1).setFill()
    NSBezierPath(ovalIn: inner).fill()
    NSColor(Studio.primary).setFill()
    if let fraction {
      let pie = NSBezierPath()
      let center = NSPoint(x: rect.midX, y: rect.midY)
      pie.move(to: center)
      pie.appendArc(withCenter: center, radius: inner.width / 2, startAngle: 90,
        endAngle: 90 - 360 * fraction, clockwise: true)
      pie.close()
      pie.fill()
    } else {
      NSImage(systemSymbolName: "externaldrive", accessibilityDescription: nil)?
        .draw(in: inner.insetBy(dx: 4, dy: 4))
    }
  }
}
