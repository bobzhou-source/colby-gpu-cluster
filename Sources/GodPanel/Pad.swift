import AppKit
import SwiftUI

/// The surface over the scene that takes the mouse and the keys, both buttons and the time they are held.
public struct GodPad: NSViewRepresentable { let session: GodSession
    /// Scrolling and pinching, as a factor, around a place.
    let zoom: (CGFloat, CGPoint) -> Void
    public init(_ s: GodSession, zoom: @escaping (CGFloat, CGPoint) -> Void) { (session, self.zoom) = (s, zoom) }
    public func makeNSView(context: Context) -> Surface { let v = Surface(); v.session = session; v.zoom = zoom; return v }
    public func updateNSView(_ v: Surface, context: Context) { v.session = session; v.zoom = zoom }

    public final class Surface: NSView { weak var session: GodSession?; var zoom: (CGFloat, CGPoint) -> Void = { _, _ in }; private var hasTurned = 0.0
        public override var isFlipped: Bool { true }
        public override var acceptsFirstResponder: Bool { true }
        public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        public override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
            guard let window else { return }
            center.addObserver(self, selector: #selector(lostFocus(_:)), name: NSWindow.didResignKeyNotification, object: window)
            window.makeFirstResponder(self)
        }
        @objc private func lostFocus(_ note: Notification) { session?.loseFocus() }
        public override func otherMouseDown(with e: NSEvent) {
            if e.buttonNumber == 3 { _ = session?.back() } else { super.otherMouseDown(with: e) }
        }
        public override func updateTrackingAreas() { super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea); addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)) }
        private func at(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }
        public override func mouseDown(with e: NSEvent) { window?.makeFirstResponder(self)
            // A Mac mouse with one button.
            if e.modifierFlags.contains(.control) { session?.rightDown(at(e)) } else { session?.down(at(e), shift: e.modifierFlags.contains(.shift)) } }
        public override func mouseDragged(with e: NSEvent) { session?.drag(at(e)) }
        public override func mouseUp(with e: NSEvent) { session?.up(at(e), shift: e.modifierFlags.contains(.shift)) }
        public override func rightMouseDown(with e: NSEvent) { window?.makeFirstResponder(self); session?.rightDown(at(e)) }
        public override func rightMouseDragged(with e: NSEvent) { session?.drag(at(e)) }
        public override func rightMouseUp(with e: NSEvent) { session?.up(at(e)) }
        /// The pointer is over the land and not over a window that lies on it.
        private func isOpen(_ e: NSEvent) -> Bool { guard let c = window?.contentView else { return false }; return c.hitTest(c.superview?.convert(e.locationInWindow, from: nil) ?? e.locationInWindow) === self }
        public override func mouseEntered(with e: NSEvent) { mouseMoved(with: e) }
        public override func mouseMoved(with e: NSEvent) { session?.moved(isOpen(e) ? at(e) : nil, shift: e.modifierFlags.contains(.shift)) }
        public override func mouseExited(with e: NSEvent) { session?.moved(nil) }
        public override func magnify(with e: NSEvent) { session?.moved(at(e)); zoom(1 + e.magnification, at(e)) }
        public override func scrollWheel(with e: NSEvent) { let f = e.modifierFlags, dy = e.scrollingDeltaY
            session?.moved(at(e), shift: f.contains(.shift))
            if f.contains(.option) || f.contains(.control) { hasTurned += dy; let notch = e.hasPreciseScrollingDeltas ? 12.0 : 1; if abs(hasTurned) >= notch { _ = session?.scroll(hasTurned > 0, option: f.contains(.option), control: f.contains(.control)); hasTurned = 0 }; return }
            zoom(exp(dy * (e.hasPreciseScrollingDeltas ? 0.004 : 0.08)), at(e)) }
        public override func flagsChanged(with e: NSEvent) { if let session, let w = window { if e.keyCode == 56 || e.keyCode == 60, e.modifierFlags.contains(.shift), !session.view.driven.isEmpty { session.act(.dash) }; session.moved(convert(w.mouseLocationOutsideOfEventStream, from: nil), shift: e.modifierFlags.contains(.shift)) } }
        public override func resignFirstResponder() -> Bool { session?.releaseKeys(); return super.resignFirstResponder() }
        public override func keyDown(with e: NSEvent) { if let k = Key(e), !e.isARepeat || k.repeats, session?.key(k) == true { return }; super.keyDown(with: e) }
        public override func keyUp(with e: NSEvent) { if let k = Key(e) { _ = session?.key(k, isDown: false) } }
        public override func performKeyEquivalent(with e: NSEvent) -> Bool { if e.type == .keyDown, e.modifierFlags.contains(.command), window?.firstResponder === self, let k = Key(e), session?.key(k) == true { return true }; return super.performKeyEquivalent(with: e) }
    }
}
extension Key {
    init?(_ e: NSEvent) { let f = e.modifierFlags; let code: Code
        switch e.keyCode { case 123: code = .left; case 124: code = .right; case 125: code = .down; case 126: code = .up; case 53: code = .escape; case 36, 76: code = .enter; case 48: code = .tab; case 49: code = .space; case 51, 117: code = .delete
        default: guard let c = e.charactersIgnoringModifiers?.first else { return nil }; code = .char(c) }
        self.init(code, shift: f.contains(.shift), control: f.contains(.control), option: f.contains(.option), command: f.contains(.command)) }
    /// Held down these go on: panning, the brush, turning pages.
    var repeats: Bool { switch code { case .left, .right, .up, .down, .tab: true; case let .char(c): "wasd[]+-=".contains(c); default: false } }
}
extension GodSession { func releaseKeys() { for c in [Key.Code.left, .right, .up, .down] where !view.driven.isEmpty { _ = key(Key(c), isDown: false) } } }
