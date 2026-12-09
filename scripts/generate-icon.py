#!/usr/bin/env python3
"""Generates a clean, neutral macOS TaskBoard AppIcon.icns using Swift/AppKit + iconutil."""

import struct
import subprocess
import tempfile
from pathlib import Path

SWIFT_RENDERER = r'''
import AppKit
import Foundation

let args = CommandLine.arguments
guard args.count == 3, let px = Int(args[1]) else { exit(1) }
let outPath = args[2]
let size = CGFloat(px)

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: px,
    pixelsHigh: px,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
) else { exit(1) }

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

let full = CGRect(x: 0, y: 0, width: size, height: size)
let pad = size * 0.08
let card = full.insetBy(dx: pad, dy: pad)
let radius = card.width * 0.225

// Neutral slate-charcoal gradient background
let bgPath = NSBezierPath(roundedRect: card, xRadius: radius, yRadius: radius)
let grad = NSGradient(
    starting: NSColor(calibratedRed: 0.14, green: 0.16, blue: 0.20, alpha: 1.0),
    ending: NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.12, alpha: 1.0)
)!
grad.draw(in: bgPath, angle: -90)

// Subtle top hairline sheen
NSColor(calibratedWhite: 1.0, alpha: 0.12).setStroke()
bgPath.lineWidth = max(1.0, size * 0.012)
bgPath.stroke()

// Three crisp minimalist kanban columns (white + subtle blue accent on col 1)
let innerPadX = card.width * 0.19
let innerTop = card.maxY - card.height * 0.22
let gap = card.width * 0.07
let colW = (card.width - innerPadX * 2 - gap * 2) / 3.0
let colR = colW * 0.28

let heights: [CGFloat] = [card.height * 0.54, card.height * 0.39, card.height * 0.26]
let colors: [NSColor] = [
    NSColor(calibratedWhite: 0.98, alpha: 1.0),
    NSColor(calibratedRed: 0.38, green: 0.65, blue: 0.98, alpha: 1.0),
    NSColor(calibratedWhite: 0.98, alpha: 0.55),
]

for i in 0..<3 {
    let x = card.minX + innerPadX + CGFloat(i) * (colW + gap)
    let h = heights[i]
    let rect = CGRect(x: x, y: innerTop - h, width: colW, height: h)
    colors[i].setFill()
    NSBezierPath(roundedRect: rect, xRadius: colR, yRadius: colR).fill()
}

NSGraphicsContext.restoreGraphicsState()
guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
try png.write(to: URL(fileURLWithPath: outPath))
'''

def main() -> None:
    repo = Path(__file__).resolve().parent.parent
    out_icns = repo / "Resources" / "AppIcon.icns"
    out_icns.parent.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory() as td:
        td_path = Path(td)
        swift_file = td_path / "render.swift"
        swift_file.write_text(SWIFT_RENDERER, encoding="utf-8")
        bin_file = td_path / "render"
        mod_cache = td_path / "module-cache"
        mod_cache.mkdir()
        subprocess.run(
            ["swiftc", "-O", "-module-cache-path", str(mod_cache), str(swift_file), "-o", str(bin_file)],
            check=True,
        )

        # Pack standard Apple ICNS chunks (PNG-backed types supported on macOS 10.7 through macOS 27+)
        icns_types = [
            (b"icp4", 16),
            (b"icp5", 32),
            (b"icp6", 64),
            (b"ic07", 128),
            (b"ic08", 256),
            (b"ic09", 512),
            (b"ic10", 1024),
            (b"ic11", 32),
            (b"ic12", 64),
            (b"ic13", 256),
            (b"ic14", 512),
        ]
        rendered: dict[int, bytes] = {}
        chunks = bytearray()
        for tag, px in icns_types:
            if px not in rendered:
                out_png = td_path / f"icon_{px}.png"
                subprocess.run([str(bin_file), str(px), str(out_png)], check=True)
                rendered[px] = out_png.read_bytes()
            png_bytes = rendered[px]
            chunks.extend(tag)
            chunks.extend(struct.pack(">I", len(png_bytes) + 8))
            chunks.extend(png_bytes)

        header = b"icns" + struct.pack(">I", len(chunks) + 8)
        out_icns.write_bytes(header + bytes(chunks))
    print(f"Generated {out_icns} ({out_icns.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
