// Renders the built-in program icons (assets/icons/*.png) and the letters of programs without one
// (assets/icons/letters/*.png): each is extruded, beveled and lit in SceneKit on a transparent
// background. macOS only; run from the repo root:
//
//   swift scripts/render_program_icons.swift [out_dir] [size] [logos|letters]
//
// Outlines come from the bundled Symbols Nerd Font and Geist, see assets/icons/LICENSE.txt.

import AppKit
import CoreText
import SceneKit

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "assets/icons"
let outSize = CommandLine.arguments.count > 2 ? Int(CommandLine.arguments[2])! : 64 // ICON_SIZE in program_icons.odin
let only = CommandLine.arguments.count > 3 ? CommandLine.arguments[3] : "" // empty: both sets
let renderSize = 1024 // rendered large, then scaled down

// MARK: - Shapes

// One colored solid. Paths share the logo's own units; z and depth are in units of a logo 100 wide.
struct Part {
	var path: CGPath
	var color: UInt32
	var z: CGFloat = 0
	var depth: CGFloat = 16
	var bevel: CGFloat = 2.6
}

func bundledFont(_ file: String) -> CTFont {
	let url = URL(fileURLWithPath: "assets/fonts/\(file)")
	guard let descriptor = (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor])?.first else {
		fatalError("cannot read \(url.path); run from the repo root")
	}
	return CTFontCreateWithFontDescriptor(descriptor, 200, nil)
}
let symbols = bundledFont("SymbolsNerdFontMono-Regular.ttf")
let geist = bundledFont("Geist-Regular.ttf")

// glyph returns the outline of a code point, scaled so its longer side is 100 and it starts at 0,0.
func glyph(_ code: UInt32, _ font: CTFont = symbols) -> CGPath {
	let chars = Array(String(UnicodeScalar(code)!).utf16)
	var glyphs = [CGGlyph](repeating: 0, count: chars.count)
	guard CTFontGetGlyphsForCharacters(font, chars, &glyphs, chars.count), let path = CTFontCreatePathForGlyph(font, glyphs[0], nil) else {
		fatalError("no glyph for U+\(String(code, radix: 16))")
	}
	let box = path.boundingBoxOfPath
	let k = 100 / max(box.width, box.height)
	var t = CGAffineTransform(scaleX: k, y: k).translatedBy(x: -box.minX, y: -box.minY)
	return path.copy(using: &t)!
}

func pieces(_ code: UInt32) -> [CGPath] { glyph(code).componentsSeparated(using: .winding) }

// solid fills a path's holes: what is left is its outer outline.
func solid(_ path: CGPath) -> CGPath {
	path.componentsSeparated(using: .winding).map { part -> CGPath in
		var outlines: [CGMutablePath] = []
		part.applyWithBlock { e in
			let p = e.pointee.points
			switch e.pointee.type {
			case .moveToPoint: outlines.append(CGMutablePath()); outlines.last!.move(to: p[0])
			case .addLineToPoint: outlines.last!.addLine(to: p[0])
			case .addQuadCurveToPoint: outlines.last!.addQuadCurve(to: p[1], control: p[0])
			case .addCurveToPoint: outlines.last!.addCurve(to: p[2], control1: p[0], control2: p[1])
			case .closeSubpath: outlines.last!.closeSubpath()
			@unknown default: break
			}
		}
		return outlines.max { $0.boundingBox.width * $0.boundingBox.height < $1.boundingBox.width * $1.boundingBox.height }!
	}.reduce(CGMutablePath()) { $0.addPath($1); return $0 }
}

func moved(_ path: CGPath, scale: CGFloat = 1, x: CGFloat = 0, y: CGFloat = 0) -> CGPath {
	var t = CGAffineTransform(translationX: x, y: y).scaledBy(x: scale, y: scale)
	return path.copy(using: &t)!
}

// shrunk scales a path around the middle of its box.
func shrunk(_ path: CGPath, _ k: CGFloat) -> CGPath {
	let b = path.boundingBoxOfPath
	return moved(path, scale: k, x: b.midX * (1 - k), y: b.midY * (1 - k))
}

func polygon(_ points: [(CGFloat, CGFloat)]) -> CGPath {
	let p = CGMutablePath()
	p.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
	p.closeSubpath()
	return p
}

func rounded(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
	CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
}

func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGPath {
	CGPath(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r), transform: nil)
}

// MARK: - Logos

func python() -> [Part] {
	let p = pieces(0xe73c)
	return [Part(path: p[0], color: 0x3F8FD6), Part(path: p[1], color: 0xFFD23F)]
}

