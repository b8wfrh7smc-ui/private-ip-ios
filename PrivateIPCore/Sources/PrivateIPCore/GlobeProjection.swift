import Foundation

/// Finds where a city sits on a rendered globe background. Values match tools/render_earth.py.
public struct GlobeProjection: Sendable {
    public static let imageWidth = 1290.0, imageHeight = 2796.0
    let radius: Double, top: Double, latitude: Double, longitude: Double

    public static let routeUS = GlobeProjection(radius: 957, top: 635, latitude: 11, longitude: -97)
    public static let routeEurope = GlobeProjection(radius: 957, top: 635, latitude: 22, longitude: 6)

    /// Pixel position in the image, or nil if the city is behind the globe or off the image.
    public func point(latitude lat: Double, longitude lon: Double) -> (x: Double, y: Double)? {
        let r = Double.pi / 180
        let p = lat * r, p0 = latitude * r, dl = (lon - longitude) * r
        guard sin(p0) * sin(p) + cos(p0) * cos(p) * cos(dl) > 0.1 else { return nil }
        let x = Self.imageWidth / 2 + radius * cos(p) * sin(dl)
        let y = top + radius - radius * (cos(p0) * sin(p) - sin(p0) * cos(p) * cos(dl))
        guard (0...Self.imageWidth).contains(x), (0...Self.imageHeight).contains(y) else { return nil }
        return (x, y)
    }

    public func point(_ location: Location) -> (x: Double, y: Double)? {
        point(latitude: location.latitude, longitude: location.longitude)
    }
}
