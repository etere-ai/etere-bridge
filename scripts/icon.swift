// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani
//
// Draws App/AppIcon.icns: a stick, and what it hears going out both ways.
//   swift scripts/icon.swift App/AppIcon.icns

import AppKit

func draw(_ side: Int) -> Data {
    let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: picture)!
    NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: CGFloat(side) / 1024, y: CGFloat(side) / 1024)

    let plate = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGradient(starting: NSColor(red: 0.10, green: 0.30, blue: 0.34, alpha: 1),
               ending: NSColor(red: 0.04, green: 0.13, blue: 0.17, alpha: 1))!.draw(in: plate, angle: -90)

    let cream = NSColor(red: 0.96, green: 0.92, blue: 0.82, alpha: 1), amber = NSColor(red: 0.98, green: 0.66, blue: 0.22, alpha: 1)
    cream.setFill()
    NSBezierPath(roundedRect: NSRect(x: 442, y: 330, width: 140, height: 270), xRadius: 26, yRadius: 26).fill()
    NSBezierPath(rect: NSRect(x: 467, y: 240, width: 90, height: 78)).fill()
    NSBezierPath(rect: NSRect(x: 499, y: 612, width: 26, height: 90)).fill()
    amber.setFill()
    NSBezierPath(ovalIn: NSRect(x: 478, y: 690, width: 68, height: 68)).fill()
    amber.setStroke()
    for (radius, alpha) in [(130.0, 1.0), (215.0, 0.75), (300.0, 0.5)] {
        amber.withAlphaComponent(alpha).setStroke()
        for middle in [0.0, 180.0] {
            let wave = NSBezierPath()
            wave.appendArc(withCenter: NSPoint(x: 512, y: 724), radius: radius, startAngle: middle - 32, endAngle: middle + 32)
            wave.lineWidth = 34
            wave.lineCapStyle = .round
            wave.stroke()
        }
    }
    context.flushGraphics()
    return picture.representation(using: .png, properties: [:])!
}

let set = FileManager.default.temporaryDirectory.appending(path: "AppIcon-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for side in [16, 32, 128, 256, 512] {
    try draw(side).write(to: set.appending(path: "icon_\(side)x\(side).png"))
    try draw(side * 2).write(to: set.appending(path: "icon_\(side)x\(side)@2x.png"))
}
let iconutil = try Process.run(URL(filePath: "/usr/bin/iconutil"), arguments: ["-c", "icns", set.path, "-o", CommandLine.arguments[1]])
iconutil.waitUntilExit()
try FileManager.default.removeItem(at: set)
