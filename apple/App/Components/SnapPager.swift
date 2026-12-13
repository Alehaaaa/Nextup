#if os(macOS)
import AppKit
import SwiftUI

/// Full-size pages that follow the fingers and settle on exactly the next or previous one: one page
/// per swipe however hard it is, and one per notch of a mouse wheel. The system's paging lets a
/// trackpad's momentum drift past a page or two.
///
/// Each page is drawn once and only its layer moves, so a swipe costs SwiftUI nothing. Moved from
/// SwiftUI, every step of the fingers laid out the whole window again, and the swipe stuttered.
struct SnapPager<Page: View>: NSViewRepresentable {
    let axis: Axis
    @Binding var index: Int
    /// The pages there are; nil goes on for ever both ways.
    var count: Int?
    /// How far down from the top swipes count, when something else lies over the lower part.
    var swipeHeight: CGFloat?
    var isActive = true
    /// Pages kept ready on each side.
    var reach = 1
    /// Changes when the pages show something else; moving between them doesn't draw them again.
    let content: AnyHashable
    @ViewBuilder let page: (Int) -> Page

    func makeNSView(context: Context) -> PagerView { PagerView(index: index) }

    func updateNSView(_ view: PagerView, context: Context) {
        let environment = context.environment
        view.axis = axis
        view.count = count
        view.swipeHeight = swipeHeight
        view.isActive = isActive
        view.reach = reach
        view.page = { AnyView(page($0).environment(\.self, environment)) }
        view.changed = { index = $0 }
        let content = AnyHashable([content, AnyHashable(environment.colorScheme), AnyHashable(environment.pageDepth)])
        if view.content != content {
            view.content = content
            view.refresh()
        }
        view.show(index)
    }

    static func dismantleNSView(_ view: PagerView, coordinator: ()) { view.stop() }
}

final class PagerView: NSView {
    var axis = Axis.horizontal
    var count: Int?
    var swipeHeight: CGFloat?
    var isActive = true
    var reach = 1
    var content: AnyHashable?
    var page: (Int) -> AnyView = { _ in AnyView(EmptyView()) }
    var changed: (Int) -> Void = { _ in }

    private let strip = Strip()
    private var hosts: [Int: NSHostingView<AnyView>] = [:]
    private var index: Int
    private var monitor: Any?
    /// This swipe is ours, until its momentum has run out.
    private var tracking = false
    /// The page the strip's frame is set for. It is only moved to a new one at rest: changing a
    /// view's frame lays out everything in it, while moving its layer is free.
    private var anchor: Int
    /// Points the page is away from its place, and how fast it is going there (points a second).
    private var offset: CGFloat = 0
    private var startOffset: CGFloat = 0
    private var distance: CGFloat = 0
    private var speed: CGFloat = 0
    private var lastMove: TimeInterval = 0
    private var lastNotch: TimeInterval = 0
    private var settling: Task<Void, Never>?

