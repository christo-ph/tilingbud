// SPDX-License-Identifier: GPL-3.0-or-later
//
//  AppWindowObserverTests.swift
//  TilingBudTests
//

import XCTest
@testable import TilingBud

final class AppWindowObserverTests: XCTestCase {

    func testAnAppStillStartingIsRegisteredOnALaterTry() {
        let observer = AppWindowObserver(onEvent: {})
        let registered = expectation(description: "registered on the third try")
        let attempts = Counter()
        observer.register = { _ in
            let attempt = attempts.increment()
            if attempt == 3 { registered.fulfill() }
            return attempt == 3
        }
        observer.observe(42)
        wait(for: [registered], timeout: 2)
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(attempts.value, 3, "no further try after it worked")
    }

    func testAnAppThatNeverAcceptsIsTriedFourTimes() {
        let observer = AppWindowObserver(onEvent: {})
        let attempts = Counter()
        observer.register = { _ in attempts.increment(); return false }
        observer.observe(42)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(attempts.value, 1 + AppWindowObserver.registrationRetries)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    @discardableResult func increment() -> Int { lock.withLock { count += 1; return count } }
}

final class AppWindowObserverFrameTests: XCTestCase {

    func testFrameChangesKeepTheirOrderWhenALookupIsSlow() {
        let reported = expectation(description: "three changes reported")
        reported.expectedFulfillmentCount = 3
        let order = OrderRecorder()
        let observer = AppWindowObserver(
            onEvent: {},
            onFrameChange: { id in order.append(id); reported.fulfill() },
            windowID: { element in
                var pid: pid_t = 0
                AXUIElementGetPid(element, &pid)
                if pid == 1 { Thread.sleep(forTimeInterval: 0.2) }    // an app that answers slowly
                return Int(pid)
            })
        for pid: pid_t in [1, 2, 3] { observer.frameChanged(AXUIElementCreateApplication(pid)) }
        wait(for: [reported], timeout: 2)
        XCTAssertEqual(order.values, [1, 2, 3])
    }

    func testAWindowThatMovesAgainIsNotAskedForItsIDAgain() {
        let reported = expectation(description: "three moves reported")
        reported.expectedFulfillmentCount = 3
        let lookups = Counter()
        let observer = AppWindowObserver(onEvent: {}, onFrameChange: { id in XCTAssertEqual(id, 9); reported.fulfill() },
                                         windowID: { _ in lookups.increment(); return 9 })
        for _ in 1...3 { observer.frameChanged(AXUIElementCreateApplication(9)) }
        wait(for: [reported], timeout: 2)
        XCTAssertEqual(lookups.value, 1, "the app is asked once")
    }

    func testANewWindowIsReportedWithItsID() {
        let reported = expectation(description: "new window reported")
        let observer = AppWindowObserver(onEvent: { XCTFail("reported with its ID instead") },
                                         onWindowCreated: { id in XCTAssertEqual(id, 7); reported.fulfill() },
                                         windowID: { _ in 7 })
        observer.windowCreated(AXUIElementCreateApplication(7))
        wait(for: [reported], timeout: 2)
    }
}

private final class OrderRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Int] = []
    var values: [Int] { lock.withLock { recorded } }
    func append(_ value: Int) { lock.withLock { recorded.append(value) } }
}

final class AppWindowObserverTitleTests: XCTestCase {

    func testATitleChangeIsReportedApartFromOtherEvents() throws {
        let titles = Counter(), others = Counter()
        let observer = AppWindowObserver(onEvent: { others.increment() }, onTitleChange: { titles.increment() })
        var created: AXObserver?
        XCTAssertEqual(AXObserverCreate(getpid(), { _, _, _, _ in }, &created), .success)
        let axObserver = try XCTUnwrap(created)
        let element = AXUIElementCreateApplication(getpid())
        observer.received(kAXTitleChangedNotification, element: element, observer: axObserver)
        observer.received(kAXFocusedWindowChangedNotification, element: element, observer: axObserver)
        XCTAssertEqual(titles.value, 1)
        XCTAssertEqual(others.value, 1)
    }
}
