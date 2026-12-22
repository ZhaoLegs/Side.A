#!/usr/bin/env python3
"""Run the Apple Music handoff against offline MusicKit and preferences doubles."""
from pathlib import Path
from runpy import run_path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
block = run_path(str(root / "scripts/check-crate-motion.py"))["block"]
production = "\n".join([
    next(line for line in source.splitlines() if "private static let connectionKey =" in line),
    block(source, "enum AppleAccessError:"),
    block(source, "static func prepareConnection()"),
])

swift = r"""
import Foundation

@MainActor struct Fixture {
    static var current = Fixture()
    var status = MusicAuthorization.Status.authorized
    var answer = MusicAuthorization.Status.authorized
    var membership: Bool? = true  // nil models a failed subscription lookup.
    var album: Bool? = nil        // nil models a failed library request.
    var cancelDuring: String?
    var revokeDuring: String?
    var calls: [String] = []

    mutating func record(_ step: String) {
        calls.append(step)
        if cancelDuring == step { withUnsafeCurrentTask { $0?.cancel() } }
        if revokeDuring == step { status = .denied }
    }
}

@MainActor enum MusicAuthorization {
    enum Status { case notDetermined, authorized, restricted, denied }
    static var currentStatus: Status { Fixture.current.status }
    static func request() async -> Status {
        Fixture.current.record("request")
        Fixture.current.status = Fixture.current.answer
        return currentStatus
    }
}

struct MusicSubscription {
    let canPlayCatalogContent: Bool
    @MainActor static var current: Self {
        get async throws {
            Fixture.current.record("subscription")
            guard let access = Fixture.current.membership else { throw URLError(.timedOut) }
            return Self(canPlayCatalogContent: access)
        }
    }
}

struct Album {}
struct MusicLibraryRequest<Item> {
    var limit = 0
    struct Response { let items: [Album] }
    @MainActor func response() async throws -> Response {
        precondition(limit == 1, "Switching services must only probe the first album")
        Fixture.current.record("library")
        guard let album = Fixture.current.album else { throw URLError(.notConnectedToInternet) }
        return Response(items: album ? [Album()] : [])
    }
}

@MainActor struct UserDefaults {
    static let standard = Self()
    func set(_ value: Bool, forKey key: String) {
        precondition(key == "appleMusicConnectionRequested" && value)
        Fixture.current.record("save")
    }
}

@MainActor enum Store {
""" + production + r"""
}

enum Outcome { case connected, denied, unavailable, cancelled, offline }
@MainActor func check(_ fixture: Fixture, _ expected: Outcome, _ calls: [String]) async {
    Fixture.current = fixture
    // Each cancellation belongs to its own attempt. The caller remains usable for retries.
    let actual = await Task { @MainActor () -> Outcome in
        do { return try await Store.prepareConnection() ? .connected : .denied }
        catch is CancellationError { return .cancelled }
        catch let error as URLError where error.code == .notConnectedToInternet { return .offline }
        catch Store.AppleAccessError.noPlayableLibrary { return .unavailable }
        catch { fatalError("Unexpected connection error: \(error)") }
    }.value
    let expectedCalls = calls + (expected == .connected ? ["save"] : [])
    precondition(actual == expected && Fixture.current.calls == expectedCalls,
                 "Expected \(expected) \(expectedCalls), got \(actual) \(Fixture.current.calls)")
}

@main struct Tests {
    @MainActor static func main() async {
        await check(Fixture(status: .denied), .denied, [])
        await check(Fixture(status: .restricted), .denied, [])
        await check(Fixture(status: .notDetermined, answer: .denied), .denied, ["request"])
        await check(Fixture(status: .notDetermined), .connected, ["request", "subscription"])
        await check(Fixture(), .connected, ["subscription"])
        let fallback = ["subscription", "library"]
        await check(Fixture(membership: false, album: true), .connected, fallback)
        await check(Fixture(membership: nil, album: true), .connected, fallback)
        await check(Fixture(membership: false, album: false), .unavailable, fallback)
        await check(Fixture(membership: nil, album: nil), .offline, fallback)
        await check(Fixture(revokeDuring: "subscription"), .denied, ["subscription"])
        await check(Fixture(membership: false, album: true, revokeDuring: "library"), .denied, fallback)
        await check(Fixture(cancelDuring: "subscription"), .cancelled, ["subscription"])
        await check(Fixture(membership: nil, cancelDuring: "subscription"), .cancelled, ["subscription"])
        await check(Fixture(membership: false, album: true, cancelDuring: "library"), .cancelled, fallback)
        print("PASS: Apple Music handoff only commits an authorized, playable, uncancelled connection")
    }
}
"""

with tempfile.TemporaryDirectory(prefix="sidea-apple-connection-") as tmp:
    path = Path(tmp) / "Handoff.swift"
    path.write_text(swift)
    binary = path.with_suffix("")
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "6",
                    str(path), "-o", str(binary)], check=True, timeout=90)
    subprocess.run([binary], check=True, timeout=20)
