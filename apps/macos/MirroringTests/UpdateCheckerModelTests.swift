import XCTest
@testable import Mirroring

final class UpdateCheckerModelTests: XCTestCase {
    private let launch = Date(timeIntervalSince1970: 1_000_000)

    func testVersionComparatorUsesNumericComponents() {
        XCTAssertTrue(VersionComparator.isNewer("0.10.0", than: "0.9.0"))
        XCTAssertTrue(VersionComparator.isNewer("1.2.3", than: "1.2.2"))
        XCTAssertTrue(VersionComparator.isNewer("v0.4.0", than: "0.3.1"))
        XCTAssertFalse(VersionComparator.isNewer("0.3.1", than: "0.3.1"))
        XCTAssertFalse(VersionComparator.isNewer("v0.3.1", than: "0.3.1"))
        XCTAssertFalse(VersionComparator.isNewer("0.9.0", than: "0.10.0"))
    }

    func testNeverFrequencyDoesNotAutoCheck() {
        XCTAssertFalse(UpdateSchedule.shouldAutoCheck(
            frequency: .never,
            lastCheck: nil,
            launchTime: launch,
            now: launch
        ))
        XCTAssertFalse(UpdateSchedule.shouldAutoCheck(
            frequency: .never,
            lastCheck: launch.addingTimeInterval(-UpdateSchedule.day * 30),
            launchTime: launch,
            now: launch
        ))
    }

    func testAtLaunchChecksOncePerLaunch() {
        XCTAssertTrue(UpdateSchedule.shouldAutoCheck(
            frequency: .atLaunch,
            lastCheck: nil,
            launchTime: launch,
            now: launch
        ))
        XCTAssertTrue(UpdateSchedule.shouldAutoCheck(
            frequency: .atLaunch,
            lastCheck: launch.addingTimeInterval(-1),
            launchTime: launch,
            now: launch
        ))
        XCTAssertFalse(UpdateSchedule.shouldAutoCheck(
            frequency: .atLaunch,
            lastCheck: launch,
            launchTime: launch,
            now: launch.addingTimeInterval(UpdateSchedule.day * 10)
        ))
    }

    func testDailyAndSilentUse24HourInterval() {
        for frequency in [UpdateCheckFrequency.daily, .silent] {
            XCTAssertTrue(UpdateSchedule.shouldAutoCheck(
                frequency: frequency,
                lastCheck: nil,
                launchTime: launch,
                now: launch
            ))
            XCTAssertFalse(UpdateSchedule.shouldAutoCheck(
                frequency: frequency,
                lastCheck: launch,
                launchTime: launch,
                now: launch.addingTimeInterval(UpdateSchedule.day - 1)
            ))
            XCTAssertTrue(UpdateSchedule.shouldAutoCheck(
                frequency: frequency,
                lastCheck: launch,
                launchTime: launch,
                now: launch.addingTimeInterval(UpdateSchedule.day)
            ))
        }
    }

    func testWeeklyAndMonthlyIntervals() {
        XCTAssertFalse(UpdateSchedule.shouldAutoCheck(
            frequency: .weekly,
            lastCheck: launch,
            launchTime: launch,
            now: launch.addingTimeInterval(UpdateSchedule.day * 7 - 1)
        ))
        XCTAssertTrue(UpdateSchedule.shouldAutoCheck(
            frequency: .weekly,
            lastCheck: launch,
            launchTime: launch,
            now: launch.addingTimeInterval(UpdateSchedule.day * 7)
        ))
        XCTAssertFalse(UpdateSchedule.shouldAutoCheck(
            frequency: .monthly,
            lastCheck: launch,
            launchTime: launch,
            now: launch.addingTimeInterval(UpdateSchedule.day * 30 - 1)
        ))
        XCTAssertTrue(UpdateSchedule.shouldAutoCheck(
            frequency: .monthly,
            lastCheck: launch,
            launchTime: launch,
            now: launch.addingTimeInterval(UpdateSchedule.day * 30)
        ))
    }

    func testCardAllowsCloseOnlyForTerminalPhases() {
        let closeable: [UpdateCardPhase] = [
            .updateAvailable,
            .upToDate,
            .error,
            .installed,
        ]
        let blocked: [UpdateCardPhase] = [
            .checking,
            .downloading(progress: nil),
            .downloading(progress: 0.5),
            .preparing(progress: nil),
            .preparing(progress: 0.5),
            .installing,
        ]

        for phase in closeable {
            let card = UpdateCardModel(phase: phase, currentVersion: "0.3.1")
            XCTAssertTrue(card.allowsClose, "\(phase) should allow closing")
        }
        for phase in blocked {
            let card = UpdateCardModel(phase: phase, currentVersion: "0.3.1")
            XCTAssertFalse(card.allowsClose, "\(phase) should not allow closing")
        }
    }

    func testProgressPhasesAreReported() {
        XCTAssertTrue(UpdateCardModel(phase: .downloading(progress: 0.2), currentVersion: "0.3.1").isProgressPhase)
        XCTAssertTrue(UpdateCardModel(phase: .preparing(progress: nil), currentVersion: "0.3.1").isProgressPhase)
        XCTAssertFalse(UpdateCardModel(phase: .checking, currentVersion: "0.3.1").isProgressPhase)
        XCTAssertFalse(UpdateCardModel(phase: .installing, currentVersion: "0.3.1").isProgressPhase)
    }

    func testFeedNotFoundErrorShowsFeedUnavailableMessage() {
        let sparkleError = NSError(
            domain: "SUSparkleErrorDomain",
            code: 2001,
            userInfo: [
                NSLocalizedDescriptionKey: "A network error occurred while downloading https://example.com/appcast.xml. Not Found (404)",
            ]
        )
        XCTAssertEqual(
            UpdateChecker.errorMessage(for: sparkleError),
            "Update information isn't available yet."
        )

        let underlying = NSError(
            domain: "SUSparkleErrorDomain",
            code: 2001,
            userInfo: [
                NSLocalizedDescriptionKey: "A network error occurred while downloading the update feed.",
                NSUnderlyingErrorKey: NSError(domain: NSURLErrorDomain, code: NSURLErrorBadServerResponse),
            ]
        )
        XCTAssertEqual(
            UpdateChecker.errorMessage(for: underlying),
            "Update information isn't available yet."
        )
    }

    func testConnectionErrorKeepsInternetMessage() {
        let offline = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
        XCTAssertEqual(
            UpdateChecker.errorMessage(for: offline),
            "Check your internet connection and try again."
        )
    }

    func testNonNetworkErrorDoesNotShowInternetMessage() {
        let parseError = NSError(
            domain: "SUSparkleErrorDomain",
            code: 1000,
            userInfo: [NSLocalizedDescriptionKey: "An error occurred while parsing the update feed."]
        )
        XCTAssertEqual(
            UpdateChecker.errorMessage(for: parseError),
            "Couldn't check for updates. Try again later."
        )
    }

    func testErrorChainDescriptionIncludesUnderlyingError() {
        let underlying = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
        let error = NSError(
            domain: "SUSparkleErrorDomain",
            code: 2001,
            userInfo: [
                NSLocalizedDescriptionKey: "A network error occurred.",
                NSUnderlyingErrorKey: underlying,
            ]
        )
        let description = UpdateChecker.errorChainDescription(for: error)
        XCTAssertTrue(description.contains("SUSparkleErrorDomain 2001"))
        XCTAssertTrue(description.contains("NSURLErrorDomain \(NSURLErrorNotConnectedToInternet)"))
    }
}
