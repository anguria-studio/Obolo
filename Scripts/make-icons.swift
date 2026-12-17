#!/usr/bin/env swift
//
// Generates the 18 pt quarter-dial template for the macOS menu bar.
// The app icon itself is compiled directly from Shared/Resources/AppIcon.icon.
//
// Run with: swift Scripts/make-icons.swift

import AppKit
import Foundation

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let assets = root.appending(path: "Apps/Mac/Resources/Assets.xcassets")
let menuBarSet = assets.appending(path: "MenuBarIcon.imageset")

let fm = FileManager.default
for directory in [assets, menuBarSet] {
    try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
}

// MARK: - Render

let side = 18
let center = CGPoint(x: 9, y: 9)

func circle(radius: CGFloat) -> CGRect {
    CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
}

for scale in [1, 2] {
    let pixels = side * scale
    guard let context = CGContext(
        data: nil, width: pixels, height: pixels,
        bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { exit(1) }

    // Points, y down.
    context.translateBy(x: 0, y: CGFloat(pixels))
    context.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
    context.setShouldAntialias(true)

    context.setFillColor(NSColor.black.cgColor)
    context.addEllipse(in: circle(radius: 8))
    context.addEllipse(in: circle(radius: 6.86))
    context.fillPath(using: .evenOdd)
    context.fillEllipse(in: circle(radius: 1.94))

    // Flat ends at twelve and three o’clock leave a 1 pt gap to the outer ring.
    context.setStrokeColor(NSColor.black.cgColor)
    context.setLineCap(.butt)
    context.setLineWidth(2.17)
    context.addArc(center: center, radius: 4.775, startAngle: -.pi / 2, endAngle: 0, clockwise: false)
    context.strokePath()

    guard let image = context.makeImage() else { exit(1) }
    let representation = NSBitmapImageRep(cgImage: image)
    representation.size = NSSize(width: side, height: side)
    guard let data = representation.representation(using: .png, properties: [:]) else { exit(1) }
    let name = scale == 1 ? "menubar.png" : "menubar@2x.png"
    try data.write(to: menuBarSet.appending(path: name))
}

let menuBarContents = """
{
  "images" : [
    { "idiom" : "mac", "scale" : "1x", "filename" : "menubar.png" },
    { "idiom" : "mac", "scale" : "2x", "filename" : "menubar@2x.png" }
  ],
  "info" : { "author" : "xcode", "version" : 1 },
  "properties" : { "template-rendering-intent" : "template" }
}

"""
try menuBarContents.write(
    to: menuBarSet.appending(path: "Contents.json"), atomically: true, encoding: .utf8
)

let assetsContents = """
{
  "info" : { "author" : "xcode", "version" : 1 }
}

"""
try assetsContents.write(
    to: assets.appending(path: "Contents.json"), atomically: true, encoding: .utf8
)

print("Wrote \(menuBarSet.path)")
