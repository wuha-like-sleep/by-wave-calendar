import XCTest

@MainActor final class AppUpdateStatusTests: XCTestCase {
    private func release(_ version: String) -> PublicStoreRelease {
        PublicStoreRelease(trackId: AppUpdatePolicy.appID, bundleId: AppUpdatePolicy.bundleID,
                           version: version, releaseNotes: nil)
    }

    func testBeta182Build32DoesNotTreatPublic181AsBetaLatest() async {
        let model = AppUpdateModel(installed: .init(version: "1.8.2", build: "32"), service: .init(
            environment: { .sandbox }, storefront: { "CHN" }, lookup: { country in
                XCTAssertEqual(country, "cn")
                return self.release("1.8.1")
            }))
        await model.check()
        XCTAssertEqual(model.installed, .init(version: "1.8.2", build: "32"))
        XCTAssertEqual(model.environment, .sandbox)
        XCTAssertEqual(model.status.release?.version, "1.8.1")
        XCTAssertEqual(model.comparison, .older)
        XCTAssertEqual(model.storeURL.absoluteString, "https://apps.apple.com/cn/app/id6772655143")
    }

    func testBuild33ShowsPublic182SeparatelyFromInstalled183() async {
        let model = AppUpdateModel(installed: .init(version: "1.8.3", build: "33"), service: .init(
            environment: { .sandbox }, storefront: { "AUS" }, lookup: { _ in self.release("1.8.2") }))
        await model.check()
        XCTAssertEqual(model.installed, .init(version: "1.8.3", build: "33"))
        XCTAssertEqual(model.environment, .sandbox)
        XCTAssertEqual(model.status.release?.version, "1.8.2")
        XCTAssertEqual(model.comparison, .older)
    }

    func testAppStore181MatchesPublic181WithoutComparingBuilds() async {
        let model = AppUpdateModel(installed: .init(version: "1.8.1", build: "31"), service: .init(
            environment: { .appStore }, storefront: { "USA" }, lookup: { _ in self.release("1.8.1") }))
        await model.check()
        XCTAssertEqual(model.comparison, .same)
        XCTAssertEqual(model.environment, .appStore)
        XCTAssertEqual(model.installed.build, "31")
    }

    func testSameMarketingVersionKeepsInstalledBetaBuildVisible() async {
        let model = AppUpdateModel(installed: .init(version: "1.8.2", build: "33"), service: .init(
            environment: { .sandbox }, storefront: { "AUS" }, lookup: { _ in self.release("1.8.2") }))
        await model.check()
        XCTAssertEqual(model.comparison, .same)
        XCTAssertEqual(model.installed.build, "33")
        XCTAssertEqual(AppUpdatePolicy.testFlightURL.host, "testflight.apple.com")
        // The lookup model intentionally has no beta build / beta update field.
        XCTAssertEqual(model.status.release?.version, "1.8.2")
    }

    func testNewerPublicVersionIsComparedNumerically() async {
        XCTAssertEqual(AppUpdatePolicy.comparison(publicVersion: "1.10.0", installedVersion: "1.9.9"), .newer)
        XCTAssertEqual(AppUpdatePolicy.comparison(publicVersion: "1.8.1", installedVersion: "unknown"), .unknown)
    }

    func testNoResultIsNotUpToDate() async {
        let model = AppUpdateModel(service: .init(environment: { .appStore }, storefront: { "CHN" }, lookup: { _ in nil }))
        await model.check()
        XCTAssertEqual(model.status, .unavailable)
        XCTAssertEqual(model.comparison, .unknown)
    }

    func testFailureClearsEarlierPublicRelease() async {
        var attempts = 0
        let model = AppUpdateModel(service: .init(environment: { .unknown }, storefront: { "USA" }, lookup: { _ in
            attempts += 1
            if attempts == 1 { return self.release("1.8.1") }
            throw URLError(.notConnectedToInternet)
        }))
        await model.check()
        XCTAssertNotNil(model.status.release)
        await model.check()
        XCTAssertEqual(model.status, .failed)
        XCTAssertNil(model.status.release)
        XCTAssertEqual(model.comparison, .unknown)
    }

    func testMissingAppleStorefrontDoesNotUseDeviceRegionOrCallLookup() async {
        let model = AppUpdateModel(service: .init(environment: { .development }, storefront: { nil }, lookup: { _ in
            XCTFail("A device locale must not stand in for the Apple account storefront")
            return self.release("1.8.1")
        }))
        await model.check()
        XCTAssertEqual(model.status, .unknownStorefront)
        XCTAssertEqual(model.environment, .development)
        XCTAssertNil(model.country)
        XCTAssertEqual(model.storeURL.absoluteString, "https://apps.apple.com/app/id6772655143")
    }

