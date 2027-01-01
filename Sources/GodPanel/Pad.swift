import AppKit
import SwiftUI

/// The surface over the scene that takes the mouse and the keys, both buttons and the time they are held.
public struct GodPad: NSViewRepresentable { let session: GodSession
    /// Scrolling and pinching, as a factor, around a place.
    let zoom: (CGFloat, CGPoint) -> Void
    public init(_ s: GodSession, zoom: @escaping (CGFloat, CGPoint) -> Void) { (session, self.zoom) = (s, zoom) }
    public func makeNSView(context: Context) -> Surface { let v = Surface(); v.session = session; v.zoom = zoom; return v }
    public func updateNSView(_ v: Surface, context: Context) { v.session = session; v.zoom = zoom }

    public final class Surface: NSView { weak var session: GodSession?; var zoom: (CGFloat, CGPoint) -> Void = { _, _ in }
        // AppKit can send scrolls during a pinch, or a new click during a wheel's momentum.
        // One owner per physical gesture. Momentum never owns a new gesture.
        private enum Contact: Equatable { case button(Int), pan, pinch, wheel }
        private var contact: Contact?
        public override var isFlipped: Bool { true }
        public override func layout() { super.layout(); session?.playSize = bounds.size }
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
        @objc private func lostFocus(_ note: Notification) { contact = nil; session?.loseFocus() }
        public override func otherMouseDown(with e: NSEvent) {
            if e.buttonNumber == 3 { _ = session?.back() } else { super.otherMouseDown(with: e) }
        }
        public override func updateTrackingAreas() { super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea); addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)) }
        private func at(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }
        public override func mouseDown(with e: NSEvent) {
            let secondary = e.buttonNumber == 1 || e.modifierFlags.contains(.control)
            guard contact == nil, !secondary || session?.acting != true else { return }
            contact = .button(e.buttonNumber)
            window?.makeFirstResponder(self)
            if secondary { session?.rightDown(at(e)) }
            else { session?.down(at(e), shift: e.modifierFlags.contains(.shift), option: e.modifierFlags.contains(.option), clicks: e.clickCount) }
        }
        public override func mouseDragged(with e: NSEvent) {
            if contact == .button(e.buttonNumber) { session?.drag(at(e)) }
        }
        public override func mouseUp(with e: NSEvent) {
            guard contact == .button(e.buttonNumber) else { return }
            contact = nil; session?.up(at(e), shift: e.modifierFlags.contains(.shift))
        }
        public override func rightMouseDown(with e: NSEvent) { mouseDown(with: e) }
        public override func rightMouseDragged(with e: NSEvent) { mouseDragged(with: e) }
        public override func rightMouseUp(with e: NSEvent) { mouseUp(with: e) }
        /// The pointer is over the land and not over a window that lies on it.
        private func isOpen(_ e: NSEvent) -> Bool { guard let c = window?.contentView else { return false }; return c.hitTest(c.superview?.convert(e.locationInWindow, from: nil) ?? e.locationInWindow) === self }
        public override func mouseEntered(with e: NSEvent) { mouseMoved(with: e) }
        public override func mouseMoved(with e: NSEvent) { session?.moved(isOpen(e) ? at(e) : nil, shift: e.modifierFlags.contains(.shift)) }
        public override func mouseExited(with e: NSEvent) { session?.moved(nil) }
        public override func magnify(with e: NSEvent) {
            pinch(at: at(e), magnification: e.magnification, phase: e.phase)
        }
        public override func scrollWheel(with e: NSEvent) {
            wheel(at: at(e), delta: CGSize(width: e.scrollingDeltaX, height: e.scrollingDeltaY),
                  precise: e.hasPreciseScrollingDeltas, shift: e.modifierFlags.contains(.shift),
                  phase: e.phase, momentum: e.momentumPhase)
        }
        private func accepts(_ kind: Contact, phase: NSEvent.Phase) -> Bool {
            if !phase.isDisjoint(with: [.ended, .cancelled]) {
                if contact == kind { contact = nil }
                return false
            }
            guard !phase.contains(.mayBegin) else { return false }
            if phase.isEmpty { return contact == nil }
            if phase.contains(.began), contact == nil { contact = kind }
            return contact == kind
        }
        func pinch(at p: CGPoint, magnification: CGFloat, phase: NSEvent.Phase) {
            guard accepts(.pinch, phase: phase), session?.hasWheel != true, magnification != 0 else { return }
            session?.moved(p); zoom(1 + magnification, p)
        }
        func wheel(at p: CGPoint, delta: CGSize, precise: Bool, shift: Bool, phase: NSEvent.Phase, momentum: NSEvent.Phase) {
            guard momentum.isEmpty else { return }
            let kind: Contact = precise || shift ? .pan : .wheel
            guard accepts(kind, phase: phase), session?.hasWheel != true, delta != .zero else { return }
            session?.moved(p, shift: shift)
            if precise { session?.panView(delta) }
            else if shift {
                // AppKit swaps the wheel axes on mice that support horizontal scrolling.
                session?.panView(CGSize(width: (delta.width == 0 ? delta.height : delta.width) * 24, height: 0))
            } else if delta.height != 0 { zoom(exp(delta.height * 0.08), p) }
        }
        public override func flagsChanged(with e: NSEvent) {
            guard let session, let w = window, !session.hasWheel else { return }
            let shift = e.modifierFlags.contains(.shift)
            if e.keyCode == 56 || e.keyCode == 60, shift, !session.view.driven.isEmpty { session.act(.dash) }
            session.moved(convert(w.mouseLocationOutsideOfEventStream, from: nil), shift: shift)
        }
        public override func resignFirstResponder() -> Bool {
            session?.releaseKeys()
            if session?.quick.erasing == true { _ = session?.key(Key(.char("v")), isDown: false) }
            return super.resignFirstResponder()
        }
        public override func keyDown(with e: NSEvent) { if let k = Key(e), !e.isARepeat || k.repeats, session?.key(k) == true { return }; super.keyDown(with: e) }
        public override func keyUp(with e: NSEvent) { if let k = Key(e) { _ = session?.key(k, isDown: false) } }
        public override func performKeyEquivalent(with e: NSEvent) -> Bool {
            if e.type == .keyDown, let k = Key(e) {
                let global = k.command && k.code == .char("k") || k.code == .char("/") && !(window?.firstResponder is NSTextView)
                if global || k.command && window?.firstResponder === self, session?.key(k) == true { return true }
            }
            return super.performKeyEquivalent(with: e)
        }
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
