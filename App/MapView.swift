import MapKit
import SwiftUI

struct MapView: UIViewRepresentable {
    @ObservedObject var model: EditorModel
    /// Height of what lies over the bottom of the map, above the tab bar.
    let covered: CGFloat

    func makeCoordinator() -> MapCoordinator { MapCoordinator(model) }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        // Kept flat and north-up: dragging points and selecting areas stay predictable.
        map.isPitchEnabled = false
        map.isRotateEnabled = false
        map.showsScale = false
        map.accessibilityIdentifier = "map"
        context.coordinator.attach(to: map)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        // Apple's logo and the Legal link follow the margins, and have to stay in view.
        if context.coordinator.covered != covered {
            context.coordinator.covered = covered
            map.layoutMargins = UIEdgeInsets(top: 8, left: 16, bottom: covered + 6, right: 16)
        }
        context.coordinator.sync()
    }
}

final class HandleAnnotation: MKPointAnnotation {
    /// True for a place where a point could be added, false for a real, draggable point.
    var isPlace = false
}

/// The selected point: a big enough target for a finger around a small ring.
final class HandleView: MKAnnotationView {
    private let disc = UIImageView()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 64, height: 64)
        disc.frame = CGRect(x: 18, y: 18, width: 28, height: 28)
        disc.contentMode = .center
        disc.layer.cornerRadius = 14
        disc.layer.borderWidth = 3
        disc.layer.shadowOpacity = 0.35
        disc.layer.shadowRadius = 3
        disc.layer.shadowOffset = CGSize(width: 0, height: 1)
        addSubview(disc)
        displayPriority = .required
        zPriority = .max
        canShowCallout = false
        isAccessibilityElement = true
        accessibilityIdentifier = "handle"
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    func style(place: Bool) {
        let orange = UIColor(red: 0.90, green: 0.25, blue: 0.10, alpha: 1)
        disc.backgroundColor = place ? .white : orange
        disc.layer.borderColor = (place ? orange : .white).cgColor
        disc.tintColor = orange
        disc.image = place ? UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)) : nil
        accessibilityLabel = place ? "Place for a new point" : "Selected point"
    }
}

/// Dashed lines to the neighbours while a point is dragged.
final class DragPreview: UIView {
    override class var layerClass: AnyClass { CAShapeLayer.self }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        let shape = layer as! CAShapeLayer
        shape.strokeColor = UIColor(red: 0.90, green: 0.25, blue: 0.10, alpha: 1).cgColor
        shape.fillColor = nil
        shape.lineWidth = 3
        shape.lineDashPattern = [8, 6]
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    func show(from centre: CGPoint, to ends: [CGPoint]) {
        let path = CGMutablePath()
        // Neighbours can be a continent away: only the visible part is drawn.
        let area = Box(minX: -20, minY: -20, maxX: bounds.width + 20, maxY: bounds.height + 20)
        for end in ends {
            guard end.x.isFinite, end.y.isFinite, let c = area.clip(centre.x, centre.y, end.x, end.y) else { continue }
            path.move(to: CGPoint(x: c.0, y: c.1))
            path.addLine(to: CGPoint(x: c.2, y: c.3))
        }
        (layer as! CAShapeLayer).path = path
    }

    func clear() { (layer as! CAShapeLayer).path = nil }
}

/// Covers the map while an area is being drawn.
final class AreaView: UIView {
    var finished: ((CGRect) -> Void)?
    private let box = UIView()
    private var start = CGPoint.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.black.withAlphaComponent(0.12)
        isMultipleTouchEnabled = false
        box.backgroundColor = UIColor.systemRed.withAlphaComponent(0.18)
        box.layer.borderColor = UIColor.systemRed.cgColor
        box.layer.borderWidth = 2
        box.isHidden = true
        addSubview(box)
        isAccessibilityElement = true
        accessibilityIdentifier = "area"
        accessibilityLabel = "Drag to select an area"
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        start = t.location(in: self)
        box.frame = CGRect(origin: start, size: .zero)
        box.isHidden = false
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        let p = t.location(in: self)
        box.frame = CGRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        box.isHidden = true
        if box.frame.width > 10, box.frame.height > 10 { finished?(box.frame) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { box.isHidden = true }
}

@MainActor
final class MapCoordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
    /// The last height the margins were set for.
    var covered: CGFloat = -1
    private let model: EditorModel
    private weak var map: MKMapView?
    private let overlay = TrackOverlay()
    private lazy var renderer = TrackRenderer(overlay: overlay)
    private let handle = HandleAnnotation()
    private var handleShown = false
    private let preview = DragPreview()
    private let area = AreaView()

    private var drawn = -1
    private var drawnSelection: [Int: [Int]] = [:]
    private var cameraDone = 0
    private var satellite: Bool?
    private var dragStart: CGPoint?

    init(_ model: EditorModel) { self.model = model }

