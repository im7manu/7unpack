// Genera Resources/AppIcon.icns dibujando el icono con CoreGraphics.
// Uso: swift scripts/make_icon.swift <carpeta-salida.iconset>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func draw(size s: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(s), pixelsHigh: Int(s), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let u = s / 1024

    // Fondo tipo "squircle" de macOS con degradado.
    let inset = 100 * u
    let body = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let bg = NSBezierPath(roundedRect: body, xRadius: 185 * u, yRadius: 185 * u)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * u), blur: 24 * u, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    NSColor(red: 0.98, green: 0.62, blue: 0.16, alpha: 1).setFill()
    bg.fill()
    ctx.restoreGState()
    bg.addClip()
    NSGradient(colors: [NSColor(red: 1.0, green: 0.76, blue: 0.28, alpha: 1),
                        NSColor(red: 0.93, green: 0.42, blue: 0.10, alpha: 1)])!.draw(in: body, angle: -90)

    // Caja (archivo) con tapa.
    let boxW = 560 * u, boxH = 420 * u
    let box = CGRect(x: (s - boxW) / 2, y: 230 * u, width: boxW, height: boxH)
    NSColor(white: 1, alpha: 0.95).setFill()
    NSBezierPath(roundedRect: box, xRadius: 40 * u, yRadius: 40 * u).fill()
    let lid = CGRect(x: box.minX - 30 * u, y: box.maxY - 20 * u, width: boxW + 60 * u, height: 120 * u)
    NSColor(white: 1, alpha: 1).setFill()
    NSBezierPath(roundedRect: lid, xRadius: 34 * u, yRadius: 34 * u).fill()

    // Cremallera.
    let zipColor = NSColor(red: 0.85, green: 0.38, blue: 0.08, alpha: 1)
    zipColor.setFill()
    let zx = s / 2
    var y = box.minY + 40 * u
    var left = true
    while y < box.maxY - 50 * u {
        let r = CGRect(x: left ? zx - 46 * u : zx + 6 * u, y: y, width: 40 * u, height: 26 * u)
        NSBezierPath(roundedRect: r, xRadius: 8 * u, yRadius: 8 * u).fill()
        y += 38 * u
        left.toggle()
    }

    // Flecha "descomprimir" hacia arriba.
    let arrow = NSBezierPath()
    let ay = 700 * u + 120 * u
    arrow.move(to: CGPoint(x: zx, y: ay + 90 * u))
    arrow.line(to: CGPoint(x: zx - 70 * u, y: ay))
    arrow.line(to: CGPoint(x: zx + 70 * u, y: ay))
    arrow.close()
    NSColor.white.setFill()
    arrow.fill()

    // "7" en la tapa.
    let para = NSMutableParagraphStyle(); para.alignment = .center
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 96 * u, weight: .black),
        .foregroundColor: zipColor, .paragraphStyle: para,
    ]
    ("7" as NSString).draw(in: CGRect(x: lid.minX, y: lid.minY + 2 * u, width: lid.width, height: lid.height), withAttributes: attrs)

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = CGFloat(base * scale)
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try! draw(size: px).representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name))
    }
}
