import CoreGraphics

enum FoldRegions {
    static func split(bounds: CGRect, division: CGRect) -> (CGRect, CGRect)? {
        let r = bounds.intersection(division)
        guard !r.isNull, !r.isEmpty else { return nil }
        if r.width >= r.height {
            guard r.minY > bounds.minY, r.maxY < bounds.maxY else { return nil }
            return (CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: r.minY - bounds.minY), CGRect(x: bounds.minX, y: r.maxY, width: bounds.width, height: bounds.maxY - r.maxY))
        }
        guard r.minX > bounds.minX, r.maxX < bounds.maxX else { return nil }
        return (CGRect(x: bounds.minX, y: bounds.minY, width: r.minX - bounds.minX, height: bounds.height), CGRect(x: r.maxX, y: bounds.minY, width: bounds.maxX - r.maxX, height: bounds.height))
    }
}

struct FinderLayout {
    let model: CGRect
    let preview: CGRect
    let shutter: CGRect
    init?(size: CGSize) {
        guard size.width >= 165, size.height >= 165 else { return nil }
        // Fit Blender's original orthographic render without distortion or extra cropping.
        let aspect: CGFloat = 1878.0 / 1335.0
        let width = min(size.width, size.height * aspect)
        let height = width / aspect
        model = CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
        // Blender orthographic scale is the horizontal width for this landscape frame.
        let unit = width / 5.15
        preview = CGRect(x: model.midX - 1.7857108 * unit, y: model.midY - 1.075 * unit,
                         width: 2.6901431 * unit, height: 2.15 * unit)
        let hitSide: CGFloat = 44
        shutter = CGRect(x: model.midX + 2.118597 * unit - hitSide / 2,
                         y: model.midY + 1.123732 * unit - hitSide / 2,
                         width: hitSide, height: hitSide)
        guard !preview.intersects(shutter), CGRect(origin: .zero, size: size).contains(shutter) else { return nil }
    }
}
