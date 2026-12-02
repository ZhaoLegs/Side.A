#!/usr/bin/env python3
"""Execute production subscription refresh/updates and prompt policy without an account."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Vinyl/Vinyl/AppleMusicStore.swift").read_text()
library = (root / "Vinyl/Vinyl/Views/LibraryView.swift").read_text()
app = (root / "Vinyl/Vinyl/VinylApp.swift").read_text()
markers = [
    "enum MusicAccessPromptPolicy", "private func applySubscription",
    "private func resetSubscriptionState", "func refreshSubscription()",
    "func observeSubscription()",
]
missing = [marker for marker in markers if marker not in source]
assert not missing, f"Subscription prompt cannot follow entitlement changes: {missing}"
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
policy = blocks.block(source, markers[0])
methods = "\n".join(blocks.block(source, marker).replace("private ", "") for marker in markers[1:])
kind = blocks.block(library, "private var kind: Kind?")
assert "MusicAccessPromptPolicy.kind" in kind
assert "music.isCheckingSubscription" in kind and "music.canBecomeSubscriber" in kind
assert "await music.observeSubscription()" in app, "Observe updates at the active app root, not inside the prompt"
assert "await refreshSubscription()" in blocks.block(source, "func refreshAccess()"), \
    "Foreground/account refresh must share subscription state"
assert "try await refreshSubscription()" in blocks.block(source, "func play(_ song:"), \
    "Play-time checks must share the same state and stale-result guards"

swift = r"""
import Foundation
enum MusicAuthorization {
    enum Status { case notDetermined, authorized, denied, restricted }
    @MainActor static var currentStatus = Status.authorized
}
struct MusicSubscription: Equatable {
    let canPlayCatalogContent: Bool
    let canBecomeSubscriber: Bool
    @MainActor static var subscriptionUpdates: AsyncStream<MusicSubscription> { Backend.stream }
    @MainActor static var current: MusicSubscription {
        get async throws {
            let value = Backend.value
            let fail = Backend.fail
            if Backend.blocked {
                await withCheckedContinuation { Backend.pending.append($0) }
            }
            if fail { throw URLError(.notConnectedToInternet) }
            return value
        }
    }
}
@MainActor enum Backend {
    static let active = MusicSubscription(canPlayCatalogContent: true, canBecomeSubscriber: false)
    static let missing = MusicSubscription(canPlayCatalogContent: false, canBecomeSubscriber: true)
    static var value = missing
    static var fail = false
    static var blocked = false
    static var pending: [CheckedContinuation<Void, Never>] = []
    static var continuation: AsyncStream<MusicSubscription>.Continuation!
    static var stream: AsyncStream<MusicSubscription>!
    static func reset() {
        value = missing
        fail = false
        blocked = false
        pending = []
        stream = AsyncStream { continuation = $0 }
        MusicAuthorization.currentStatus = .authorized
    }
    static func release() { pending.removeFirst().resume() }
}
""" + policy + r"""
@MainActor final class Store {
    var authorized = true
    var connectionRequested = true
    var accessGeneration = 0
    var subscriptionRevision = 0
    var subscriptionRefreshRevision = 0
    var canPlayCatalog = false
    var canBecomeSubscriber = false
    var subscriptionKnown = false
    var isCheckingSubscription = false
    func canApply(_ generation: Int) -> Bool {
        generation == accessGeneration && authorized
            && MusicAuthorization.currentStatus == .authorized && !Task.isCancelled
    }
    var prompt: MusicAccessPromptPolicy.Kind? {
        MusicAccessPromptPolicy.kind(authorization: MusicAuthorization.currentStatus,
            showingDemo: false, subscriptionKnown: subscriptionKnown,
            isChecking: isCheckingSubscription, canPlayCatalog: canPlayCatalog,
            canBecomeSubscriber: canBecomeSubscriber)
    }
""" + methods + r"""
}
@MainActor func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { print("FAIL: \(message)"); exit(1) }
}
@MainActor func waitFor(_ condition: () -> Bool) async {
    for _ in 0..<10000 {
        if condition() { return }
        await Task.yield()
    }
    fatalError("Controlled asynchronous fixture never reached its checkpoint")
}
@MainActor func run() async throws {
    Backend.reset()
    let store = Store()
    check(store.prompt == nil, "Unknown subscription is not proof of no subscription")
    try await store.refreshSubscription()
    check(store.prompt == .noSubscription, "Confirmed eligible non-subscriber retains the subscribe action")
    let observer = Task { await store.observeSubscription() }
    Backend.continuation.yield(Backend.active)
    await waitFor { store.canPlayCatalog }
    check(store.prompt == nil, "An active subscriber must lose the stale subscribe prompt immediately")
    Backend.continuation.yield(Backend.missing)
    await waitFor { !store.canPlayCatalog }
    check(store.prompt == .noSubscription, "A genuine entitlement change is reflected")

    Backend.blocked = true
    let stale = Task { try await store.refreshSubscription() }
    await waitFor { !Backend.pending.isEmpty }
    check(store.prompt == nil, "A stale negative result is hidden while connection is being checked")
    Backend.continuation.yield(Backend.active)
    await waitFor { store.canPlayCatalog }
    Backend.release()
    try await stale.value
    check(store.canPlayCatalog && store.prompt == nil,
          "An older snapshot cannot overwrite a newer positive system subscription update")

    Backend.value = Backend.missing
    let older = Task { try await store.refreshSubscription() }
    await waitFor { Backend.pending.count == 1 }
    Backend.value = Backend.active
    let newer = Task { try await store.refreshSubscription() }
    await waitFor { Backend.pending.count == 2 }
    Backend.pending.removeLast().resume()
    try await newer.value
    Backend.release()
    try await older.value
    check(store.canPlayCatalog && !store.isCheckingSubscription,
          "Overlapping refreshes apply only the newest request")

    let revoked = Task { try await store.refreshSubscription() }
    await waitFor { Backend.pending.count == 1 }
    store.authorized = false
    MusicAuthorization.currentStatus = .denied
    store.accessGeneration += 1
    store.resetSubscriptionState()
    Backend.release()
    try await revoked.value
    Backend.continuation.yield(Backend.active)
    for _ in 0..<100 { await Task.yield() }
    check(!store.canPlayCatalog && !store.subscriptionKnown,
          "Revocation rejects late snapshots and updates")
    observer.cancel()
    await observer.value

    Backend.reset()
    let failing = Store()
    failing.applySubscription(Backend.missing)
    Backend.fail = true
    do { try await failing.refreshSubscription(); fatalError("Expected network error") }
    catch { check(!failing.subscriptionKnown && failing.prompt == nil,
                  "Lookup failure must not masquerade as a confirmed non-subscription") }
    Backend.fail = false
    Backend.blocked = true
    let cancelled = Task { try await failing.refreshSubscription() }
    await waitFor { !Backend.pending.isEmpty }
    cancelled.cancel()
    Backend.release()
    try await cancelled.value
    check(!failing.subscriptionKnown && !failing.isCheckingSubscription,
          "A cancelled foreground refresh cannot apply its old response")

    let unavailable = Store()
    unavailable.applySubscription(.init(canPlayCatalogContent: false, canBecomeSubscriber: false))
    check(unavailable.prompt == nil,
          "An account unable to start a subscription must not be repeatedly invited to subscribe")
    check(MusicAccessPromptPolicy.kind(authorization: .authorized, showingDemo: true,
        subscriptionKnown: true, isChecking: false, canPlayCatalog: false, canBecomeSubscriber: true) == nil,
        "Bundled preview retains its separate connection banner")
    check(MusicAccessPromptPolicy.kind(authorization: .notDetermined, showingDemo: false,
        subscriptionKnown: false, isChecking: false, canPlayCatalog: false, canBecomeSubscriber: false) == nil,
        "Do not show an access card over the initial system authorization")
    check(MusicAccessPromptPolicy.kind(authorization: .denied, showingDemo: false,
        subscriptionKnown: false, isChecking: false, canPlayCatalog: false, canBecomeSubscriber: false) == .unauthorized,
        "Denied access retains the Settings connection action")
    print("PASS: live subscription updates, prompt eligibility, checking/error states, stale snapshots, overlapping refresh, cancellation and revocation")
}
Task { do { try await run(); exit(0) } catch { fatalError("\(error)") } }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="vinyl-subscription-prompt-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=20)
