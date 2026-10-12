// SPDX-License-Identifier: GPL-3.0-or-later
//
//  WindowListRow.swift
//  TilingBud
//
//  One row of a window list: the app's icon, its name and the window's title, highlighted under the pointer. The
//  list under a pill and the list beside a control bar icon are built from it, so they look the same.
//

import Cocoa

final class WindowListRow: NSView {
    var onClick: (() -> Void)?

    /// Builds the right-click menu; nil means the row has none
    var menuProvider: (() -> NSMenu?)?

    private var isHovered = false

    /// - Parameters:
    ///   - width: Width of the row; long names and titles are cut at the end
    ///   - isFront: Marks the row of the window in front with a dot
    init(icon: NSImage, app: String, title: String, width: CGFloat, isFront: Bool = false) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 4
        translatesAutoresizingMaskIntoConstraints = false

        let iconView = NSImageView(image: icon)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        iconView.widthAnchor.constraint(equalToConstant: 20).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: 20).isActive = true

        // Left padding (4), icon (20), spacing (8) and a margin on the right
        let textWidth = width - 48
        let appLabel = Self.label(app, font: .systemFont(ofSize: 12, weight: .medium), color: .labelColor, width: textWidth)
        // The app name is the first line; an unknown title leaves the second line blank instead of repeating it
        let titleLabel = Self.label(title.isEmpty ? " " : title, font: .systemFont(ofSize: 11), color: .secondaryLabelColor, width: textWidth)
        let text = NSStackView(views: [appLabel, titleLabel])
        text.orientation = .vertical
        text.spacing = 2
        text.alignment = .leading

        var views: [NSView] = [iconView, text]
        if isFront {
            let dot = NSTextField(labelWithString: "●")
            dot.font = .systemFont(ofSize: 9)
            dot.textColor = .controlAccentColor
            dot.setAccessibilityLabel(String(localized: "In front"))
            views.append(dot)
        }
        let container = NSStackView(views: views)
        container.orientation = .horizontal
        container.spacing = 8
        container.alignment = .centerY
        container.translatesAutoresizingMaskIntoConstraints = false
        addSubview(container)
        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            container.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            container.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            widthAnchor.constraint(equalToConstant: width)
        ])
    }

    required init?(coder: NSCoder) { nil }

    private static func label(_ text: String, font: NSFont, color: NSColor, width: CGFloat) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.alignment = .left
        label.widthAnchor.constraint(lessThanOrEqualToConstant: width).isActive = true
        return label
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        menuProvider?()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        // The standard selection color, lightly
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.1).cgColor
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    override func mouseDown(with event: NSEvent) {
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.2).cgColor
    }

    override func mouseUp(with event: NSEvent) {
        if isHovered {
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.1).cgColor
            onClick?()
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
        }
    }
}