func git() -> [Part] {
	let mark = glyph(0xe702)
	return [Part(path: mark, color: 0xF4512C, bevel: 1), Part(path: shrunk(solid(mark), 0.9), color: 0xFFFFFF, z: -2, depth: 14, bevel: 1)]
}

func node() -> [Part] {
	let mark = glyph(0xf0399)
	let b = mark.boundingBoxOfPath
	let hexagon = polygon([(b.midX, 0), (b.maxX, 25), (b.maxX, 75), (b.midX, 100), (0, 75), (0, 25)])
	return [Part(path: mark, color: 0x9BEA5C, z: 5, depth: 16, bevel: 1.6), Part(path: shrunk(hexagon, 0.95), color: 0x2F8F3A, z: -4, depth: 14)]
}

func neovim() -> [Part] {
	let p = pieces(0xf36f)
	return [Part(path: p[2], color: 0x2E9BE6), Part(path: p[0], color: 0x6CC644), Part(path: p[1], color: 0x4FAE3A)]
}

func vim() -> [Part] {
	[
		Part(path: polygon([(50, 0), (100, 50), (50, 100), (0, 50)]), color: 0x1FA64A, z: -5, depth: 14, bevel: 3.4),
		Part(path: moved(glyph(0xe62b), scale: 0.84, x: 8, y: 8), color: 0xE4E9EE, z: 8, depth: 14, bevel: 1),
	]
}

func rust() -> [Part] { [Part(path: glyph(0xe7a8), color: 0xF0743A, depth: 7, bevel: 0.7)] } // thin: its gaps are narrow

func shell() -> [Part] {
	[
		Part(path: polygon([(4, 84), (18, 97), (62, 53), (62, 47), (18, 3), (4, 16), (37, 50)]), color: 0x4C8DFF, depth: 20, bevel: 3),
		Part(path: rounded(56, 3, 44, 18, 5), color: 0x2FD08A, depth: 20, bevel: 3),
	]
}

func cmake() -> [Part] {
	let p = pieces(0xe794)
	return [Part(path: p[0], color: 0x2F7FE0), Part(path: p[1], color: 0xE8413C), Part(path: p[3], color: 0x35B34A), Part(path: p[2], color: 0xE6EAF0)]
}

func tmux() -> [Part] {
	let p = pieces(0xebc8)
	return [Part(path: p[0], color: 0x2FBF4B), Part(path: p[1], color: 0xD5DBE3)]
}

func ssh() -> [Part] { [Part(path: glyph(0xf084), color: 0xFFC233, bevel: 3.4)] }

func docker() -> [Part] {
	// The outline is the whale with its load; the containers stand out in front of it.
	var parts = [Part(path: solid(pieces(0xe7b0)[1]), color: 0x1F8FEA, depth: 16, bevel: 1)]
	let side: CGFloat = 9.4, step: CGFloat = 10.35
	for (row, columns) in [[0, 1, 2, 3, 4], [1, 2, 3], [3]].enumerated() {
		for c in columns {
			parts.append(Part(path: rounded(10.4 + CGFloat(c) * step, 33.6 + CGFloat(row) * step, side, side, 1.2), color: 0x8FD6FF, z: 7, depth: 12, bevel: 1.4))
		}
	}
	return parts
}

func gopher() -> [Part] {
	let p = pieces(0xe627)
	// A plain capsule: the glyph's body has notches at the arms, which a wide bevel tears open.
	var parts = [Part(path: rounded(6, 2, 61, 97, 27), color: 0x35C3E8, depth: 26, bevel: 9)]
	for i in 6 ... 11 { parts.append(Part(path: solid(p[i]), color: 0x35C3E8, z: -2, depth: 10, bevel: 1.5)) }
	for i in 0 ... 1 {
		let b = p[i].boundingBoxOfPath
		parts.append(Part(path: circle(b.midX, b.midY, b.width * 0.62), color: 0xFFFFFF, z: 12, depth: 8, bevel: 3))
		parts.append(Part(path: circle(b.midX + (i == 0 ? -2 : 2), b.midY, b.width * 0.26), color: 0x15181D, z: 17, depth: 3, bevel: 1))
	}
	let nose = p[2].boundingBoxOfPath
	parts.append(Part(path: circle(nose.midX, nose.midY, 5), color: 0x2A2320, z: 15, depth: 6, bevel: 2.5))
	return parts
}