    func testStorefrontChangeClearsOldCountryResult() async {
        var code: String? = "AUS"
        let model = AppUpdateModel(service: .init(environment: { .appStore }, storefront: { code }, lookup: { _ in self.release("1.8.1") }))
        await model.check()
        XCTAssertEqual(model.country, "au")
        code = nil
        await model.check()
        XCTAssertNil(model.country)
        XCTAssertNil(model.status.release)
        XCTAssertEqual(model.status, .unknownStorefront)
    }

    func testISO3AppleStorefrontMapsToLookupCountry() async {
        for (code, expected) in ["CHN":"cn", "USA":"us", "AUS":"au", "TWN":"tw", "JPN":"jp", "KOR":"kr", "GBR":"gb", "DEU":"de"] {
            XCTAssertEqual(AppUpdatePolicy.lookupCountry(storefrontCode: code), expected)
        }
        for code in ["ZZZ", "CN", "../../us", "", "001"] {
            XCTAssertNil(AppUpdatePolicy.lookupCountry(storefrontCode: code))
        }
    }

    func testOnlyVerifiedMatchingAppCanIdentifyAppleEnvironment() async {
        for (evidence, expected) in [("Production", AppDistributionEnvironment.appStore), ("Sandbox", .sandbox), ("Xcode", .xcode)] {
            XCTAssertEqual(AppUpdatePolicy.environment(development: false, verifiedEnvironment: evidence,
                verifiedBundleID: AppUpdatePolicy.bundleID, receiptName: nil), expected)
        }
        XCTAssertEqual(AppUpdatePolicy.environment(development: false, verifiedEnvironment: "Production",
            verifiedBundleID: "other.app", receiptName: nil), .unknown)
    }

    func testReceiptNameAloneNeverProvesTestFlightOrAppStore() async {
        XCTAssertEqual(AppUpdatePolicy.environment(development: false, verifiedEnvironment: nil,
            verifiedBundleID: nil, receiptName: "sandboxReceipt"), .sandboxHint)
        XCTAssertEqual(AppUpdatePolicy.environment(development: false, verifiedEnvironment: nil,
            verifiedBundleID: nil, receiptName: "receipt"), .unknown)
    }

    func testDevelopmentBuildOverridesReceiptHint() async {
        XCTAssertEqual(AppUpdatePolicy.environment(development: true, verifiedEnvironment: "Sandbox",
            verifiedBundleID: AppUpdatePolicy.bundleID, receiptName: "sandboxReceipt"), .development)
    }

    func testPublicLookupValidatesAppIdentityAndVersion() async throws {
        let valid = Data(#"{"results":[{"trackId":6772655143,"bundleId":"cn.bywave.calendar","version":"1.8.1"}]}"#.utf8)
        XCTAssertEqual(try AppUpdatePolicy.decodeLookup(valid)?.version, "1.8.1")
        for invalid in [
            #"{"results":[]}"#,
            #"{"results":[{"trackId":1,"bundleId":"cn.bywave.calendar","version":"1.8.1"}]}"#,
            #"{"results":[{"trackId":6772655143,"bundleId":"other.app","version":"1.8.1"}]}"#,
            #"{"results":[{"trackId":6772655143,"bundleId":"cn.bywave.calendar","version":"beta33"}]}"#
        ] { XCTAssertNil(try AppUpdatePolicy.decodeLookup(Data(invalid.utf8))) }
        XCTAssertThrowsError(try AppUpdatePolicy.decodeLookup(Data("not json".utf8)))
    }

    func testOlderRequestCannotOverwriteNewStorefrontResult() async {
        let gate = LookupGate()
        var requests = 0
        let model = AppUpdateModel(service: .init(environment: { .sandbox }, storefront: {
            requests += 1
            return requests == 1 ? "USA" : "CHN"
        }, lookup: { country in
            if country == "us" { await gate.wait() }
            return self.release(country == "us" ? "1.7.0" : "1.8.1")
        }))
        let older = Task { await model.check() }
        await gate.waitUntilEntered()
        await model.check()
        await gate.resume()
        await older.value
        XCTAssertEqual(model.country, "cn")
        XCTAssertEqual(model.status.release?.version, "1.8.1")
    }
}

private actor LookupGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var entered: CheckedContinuation<Void, Never>?
    func wait() async {
        await withCheckedContinuation { value in
            continuation = value
            entered?.resume()
            entered = nil
        }
    }
    func waitUntilEntered() async {
        if continuation != nil { return }
        await withCheckedContinuation { entered = $0 }
    }
    func resume() { continuation?.resume(); continuation = nil }
}
