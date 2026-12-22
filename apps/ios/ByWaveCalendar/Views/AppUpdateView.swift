import SwiftUI
import StoreKit

struct AppUpdateView: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var model: AppUpdateModel
    @State private var checkID = UUID()
    @MainActor init(model: AppUpdateModel? = nil) {
        _model = StateObject(wrappedValue: model ?? AppUpdateModel())
    }

    private func t(_ key: String) -> String { ("appUpdate." + key).loc }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image("BrandIcon").resizable().scaledToFit().frame(width: 80, height: 80)
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .shadow(color: .black.opacity(0.08), radius: 16, y: 6)
                    .accessibilityHidden(true)
                Text("ByWave Calendar").font(.title2.bold())
                card {
                    Label(t("installed"), systemImage: "iphone").font(.headline)
                    Text(String(format: t("versionBuild"), model.installed.version, model.installed.build))
                        .font(.title3.monospacedDigit()).accessibilityIdentifier("appUpdate.installedVersion")
                    Text(model.environment.localizationKey.loc).font(.callout)
                        .accessibilityIdentifier("appUpdate.environment")
                    Text((model.environment.localizationKey + "Help").loc)
                        .font(.footnote).foregroundStyle(.secondary)
                }
                card {
                    HStack {
                        Label(t("publicStore"), systemImage: "app.badge").font(.headline)
                        Spacer()
                        if model.status.isChecking { ProgressView() }
                    }
                    if let country = model.country {
                        let region = Locale.current.localizedString(forRegionCode: country.uppercased()) ?? country.uppercased()
                        Text(String(format: t("storefront"), region)).font(.caption).foregroundStyle(.secondary)
                    }
                    if let release = model.status.release {
                        Text(t("storeVersion") + " · " + release.version)
                            .font(.title3.monospacedDigit()).accessibilityIdentifier("appUpdate.publicVersion")
                        Text(model.comparison.localizationKey.loc).font(.callout)
                        if let notes = release.releaseNotes, !notes.isEmpty {
                            DisclosureGroup(t("releaseNotes")) {
                                Text(notes).font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    } else {
                        Text(statusMessage).font(.callout).foregroundStyle(.secondary)
                    }
                    Text(t("publicOnly")).font(.footnote).foregroundStyle(.secondary)
                    Button { openURL(model.storeURL) } label: {
                        Label(t("openStore"), systemImage: "arrow.up.forward.app").frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent)
                    Button { checkID = UUID() } label: {
                        Text(t("check")).frame(maxWidth: .infinity)
                    }.buttonStyle(.bordered).disabled(model.status.isChecking)
                }
                card {
                    Label("TestFlight", systemImage: "airplane").font(.headline)
                    Text(t("testFlightHelp")).font(.callout).foregroundStyle(.secondary)
                    Button { openURL(AppUpdatePolicy.testFlightURL) } label: {
                        Label(t("testFlight"), systemImage: "arrow.up.forward.app").frame(maxWidth: .infinity)
                    }.buttonStyle(.bordered)
                }
            }
            .frame(maxWidth: 640).padding(20).frame(maxWidth: .infinity)
        }
        .navigationTitle(t("title")).navigationBarTitleDisplayMode(.inline)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.status.isChecking)
        .task(id: checkID) { await model.check() }
        .task {
            for await _ in Storefront.updates {
                guard !Task.isCancelled else { return }
                checkID = UUID()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { checkID = UUID() }
        }
    }

    private var statusMessage: String {
        switch model.status {
        case .idle, .checking: return t("checking")
        case .unavailable: return t("unavailable")
        case .failed: return t("failed")
        case .unknownStorefront: return t("unknownStorefront")
        case .release: return ""
        }
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14, content: content)
            .frame(maxWidth: .infinity, alignment: .leading).padding(20)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}