// Traced from the Simple Icons claude.svg as it was rasterized here before.
let claudeOutline: [(CGFloat, CGFloat)] = [
	(49.1, 15.3), (51.0, 16.6), (52.0, 18.7), (53.1, 32.4), (54.0, 35.0), (55.2, 34.0), (62.9, 22.4), (65.5, 20.4),
	(68.3, 20.9), (69.2, 22.0), (69.5, 24.2), (65.4, 32.7), (74.6, 26.3), (76.0, 26.2), (77.1, 27.0), (77.4, 28.8),
	(76.4, 30.7), (64.3, 42.4), (66.7, 42.6), (79.4, 39.6), (83.2, 40.3), (84.5, 41.7), (84.8, 43.5), (82.3, 46.4),
	(79.7, 47.4), (68.3, 48.5), (82.2, 52.1), (84.3, 53.8), (84.6, 55.8), (83.2, 57.5), (81.5, 58.1), (66.7, 55.6),
	(65.1, 55.9), (66.5, 58.9), (75.4, 71.1), (75.7, 74.2), (73.4, 77.2), (70.7, 77.6), (68.5, 76.7), (57.2, 64.3),
	(59.2, 80.9), (57.6, 83.5), (56.4, 84.0), (54.1, 83.5), (52.4, 81.7), (51.8, 79.6), (50.4, 65.9), (49.5, 63.5),
	(39.2, 83.6), (36.5, 85.4), (32.8, 84.7), (30.9, 82.2), (30.8, 78.9), (39.1, 62.9), (25.0, 72.4), (22.9, 72.5),
	(21.3, 71.7), (20.0, 69.8), (19.9, 68.1), (22.2, 64.5), (37.5, 54.0), (39.0, 52.3), (17.8, 53.3), (15.5, 52.3),
	(15.0, 50.2), (16.3, 48.5), (18.9, 47.6), (39.5, 46.4), (38.2, 44.9), (24.1, 36.4), (22.6, 34.8), (22.1, 32.5),
	(23.9, 30.5), (26.8, 30.5), (40.4, 38.3), (30.5, 24.3), (30.8, 21.3), (33.3, 20.4), (37.7, 24.1), (45.8, 34.6),
	(47.5, 35.9), (47.5, 32.5), (44.8, 19.5), (46.0, 16.5), (47.5, 15.3),
]
func claude() -> [Part] { [Part(path: polygon(claudeOutline), color: 0xE8805A, bevel: 1.8)] }

// MARK: - Letters

// The hues follow popup_avatars in src/core/theme/theme.odin, which colors the flat letters.
let letterColors: [UInt32] = [0x35B84B, 0xF5793B, 0x1FB2DC, 0x8F62F5, 0xEA4FA0, 0xF6B52A]

// letter is a capital or digit, made heavy with round corners so it reads at 16 pixels.
func letter(_ char: Character) -> [Part] {
	let code = char.uppercased().unicodeScalars.first!.value
	let thin = glyph(code, geist)
	let heavy = thin.union(thin.copy(strokingWithWidth: 13, lineCap: .round, lineJoin: .round, miterLimit: 1), using: .winding)
	return [Part(path: heavy, color: letterColors[Int(code) % letterColors.count], depth: 24, bevel: 3)]
}

// MARK: - Studio

func rgb(_ hex: UInt32) -> NSColor {
	NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}

// studioEnvironment is what the logos reflect: a dim room, a wide softbox above, a strip at the left.
func studioEnvironment() -> NSImage {
	let size = NSSize(width: 1024, height: 512)
	return NSImage(size: size, flipped: false) { rect in
		NSGradient(colors: [NSColor(white: 0.16, alpha: 1), NSColor(white: 0.42, alpha: 1), NSColor(white: 0.85, alpha: 1)])!.draw(in: rect, angle: 90)
		NSColor.white.setFill()
		NSBezierPath(roundedRect: NSRect(x: 300, y: 350, width: 424, height: 110), xRadius: 50, yRadius: 50).fill()
		NSBezierPath(roundedRect: NSRect(x: 180, y: 190, width: 60, height: 190), xRadius: 30, yRadius: 30).fill()
		return true
	}
}

func light(_ type: SCNLight.LightType, _ intensity: CGFloat, from: SCNVector3, color: UInt32 = 0xFFFFFF, shadow: Bool = false) -> SCNNode {
	let node = SCNNode()
	let l = SCNLight()
	l.type = type
	l.intensity = intensity
	l.color = rgb(color)
	if shadow {
		l.castsShadow = true
		l.shadowMode = .deferred
		l.shadowMapSize = CGSize(width: 4096, height: 4096)
		l.shadowSampleCount = 32
		l.shadowRadius = 10
		l.shadowColor = NSColor(white: 0, alpha: 0.5)
		l.orthographicScale = 90
		l.automaticallyAdjustsShadowProjection = true
	}
	node.light = l
	node.position = from
	node.look(at: SCNVector3(0, 0, 0))
	return node
}

