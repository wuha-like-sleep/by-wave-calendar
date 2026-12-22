import Foundation
import Combine
import StoreKit

/// Distribution evidence is separate from the public store version. A sandbox
/// transaction can come from TestFlight or development; a receipt name proves neither.
enum AppDistributionEnvironment: String, Equatable {
    case appStore, sandbox, xcode, development, sandboxHint, unknown
    var localizationKey: String { "appUpdate.environment." + rawValue }
}

struct InstalledAppVersion: Equatable {
    let version: String
    let build: String
    static var current: Self {
        let info = Bundle.main.infoDictionary ?? [:]
        return Self(version: info["CFBundleShortVersionString"] as? String ?? "—",
                    build: info["CFBundleVersion"] as? String ?? "—")
    }
}

struct PublicStoreRelease: Decodable, Equatable {
    let trackId: Int
    let bundleId: String
    let version: String
    let releaseNotes: String?
}

enum PublicStoreStatus: Equatable {
    case idle, checking, release(PublicStoreRelease), unavailable, failed, unknownStorefront
    var release: PublicStoreRelease? {
        if case .release(let release) = self { return release }
        return nil
    }
    var isChecking: Bool { self == .checking }
}

enum PublicStoreComparison: Equatable {
    case newer, same, older, unknown
    var localizationKey: String {
        switch self {
        case .newer: return "appUpdate.publicNewer"
        case .same: return "appUpdate.publicSame"
        case .older: return "appUpdate.publicOlder"
        case .unknown: return "appUpdate.publicOnly"
        }
    }
}

enum AppUpdatePolicy {
    static let appID = 6772655143
    static let bundleID = "cn.bywave.calendar"
    static let testFlightURL = URL(string: "https://testflight.apple.com/join/rkM3hkpX")!

    static func validVersion(_ value: String) -> Bool {
        value.range(of: "^[0-9]+(\\.[0-9]+){0,3}$", options: .regularExpression) != nil && value.count <= 40
    }

    static func comparison(publicVersion: String, installedVersion: String) -> PublicStoreComparison {
        guard validVersion(publicVersion), validVersion(installedVersion) else { return .unknown }
        switch publicVersion.compare(installedVersion, options: .numeric) {
        case .orderedDescending: return .newer
        case .orderedSame: return .same
        case .orderedAscending: return .older
        }
    }

    /// Foundation canonicalizes ISO 3166 alpha-3 StoreKit codes to alpha-2.
    /// Reject unknown codes; never substitute the device region for the Apple account.
    static func lookupCountry(storefrontCode: String?) -> String? {
        guard let code = storefrontCode?.uppercased(),
              code.range(of: "^[A-Z]{3}$", options: .regularExpression) != nil,
              let country = Locale(identifier: "und_" + code).region?.identifier,
              country.count == 2,
              Locale.Region.isoRegions.contains(Locale.Region(country)) else { return nil }
        return country.lowercased()
    }

    static func storeURL(country: String?) -> URL {
        if let country, country.range(of: "^[a-z]{2}$", options: .regularExpression) != nil {
            return URL(string: "https://apps.apple.com/\(country)/app/id\(appID)")!
        }
        return URL(string: "https://apps.apple.com/app/id\(appID)")!
    }

    static func environment(development: Bool, verifiedEnvironment: String?,
                            verifiedBundleID: String?, receiptName: String?) -> AppDistributionEnvironment {
        if development { return .development }
        if verifiedBundleID == bundleID {
            switch verifiedEnvironment {
            case "Production": return .appStore
            case "Sandbox": return .sandbox
            case "Xcode": return .xcode
            default: break
            }
        }
        return receiptName == "sandboxReceipt" ? .sandboxHint : .unknown
    }

    static func decodeLookup(_ data: Data) throws -> PublicStoreRelease? {
        struct Lookup: Decodable { let results: [PublicStoreRelease] }
        guard data.count <= 2_000_000 else { throw URLError(.dataLengthExceedsMaximum) }
        return try JSONDecoder().decode(Lookup.self, from: data).results.first {
            $0.trackId == appID && $0.bundleId == bundleID && validVersion($0.version)
        }
    }
}

struct AppUpdateService {
    var environment: () async -> AppDistributionEnvironment
    var storefront: () async -> String?
    var lookup: (String) async throws -> PublicStoreRelease?

    static let live = AppUpdateService(environment: {
        #if DEBUG || targetEnvironment(simulator)
        return .development
        #else
        var verifiedEnvironment: String?
        var verifiedBundleID: String?
        // shared reads Apple's signed app transaction; refresh is deliberately not
        // used because passive update checks must not request a new purchase receipt.
        if let result = try? await AppTransaction.shared,
           case .verified(let transaction) = result {
            verifiedEnvironment = transaction.environment.rawValue
            verifiedBundleID = transaction.bundleID
        }
        return AppUpdatePolicy.environment(development: false,
            verifiedEnvironment: verifiedEnvironment, verifiedBundleID: verifiedBundleID,
            receiptName: Bundle.main.appStoreReceiptURL?.lastPathComponent)
        #endif
    }, storefront: {
        await Storefront.current?.countryCode
    }, lookup: { country in
        var url = URLComponents(string: "https://itunes.apple.com/lookup")!
        url.queryItems = [URLQueryItem(name: "id", value: String(AppUpdatePolicy.appID)),
                         URLQueryItem(name: "country", value: country)]
        var request = URLRequest(url: url.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try AppUpdatePolicy.decodeLookup(data)
    })
}

@MainActor final class AppUpdateModel: ObservableObject {
    let installed: InstalledAppVersion
    @Published private(set) var environment: AppDistributionEnvironment = .unknown
    @Published private(set) var country: String?
    @Published private(set) var status: PublicStoreStatus = .idle
    private let service: AppUpdateService
    private var generation = 0

    init(installed: InstalledAppVersion = .current, service: AppUpdateService = .live) {
        self.installed = installed
        self.service = service
    }

    var comparison: PublicStoreComparison {
        guard let release = status.release else { return .unknown }
        return AppUpdatePolicy.comparison(publicVersion: release.version, installedVersion: installed.version)
    }
    var storeURL: URL { AppUpdatePolicy.storeURL(country: country) }

    func check() async {
        generation += 1
        let request = generation
        status = .checking
        country = nil
        async let evidence = service.environment()
        let code = await service.storefront()
        let resolvedEnvironment = await evidence
        guard !Task.isCancelled, request == generation else { return }
        environment = resolvedEnvironment
        guard let country = AppUpdatePolicy.lookupCountry(storefrontCode: code) else {
            status = .unknownStorefront
            return
        }
        self.country = country
        do {
            let release = try await service.lookup(country)
            guard !Task.isCancelled, request == generation else { return }
            status = release.map(PublicStoreStatus.release) ?? .unavailable
        } catch {
            guard !Task.isCancelled, request == generation else { return }
            status = .failed
        }
    }
}