    func attach(to map: MKMapView) {
        self.map = map
        map.addOverlay(overlay, level: .aboveRoads)
        for v in [preview, area] {
            v.frame = map.bounds
            v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            map.addSubview(v)
        }
        area.isHidden = true
        area.finished = { [weak self] rect in self?.select(rect) }

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        // Waits for a second tap, so zooming in never adds or selects a point by accident.
        let double = UITapGestureRecognizer(target: self, action: #selector(ignored))
        double.numberOfTapsRequired = 2
        double.cancelsTouchesInView = false
        double.delegate = self
        tap.require(toFail: double)
        tap.delegate = self
        map.addGestureRecognizer(double)
        map.addGestureRecognizer(tap)
    }

    /// Brings the map in line with the model, touching only what changed.
    func sync() {
        guard let map else { return }
        if satellite != model.satellite {
            satellite = model.satellite
            map.preferredConfiguration = model.satellite
                ? MKHybridMapConfiguration(elevationStyle: .flat) : MKStandardMapConfiguration(elevationStyle: .flat)
        }
        var many: [Int: [Int]] = [:]
        if case .many(let m) = model.selection { many = m }
        if drawn != model.drawing || drawnSelection != many {
            drawn = model.drawing
            drawnSelection = many
            renderer.show(model.geometry, selected: many)
        }
        area.isHidden = model.mode != .area
        if dragStart == nil { syncHandle(map) }
        if cameraDone != model.cameraRequest, !model.geometry.isEmpty {
            cameraDone = model.cameraRequest
            // After layout, when the map knows its size.
            DispatchQueue.main.async { [weak self] in self?.moveCamera() }
        }
    }

    private func syncHandle(_ map: MKMapView) {
        var place: Bool?
        var c = CLLocationCoordinate2D()
        if let p = model.selectedPoint?.point {
            place = false
            c = CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon)
        } else if case .place(_, _, let lat, let lon) = model.selection {
            place = true
            c = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
        guard let place else {
            if handleShown { map.removeAnnotation(handle); handleShown = false }
            return
        }
        handle.coordinate = c
        handle.isPlace = place
        if !handleShown { map.addAnnotation(handle); handleShown = true }
        (map.view(for: handle) as? HandleView)?.style(place: place)
    }

    private func moveCamera() {
        guard let map else { return }
        let padding = UIEdgeInsets(top: 130, left: 40, bottom: 170, right: 40)
        switch model.camera {
        case .everything:
            var box = Box.empty
            for g in model.geometry { box.add(g.bounds) }
            guard !box.isEmpty else { return }
            // Never closer than about a kilometre, even for a single point.
            let spare = max(0, 7000 - max(box.maxX - box.minX, box.maxY - box.minY)) / 2
            box = box.outset(spare)
            map.setVisibleMapRect(MKMapRect(x: box.minX, y: box.minY, width: box.maxX - box.minX, height: box.maxY - box.minY),
                                  edgePadding: padding, animated: false)
        case .point(let lat, let lon):
            let c = CLLocationCoordinate2D(latitude: lat, longitude: lon)
            if map.region.span.longitudeDelta > 0.3 {
                map.setRegion(MKCoordinateRegion(center: c, latitudinalMeters: 20_000, longitudinalMeters: 20_000), animated: true)
            } else {
                map.setCenter(c, animated: true)
            }
        }
    }

    // MARK: Touches

    @objc private func ignored() {}

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        guard let map, map.bounds.width > 0 else { return }
        let c = map.convert(g.location(in: map), toCoordinateFrom: map)
        let (x, y) = Geo.project(c.latitude, c.longitude)
        model.tap(x, y, reach: 24 * map.visibleMapRect.width / map.bounds.width)
    }

    private func select(_ rect: CGRect) {
        guard let map else { return }
        let a = map.convert(CGPoint(x: rect.minX, y: rect.minY), toCoordinateFrom: map)
        let b = map.convert(CGPoint(x: rect.maxX, y: rect.maxY), toCoordinateFrom: map)
        let p = Geo.project(a.latitude, a.longitude), q = Geo.project(b.latitude, b.longitude)
        model.select(area: Box(minX: min(p.x, q.x), minY: min(p.y, q.y), maxX: max(p.x, q.x), maxY: max(p.y, q.y)))
    }

    @objc private func dragged(_ g: UIPanGestureRecognizer) {
        guard let map, let ref = model.selectedPoint?.ref else { return }
        switch g.state {
        case .began:
            dragStart = map.convert(handle.coordinate, toPointTo: map)
            map.isScrollEnabled = false
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .changed, .ended:
            guard let start = dragStart else { return }
            let move = g.translation(in: map)
            let to = CGPoint(x: start.x + move.x, y: start.y + move.y)
            let c = map.convert(to, toCoordinateFrom: map)
            handle.coordinate = c
            if g.state == .changed {
                preview.show(from: to, to: model.neighbours(of: ref).map {
                    map.convert(CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon), toPointTo: map)
                })
            } else {
                endDrag(map)
                model.moveSelected(lat: c.latitude, lon: c.longitude)
            }
        case .cancelled, .failed:
            endDrag(map)
            syncHandle(map)
        default: break
        }
    }

    private func endDrag(_ map: MKMapView) {
        dragStart = nil
        preview.clear()
        map.isScrollEnabled = true
    }

    nonisolated func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        MainActor.assumeIsolated {
            // Only a real point can be dragged, not the marker for a new one.
            !(g is UIPanGestureRecognizer) || model.selectedPoint != nil
        }
    }

    nonisolated func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        MainActor.assumeIsolated { !(g is UIPanGestureRecognizer) }
    }

    /// The map scrolls only if the finger wasn't on the handle.
    nonisolated func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        MainActor.assumeIsolated { g is UIPanGestureRecognizer }
    }

    // MARK: Map delegate

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer { renderer }

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        guard let a = annotation as? HandleAnnotation else { return nil }
        if let view = mapView.dequeueReusableAnnotationView(withIdentifier: "handle") as? HandleView {
            view.annotation = a
            view.style(place: a.isPlace)
            return view
        }
        let view = HandleView(annotation: a, reuseIdentifier: "handle")
        view.style(place: a.isPlace)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(dragged))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        view.addGestureRecognizer(pan)
        return view
    }

    func mapView(_ mapView: MKMapView, didSelect annotation: MKAnnotation) {
        mapView.deselectAnnotation(annotation, animated: false)
    }
}