    init(index: Int) {
        self.index = index
        anchor = index
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        strip.wantsLayer = true
        addSubview(strip)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    private var extent: CGFloat { max(axis == .horizontal ? bounds.width : bounds.height, 1) }

    /// Only the page in view is there for VoiceOver.
    override func accessibilityChildren() -> [Any]? { hosts[index].map { [$0] } ?? [] }

    // MARK: Pages

    /// Draws the pages again, after what they show has changed.
    func refresh() {
        for (number, host) in hosts {
            if exists(number) { host.rootView = page(number) } else { remove(number) }
        }
        mount()
    }

    func show(_ target: Int) {
        guard target != index else { return }
        settle(on: target, velocity: 0)
    }

    override func layout() {
        super.layout()
        rest()
        for (number, host) in hosts { host.frame = frame(of: number) }
    }

    private func exists(_ number: Int) -> Bool { count.map { (0..<$0).contains(number) } ?? true }

    private func frame(of number: Int) -> NSRect {
        let start = CGFloat(number) * extent
        return NSRect(origin: axis == .horizontal ? NSPoint(x: start, y: 0) : NSPoint(x: 0, y: start), size: bounds.size)
    }

    /// The page in view and its neighbours, ready before they are needed.
    private func mount() {
        let near = [index] + (1...reach).flatMap { [index + $0, index - $0] }
        for number in near where exists(number) && hosts[number] == nil {
            let host: NSHostingView<AnyView>
            // A page far behind becomes the new one, which is much quicker than making another.
            if let far = hosts.keys.first(where: { abs($0 - index) > reach }), let old = hosts.removeValue(forKey: far) {
                host = old
                host.rootView = page(number)
            } else {
                host = NSHostingView(rootView: page(number))
                host.sizingOptions = []
                host.safeAreaRegions = []
                strip.addSubview(host)
            }
            host.frame = frame(of: number)
            hosts[number] = host
        }
    }

    private func remove(_ number: Int) {
        hosts.removeValue(forKey: number)?.removeFromSuperview()
    }

    private var keyPath: String { axis == .horizontal ? "position.x" : "position.y" }

    /// Draws the strip where it belongs, by moving its layer only.
    private func place() {
        let shift = CGFloat(anchor - index) * extent + offset
        CATransaction.setDisableActions(true)
        strip.layer?.setValue(restPosition + shift, forKeyPath: keyPath)
    }

    /// The layer's position where the strip's frame has it.
    private var restPosition: CGFloat {
        let anchorPoint = strip.layer?.anchorPoint ?? .zero
        return axis == .horizontal ? strip.frame.minX + anchorPoint.x * strip.frame.width
                                   : strip.frame.minY + anchorPoint.y * strip.frame.height
    }

    /// Puts the strip's frame where it is drawn, so clicks land on the page in view.
    private func rest() {
        anchor = index
        let start = -CGFloat(index) * extent
        let frame = NSRect(origin: axis == .horizontal ? NSPoint(x: start, y: 0) : NSPoint(x: 0, y: start), size: bounds.size)
        if strip.frame != frame { strip.frame = frame }
        place()
    }

    /// How far from its place the page in view is drawn right now, in the middle of a spring too.
    private var drawnOffset: CGFloat {
        let drawn = (strip.layer?.presentation() ?? strip.layer)?.value(forKeyPath: keyPath) as? CGFloat ?? restPosition
        return drawn - restPosition - CGFloat(anchor - index) * extent
    }

    private func settle(on target: Int, velocity: CGFloat) {
        let target = count.map { min(max(target, 0), max($0 - 1, 0)) } ?? target
        let travel = drawnOffset + CGFloat(target - index) * extent
        let moved = target != index
        // A jump from elsewhere can be several pages: those in between aren't there to pass by.
        let jumps = abs(target - index) > 1
        index = target
        offset = 0
        strip.layer?.removeAnimation(forKey: "settle")
        if jumps { mount() }
        place()
        if !jumps, abs(travel) > 0.5 {
            let spring = CASpringAnimation(perceptualDuration: 0.34, bounce: 0.06)
            spring.keyPath = keyPath
            spring.isAdditive = true
            spring.fromValue = travel
            spring.toValue = 0
            // The page keeps the speed the fingers gave it.
            spring.initialVelocity = min(max(-velocity / travel, 0), 25)
            spring.duration = spring.settlingDuration
            strip.layer?.add(spring, forKey: "settle")
        }
        if moved {
            // The spring is on its way before anything else is drawn for the new page.
            CATransaction.flush()
            changed(target)
        }
        // The next neighbour is drawn once this one is at rest.
        settling?.cancel()
        settling = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(420))
            guard !Task.isCancelled, let self else { return }
            self.rest()
            self.mount()
            for number in self.hosts.keys where abs(number - self.index) > self.reach { self.remove(number) }
        }
    }

    // MARK: Swipes

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            return self.handle(event) ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// Reads two-finger swipes and wheel notches before the scroll views see them. True when the
    /// event was used here; swipes along the other axis are left alone.
    private func handle(_ event: NSEvent) -> Bool {
        let along = axis == .horizontal ? event.scrollingDeltaX : event.scrollingDeltaY
        let across = axis == .horizontal ? event.scrollingDeltaY : event.scrollingDeltaX

        if event.phase.contains(.began) {
            tracking = isActive && isUnder(event) && abs(along) > abs(across)
            guard tracking else { return false }
            // Catch the page where it is, even on its way to its place.
            settling?.cancel()
            if hosts[index - 1] == nil || hosts[index + 1] == nil { mount() }
            startOffset = drawnOffset
            strip.layer?.removeAnimation(forKey: "settle")
            offset = startOffset
            distance = 0
            speed = 0
            lastMove = event.timestamp
        } else if event.phase.isEmpty, event.momentumPhase.isEmpty {
            // A mouse wheel: no gesture, only notches. A quick spin still counts once.
            guard isActive, isUnder(event), abs(along) > abs(across) else { return false }
            if event.timestamp - lastNotch > 0.3 {
                lastNotch = event.timestamp
                settle(on: index + (along > 0 ? -1 : 1), velocity: 0)
            }
            return true
        }
        guard tracking else { return false }
        // The page has already settled; what is left of the swipe's momentum goes nowhere.
        guard event.momentumPhase.isEmpty else { return true }

        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            // Fingers that stopped before lifting don't throw the page.
            if event.timestamp - lastMove > 0.08 { speed = 0 }
            let flicked = abs(speed) > 250 && speed * distance > 0
            let far = abs(distance) > extent * 0.25
            let step = event.phase.contains(.ended) && (flicked || far) ? (distance > 0 ? -1 : 1) : 0
            settle(on: index + step, velocity: speed)
        } else {
            let elapsed = event.timestamp - lastMove
            if elapsed > 0 { speed = speed * 0.4 + along / elapsed * 0.6 }
            lastMove = event.timestamp
            distance += along
            offset = resisted(startOffset + distance)
            place()
        }
        return true
    }

    /// Never further than the neighbour; past the first or last page it gives way only a little.
    private func resisted(_ moved: CGFloat) -> CGFloat {
        let moved = min(max(moved, -extent), extent)
        return exists(index + (moved > 0 ? -1 : 1)) ? moved : moved * 0.2
    }

    private func isUnder(_ event: NSEvent) -> Bool {
        guard let window, event.window === window, window.attachedSheet == nil, !isHiddenOrHasHiddenAncestor else { return false }
        let point = convert(event.locationInWindow, from: nil)
        return bounds.contains(point) && point.y <= (swipeHeight ?? .infinity)
    }
}

/// Holds the pages side by side. They lie outside its own bounds, so it asks each one about clicks.
private final class Strip: NSView {
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let inside = superview.map { convert(point, from: $0) } ?? point
        for page in subviews.reversed() {
            if let hit = page.hitTest(inside) { return hit }
        }
        return nil
    }
}
#endif
