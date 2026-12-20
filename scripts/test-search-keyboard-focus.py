#!/usr/bin/env python3
"""Exercise the production search bar's pending focus request across UI readiness."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
bar = blocks.block(source, "private final class HeaderSearchBar").replace("private ", "")
resume = "resumeKeyboardRequest" if "func resumeKeyboardRequest()" in bar else "layoutSubviews"
swift = r"""
import Foundation
import CoreGraphics
@MainActor class UIView {
    var window: UIWindow?
    var superview: UIView?
    var clipsToBounds = false
    var isHidden = false
    var alpha: CGFloat = 1
    var isUserInteractionEnabled = true
    var bounds = CGRect(x: 0, y: 0, width: 300, height: 44)
    var frame = CGRect.zero
    func convert(_ rect: CGRect, from view: UIView) -> CGRect { rect }
    func didMoveToWindow() {}
    func layoutSubviews() {}
}
@MainActor final class UIWindow: UIView { var isKeyWindow = true }
@MainActor final class UITextField: UIView {
    var isFirstResponder = false
    var acceptsFocus = true
    var attempts = 0
    @discardableResult func becomeFirstResponder() -> Bool {
        attempts += 1
        isFirstResponder = acceptsFocus
        return acceptsFocus
    }
    @discardableResult func resignFirstResponder() -> Bool { isFirstResponder = false; return true }
}
@MainActor class UISearchBar: UIView { let searchTextField = UITextField() }
enum ZoomLog { static func log(_ value: String) {} }
@MainActor
""" + bar + r"""
@MainActor var failures: [String] = []
@MainActor func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { failures.append(message) }
}
@MainActor func make() -> (HeaderSearchBar, UIView, UIWindow) {
    let bar = HeaderSearchBar()
    let host = UIView()
    let window = UIWindow()
    bar.superview = host; host.superview = window
    bar.window = window
    bar.searchTextField.window = window
    bar.searchTextField.superview = bar
    return (bar, host, window)
}
@MainActor func settle(_ bar: HeaderSearchBar) { bar.RESUME() }
@MainActor func run() {
    let (hidden, host, _) = make()
    host.alpha = 0
    hidden.requestKeyboard()
    check(hidden.searchTextField.attempts == 0,
          "Do not consume a keyboard request while the search shell is transparent")
    host.alpha = 1
    settle(hidden)
    check(hidden.searchTextField.isFirstResponder && hidden.searchTextField.attempts == 1,
          "Opening completion must resume the original request when visible")
    hidden.searchTextField.resignFirstResponder()
    settle(hidden)
    check(!hidden.searchTextField.isFirstResponder,
          "Relayout or returning from detail must not reopen an already dismissed keyboard")

    let (rejected, _, _) = make()
    rejected.searchTextField.acceptsFocus = false
    rejected.requestKeyboard()
    rejected.searchTextField.acceptsFocus = true
    settle(rejected)
    check(rejected.searchTextField.isFirstResponder && rejected.searchTextField.attempts == 2,
          "A temporary UIKit focus rejection must retry after the opening finishes")

    let (cancelled, closingHost, _) = make()
    closingHost.isHidden = true
    cancelled.requestKeyboard()
    cancelled.cancelKeyboardRequest()
    closingHost.isHidden = false
    settle(cancelled)
    check(cancelled.searchTextField.attempts == 0 && !cancelled.searchTextField.isFirstResponder,
          "Closing search before it becomes visible must discard the pending request")

    let (inactive, _, window) = make()
    window.isKeyWindow = false
    inactive.requestKeyboard()
    check(inactive.searchTextField.attempts == 0, "A non-key window must defer focus")
    window.isKeyWindow = true
    settle(inactive)
    check(inactive.searchTextField.isFirstResponder, "Window readiness must release the pending request")

    let (detached, _, destination) = make()
    detached.window = nil; detached.searchTextField.window = nil
    detached.requestKeyboard()
    check(detached.searchTextField.attempts == 0, "Wait for the field to attach")
    detached.window = destination; detached.searchTextField.window = destination
    detached.didMoveToWindow()
    check(detached.searchTextField.isFirstResponder, "Attachment must resume pending focus")

    let (small, _, _) = make()
    small.searchTextField.bounds = .zero
    small.requestKeyboard()
    check(small.searchTextField.attempts == 0, "A zero-size input is not ready for focus")
    small.searchTextField.bounds = CGRect(x: 0, y: 0, width: 300, height: 44)
    settle(small)
    check(small.searchTextField.isFirstResponder, "Layout readiness must release pending focus")
    if !failures.isEmpty { failures.forEach { print("FAIL: \($0)") }; exit(1) }
    print("PASS: visible/attached/key-window focus, temporary rejection, cancellation and no keyboard resurrection")
}
Task { @MainActor in run(); exit(0) }
dispatchMain()
""".replace("bar.RESUME()", f"bar.{resume}()")
with tempfile.TemporaryDirectory(prefix="vinyl-search-focus-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=10)

controller = source.split("private final class NativeSearchHeaderController", 1)[1]
settle_open = controller.split("case .settleOpen:", 1)[1].split("case .settleClosed:", 1)[0]
assert "searchBar.resumeKeyboardRequest()" in settle_open
assert "searchBar.requestKeyboard()" not in settle_open, "Detail return must not create a fresh request"
motion = controller.split("private func animateSearch", 1)[1].split("private func settleClosed", 1)[0]
assert motion.index("animator.startAnimation()") < motion.rindex("searchBar.resumeKeyboardRequest()"), \
    "The immediate focus attempt must see the expanded model-layer visibility"
print("PASS: production opening animation and completion both resume only pending focus")