func render(_ parts: [Part]) -> CGImage {
	let scene = SCNScene()
	scene.background.contents = NSColor.clear
	scene.lightingEnvironment.contents = studioEnvironment()
	scene.lightingEnvironment.intensity = 1.0

	let logo = SCNNode()
	for part in parts {
		let bezier = NSBezierPath(cgPath: part.path)
		bezier.flatness = 0.04
		let shape = SCNShape(path: bezier, extrusionDepth: part.depth)
		shape.chamferRadius = part.bevel
		shape.chamferMode = .both
		let m = SCNMaterial()
		m.lightingModel = .physicallyBased
		m.diffuse.contents = rgb(part.color)
		m.roughness.contents = 0.3
		m.metalness.contents = 0.0
		m.clearCoat.contents = 0.7
		m.clearCoatRoughness.contents = 0.12
		m.isDoubleSided = true
		shape.materials = [m]
		let node = SCNNode(geometry: shape)
		node.position.z = part.z
		logo.addChildNode(node)
	}
	let (low, high) = logo.boundingBox
	logo.pivot = SCNMatrix4MakeTranslation((low.x + high.x) / 2, (low.y + high.y) / 2, 0)
	let turn = SCNNode() // turned a little, so the sides catch the light
	turn.addChildNode(logo)
	turn.eulerAngles = SCNVector3(-0.20, 0.34, 0)
	scene.rootNode.addChildNode(turn)

	scene.rootNode.addChildNode(light(.directional, 900, from: SCNVector3(-70, 110, 130), color: 0xFFF6E8, shadow: true))
	scene.rootNode.addChildNode(light(.directional, 420, from: SCNVector3(120, 20, -60), color: 0xBFD8FF))
	// A lamp close to the top left corner: flat faces get a highlight that falls off across them.
	let lamp = light(.omni, 2600, from: SCNVector3(-30, 48, 52))
	lamp.light!.attenuationStartDistance = 20
	lamp.light!.attenuationEndDistance = 130
	scene.rootNode.addChildNode(lamp)

	let camera = SCNNode()
	camera.camera = SCNCamera()
	camera.camera!.usesOrthographicProjection = true
	camera.camera!.orthographicScale = 62
	camera.camera!.zNear = 1
	camera.camera!.zFar = 1000
	camera.position = SCNVector3(0, 0, 300)
	scene.rootNode.addChildNode(camera)

	let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
	renderer.scene = scene
	renderer.pointOfView = camera
	let image = renderer.snapshot(atTime: 0, with: CGSize(width: renderSize, height: renderSize), antialiasingMode: .multisampling4X)
	return image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
}

func bitmap(_ size: Int) -> CGContext {
	CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

// fitted crops to what was drawn and scales it to fill the icon, one pixel from the edge.
func fitted(_ image: CGImage) -> CGImage {
	let full = bitmap(renderSize)
	full.draw(image, in: CGRect(x: 0, y: 0, width: renderSize, height: renderSize))
	let px = full.data!.assumingMemoryBound(to: UInt8.self)
	var x0 = renderSize, y0 = renderSize, x1 = -1, y1 = -1
	for y in 0 ..< renderSize {
		for x in 0 ..< renderSize where px[(y * renderSize + x) * 4 + 3] > 8 {
			x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
		}
	}
	guard x1 >= x0 else { fatalError("nothing was drawn") }
	let crop = full.makeImage()!.cropping(to: CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1))!
	let room = CGFloat(outSize) * (1 - 2.0 / 64)
	let k = room / CGFloat(max(crop.width, crop.height))
	let w = CGFloat(crop.width) * k, h = CGFloat(crop.height) * k
	let out = bitmap(outSize)
	out.interpolationQuality = .high
	out.draw(crop, in: CGRect(x: (CGFloat(outSize) - w) / 2, y: (CGFloat(outSize) - h) / 2, width: w, height: h))
	return out.makeImage()!
}

let logos: [(String, () -> [Part])] = [
	("nvim", neovim), ("vim", vim), ("git", git), ("python", python), ("node", node), ("go", gopher),
	("rust", rust), ("make", cmake), ("docker", docker), ("ssh", ssh), ("tmux", tmux), ("claude", claude),
	("shell", shell),
]
func write(_ parts: [Part], _ path: String) {
	let png = NSBitmapImageRep(cgImage: fitted(render(parts))).representation(using: .png, properties: [:])!
	try! png.write(to: URL(fileURLWithPath: path))
	print(path)
}
if only != "letters" { for (name, parts) in logos { write(parts(), "\(outDir)/\(name).png") } }
if only != "logos" {
	try! FileManager.default.createDirectory(atPath: "\(outDir)/letters", withIntermediateDirectories: true)
	for char in "0123456789abcdefghijklmnopqrstuvwxyz" { write(letter(char), "\(outDir)/letters/\(char).png") }
}
