#!/usr/bin/env python3
"""Execute production subscription refresh/updates and prompt policy without an account."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
app = (root / "Side.A/Side.A/SideAApp.swift").read_text()
markers = [
    "enum MusicAccessPromptPolicy", "var accessPrompt: MusicAccessPromptPolicy.Kind?",
    "private func applySubscription",
    "private func resetSubscriptionState", "func refreshSubscription()",
    "func observeSubscription()",
]
missing = [marker for marker in markers if marker not in source]
assert not missing, f"Subscription prompt cannot follow entitlement changes: {missing}"
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
policy = blocks.block(source, markers[0])
preview = blocks.block(source, "enum DemoPresentationPolicy")
foreground = blocks.block(app, "struct ForegroundAccessCheck")
methods = "\n".join(blocks.block(source, marker).replace("private ", "") for marker in markers[1:])
kind = blocks.block(library, "private var kind: Kind?")
assert "music.accessPrompt" in kind
assert "await music.observeSubscription()" in app, "Observe updates at the active app root, not inside the prompt"
assert "await music.refreshAccess()" in blocks.block(app, ".task(id: accessVisit)"), \
    "Only a new foreground visit should start a lifecycle access check"
assert "refreshAccess" not in blocks.block(app, ".task(id: scenePhase)"), \
    "A temporary inactive scene cannot refresh the visible library"
assert "await refreshSubscription()" in blocks.block(source, "func refreshAccess()"), \
    "Foreground/account refresh must share subscription state"
assert "try await refreshSubscription()" in blocks.block(source, "func play(_ song:"), \
    "Play-time checks must share the same state and stale-result guards"

swift = r"""
import Foundation
enum ScenePhase { case active, inactive, background }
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
""" + preview + "\n" + policy + "\n" + foreground + r"""
@MainActor final class Store {
    var usesSpotify = false
    var authorized = true
    var authorization: MusicAuthorization.Status { MusicAuthorization.currentStatus }
    var showingDemo = false
    var connectionRequested = true
    var accessGeneration = 0
    var subscriptionRevision = 0
    var subscriptionRefreshRevision = 0
    var canPlayCatalog = false
    var canBecomeSubscriber = false
    var subscriptionKnown = false
    func reconcileDemoForCatalogPlayability() {}
    func canApply(_ generation: Int) -> Bool {
        generation == accessGeneration && authorized
            && MusicAuthorization.currentStatus == .authorized && !Task.isCancelled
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
    var gate = ForegroundAccessCheck()
    gate.update(.inactive)
    check(gate.visit == 0, "A cold inactive scene must wait for its first visible frame")
    gate.update(.active)
    check(gate.visit == 1, "The first foreground visit checks access")
    gate.update(.inactive)
    gate.update(.active)
    check(gate.visit == 1, "Control Center or a modal must not refresh the library")
    gate.update(.background)
    gate.update(.inactive)
    check(gate.visit == 1, "Backgrounding must preserve the current presentation")
    gate.update(.active)
    gate.update(.active)
    check(gate.visit == 2, "Returning from Settings checks access once")

    Backend.reset()
    let spotify = Store()
    spotify.usesSpotify = true
    spotify.applySubscription(Backend.missing)
    Backend.value = Backend.active
    try await spotify.refreshSubscription()
    check(spotify.accessPrompt == nil && !spotify.canPlayCatalog,
          "Spotify neither shows Apple Music subscription prompts nor refreshes Apple entitlements")
    Backend.reset()
    let store = Store()
    check(store.accessPrompt == nil, "Unknown subscription is not proof of no subscription")
    try await store.refreshSubscription()
    check(store.accessPrompt == .noSubscription, "Confirmed eligible non-subscriber retains the subscribe action")
    let observer = Task { await store.observeSubscription() }
    Backend.continuation.yield(Backend.active)
    await waitFor { store.canPlayCatalog }
    check(store.accessPrompt == nil, "An active subscriber must lose the stale subscribe prompt immediately")
    Backend.continuation.yield(Backend.missing)
    await waitFor { !store.canPlayCatalog }
    check(store.accessPrompt == .noSubscription, "A genuine entitlement change is reflected")

    Backend.blocked = true
    let stale = Task { try await store.refreshSubscription() }
    await waitFor { !Backend.pending.isEmpty }
    check(store.accessPrompt == .noSubscription, "A pending check must keep the footer at its current height")
    Backend.continuation.yield(Backend.active)
    await waitFor { store.canPlayCatalog }
    Backend.release()
    try await stale.value
    check(store.canPlayCatalog && store.accessPrompt == nil,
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
    check(store.canPlayCatalog && store.accessPrompt == nil,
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
    catch { check(failing.subscriptionKnown && failing.accessPrompt == .noSubscription,
                  "A failed refresh must keep the last verified entitlement and layout") }
    let unknown = Store()
    do { try await unknown.refreshSubscription(); fatalError("Expected network error") }
    catch { check(!unknown.subscriptionKnown && unknown.accessPrompt == nil,
                  "A failed initial check cannot create a subscription prompt") }
    Backend.fail = false
    Backend.value = Backend.active
    Backend.blocked = true
    let cancelled = Task { try await failing.refreshSubscription() }
    await waitFor { !Backend.pending.isEmpty }
    cancelled.cancel()
    Backend.release()
    try await cancelled.value
    check(failing.subscriptionKnown && failing.accessPrompt == .noSubscription,
          "A cancelled foreground refresh cannot apply its old response")

    let unavailable = Store()
    unavailable.applySubscription(.init(canPlayCatalogContent: false, canBecomeSubscriber: false))
    check(unavailable.accessPrompt == nil,
          "An account unable to start a subscription must not be repeatedly invited to subscribe")
    check(MusicAccessPromptPolicy.kind(authorization: .authorized, showingDemo: true,
        subscriptionKnown: true, canPlayCatalog: false, canBecomeSubscriber: true) == .noSubscription,
        "Confirmed eligible non-subscribers can subscribe while previewing albums")
    let suite = "vinyl.subscription.test.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    DemoPresentationPolicy.recordLiveLibrary(available: true, defaults: defaults)
    check(MusicAccessPromptPolicy.kind(authorization: .notDetermined, showingDemo: false,
        subscriptionKnown: false, canPlayCatalog: false, canBecomeSubscriber: false, defaults: defaults) == nil,
        "A previously connected library must not flash a connection card")
    check(MusicAccessPromptPolicy.kind(authorization: .denied, showingDemo: false,
        subscriptionKnown: false, canPlayCatalog: false, canBecomeSubscriber: false) == .unauthorized,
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
