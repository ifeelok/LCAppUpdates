import Combine
import Foundation
import ObjectiveC
import SwiftUI
import UIKit

// MARK: - Entry points called from Bootstrap.m

@_cdecl("LCAppUpdatesStart")
public func lcAppUpdatesStart() {
    MainActor.assumeIsolated { UpdateCoordinator.shared.start() }
}

@_cdecl("LCAppUpdatesTabViewController")
public func lcAppUpdatesTabViewController() -> UIViewController {
    MainActor.assumeIsolated { UpdateCoordinator.shared.makeTabViewController() }
}

// MARK: - Models

struct InstalledApp: Hashable {
    var bundleID: String
    var name: String
    var version: String?
    var build: String?
}

struct SourceVersion: Hashable {
    var version: String
    var build: String?
    var downloadURL: URL
    var notes: String?
    var date: String?
    var size: Int64?
    var minOSVersion: String?
}

struct AppUpdate: Identifiable, Hashable {
    var installed: InstalledApp
    var latest: SourceVersion
    var sourceName: String
    var iconURL: URL?
    var developerName: String?
    var subtitle: String?
    var appDescription: String?
    var detailURL: URL?
    var id: String { installed.bundleID }
}

// MARK: - Version comparison

enum VersionCompare {
    /// Some sources put a commit hash (40 hex chars) in the version
    /// field instead of a version number. Those cannot be compared
    /// meaningfully and always look "newer", so they are ignored.
    /// Everything else that looks like a version is accepted:
    /// 1.2.3, 1.0, 2026.12.30, 1.0-beta1, 1.0b1, 3, 20261230.
    static func isVersionLike(_ version: String) -> Bool {
        var text = version.trimmingCharacters(in: .whitespacesAndNewlines)
        if (text.hasPrefix("v") || text.hasPrefix("V")),
           text.dropFirst().first?.isNumber == true {
            text = String(text.dropFirst())
        }
        guard text.first?.isNumber == true,
              text.allSatisfy({ $0.isLetter || $0.isNumber || ".-_+".contains($0) })
        else { return false }
        // A lone hex string with letters is a hash, not a version:
        // ff3aa2a66a032d2e7e26528b16dde3ed03d8a2a9, deadbeef1234.
        let isHex = text.allSatisfy { $0.isHexDigit }
        if isHex, text.contains(where: { $0.isLetter }), text.count >= 7 {
            return false
        }
        if text.contains(".") {
            // First segment must be numeric: 1.0b1, 2026.12.30, 1.0-rc.2
            let first = text.split(separator: ".").first ?? ""
            return !first.isEmpty && first.allSatisfy { $0.isNumber }
        }
        // Single segment: pure number (3, 20261230) or number with a
        // short suffix (1b, 2rc1). Longer letter mixes are hashes/ids.
        let pattern = #"^\d+([a-zA-Z]{1,3}\d*)?$"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    static func isNewer(_ candidate: SourceVersion, than installed: InstalledApp) -> Bool {
        guard isVersionLike(candidate.version) else { return false }
        guard let current = installed.version, !current.isEmpty else { return false }
        let byVersion = compare(current, candidate.version)
        if byVersion != .orderedSame { return byVersion == .orderedAscending }
        // Same marketing version: a higher build still counts as an update.
        guard let newBuild = candidate.build, let oldBuild = installed.build else { return false }
        return compare(oldBuild, newBuild) == .orderedAscending
    }

    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let a = segments(lhs), b = segments(rhs)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : "0"
            let y = i < b.count ? b[i] : "0"
            if x == y { continue }
            if let xi = Int(x), let yi = Int(y) {
                return xi < yi ? .orderedAscending : .orderedDescending
            }
            return x < y ? .orderedAscending : .orderedDescending
        }
        return .orderedSame
    }

    private static func segments(_ version: String) -> [String] {
        var text = version.trimmingCharacters(in: .whitespacesAndNewlines)
        if (text.hasPrefix("v") || text.hasPrefix("V")),
           text.dropFirst().first?.isNumber == true {
            text = String(text.dropFirst())
        }
        return text.split(whereSeparator: { $0 == "." || $0 == "-" || $0 == "_" })
            .map(String.init)
    }
}

// MARK: - LiveContainer discovery (official Add-on channel + fallbacks)

enum LCDiscovery {
    /// Installed guest apps via LCUITweakHelper.apps()/hiddenApps()
    /// (LC nightly 2026-12-27+). Nil when the channel is unavailable.
    @MainActor
    static func officialInstalledApps() -> [InstalledApp]? {
        guard let cls = NSClassFromString("LCUITweakHelper") else { return nil }
        typealias Fn = @convention(c) (AnyClass, Selector) -> NSArray
        var models: [AnyObject] = []
        for name in ["apps", "hiddenApps"] {
            let selector = NSSelectorFromString(name)
            guard let method = class_getClassMethod(cls, selector) else { return nil }
            let fn = unsafeBitCast(method_getImplementation(method), to: Fn.self)
            models += fn(cls, selector) as [AnyObject]
        }
        var result: [InstalledApp] = []
        for model in models {
            guard let info = model.value(forKey: "appInfo") as? NSObject,
                  let bundleID = stringValue(info, "bundleIdentifier"),
                  !bundleID.isEmpty else { continue }
            let bundlePath = stringValue(info, "bundlePath") ?? ""
            var build: String?
            if !bundlePath.isEmpty,
               let plist = NSDictionary(contentsOfFile: bundlePath + "/Info.plist") {
                build = plist["CFBundleVersion"] as? String
            }
            result.append(InstalledApp(
                bundleID: bundleID,
                name: stringValue(info, "displayName") ?? bundleID,
                version: stringValue(info, "version"),
                build: build))
        }
        return result
    }

    private static func stringValue(_ object: NSObject, _ selectorName: String) -> String? {
        let selector = NSSelectorFromString(selectorName)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue() as? String
    }

    /// Fallback: scan Documents/Applications for .app bundles.
    static func scannedInstalledApps() -> [InstalledApp] {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        guard let appsDir = docs?.appendingPathComponent("Applications"),
              let entries = try? FileManager.default.contentsOfDirectory(
                at: appsDir, includingPropertiesForKeys: nil) else { return [] }
        var result: [InstalledApp] = []
        for entry in entries where entry.pathExtension == "app" {
            guard let plist = NSDictionary(
                contentsOf: entry.appendingPathComponent("Info.plist")),
                  let bundleID = plist["CFBundleIdentifier"] as? String else { continue }
            result.append(InstalledApp(
                bundleID: bundleID,
                name: (plist["CFBundleDisplayName"] as? String)
                    ?? (plist["CFBundleName"] as? String) ?? bundleID,
                version: plist["CFBundleShortVersionString"] as? String,
                build: plist["CFBundleVersion"] as? String))
        }
        return result
    }

    /// Source URLs the user added in LiveContainer itself.
    static func sourceURLs() -> [URL] {
        let raw = UserDefaults.standard.array(forKey: "LCAltStoreSourceURLs") ?? []
        var urls: [URL] = []
        for item in raw {
            if let string = item as? String, let url = URL(string: string) {
                urls.append(url)
            } else if let dict = item as? [String: Any],
                      let string = dict["url"] as? String ?? dict["sourceURL"] as? String,
                      let url = URL(string: string) {
                urls.append(url)
            }
        }
        return urls
    }
}

// MARK: - AltStore source parsing

struct SourceApp {
    var bundleID: String
    var name: String
    var iconURL: URL?
    var latest: SourceVersion
    var developerName: String?
    var subtitle: String?
    var appDescription: String?
    var detailURL: URL?
}

enum SourceFetcher {
    static func fetch(_ url: URL) async throws -> (name: String, apps: [SourceApp]) {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("LCAppUpdates/0.1", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw URLError(.cannotParseResponse) }
        let sourceName = root["name"] as? String ?? url.host ?? "Source"
        var apps: [SourceApp] = []
        for rawApp in root["apps"] as? [[String: Any]] ?? [] {
            guard let bundleID = rawApp["bundleIdentifier"] as? String,
                  let latest = latestVersion(of: rawApp, base: url) else { continue }
            // Detail page: explicit website if the source provides
            // one, otherwise derive the GitHub repo from the IPA
            // download URL (…/owner/repo/releases/download/…).
            // Never fall back to the source JSON address.
            var detail: URL?
            let parts = latest.downloadURL.pathComponents
                .filter { $0 != "/" }
            if latest.downloadURL.host == "github.com", parts.count >= 2 {
                detail = URL(string:
                    "https://github.com/\(parts[0])/\(parts[1])")
            } else {
                detail = ["website", "url", "homepage", "detailURL"]
                    .compactMap { (rawApp[$0] as? String).flatMap(URL.init(string:)) }
                    .first
            }
            apps.append(SourceApp(
                bundleID: bundleID,
                name: rawApp["name"] as? String ?? bundleID,
                iconURL: (rawApp["iconURL"] as? String).flatMap(URL.init(string:)),
                latest: latest,
                developerName: rawApp["developerName"] as? String,
                subtitle: rawApp["subtitle"] as? String,
                appDescription: rawApp["localizedDescription"] as? String,
                detailURL: detail))
        }
        return (sourceName, apps)
    }

    private static func latestVersion(of app: [String: Any], base: URL) -> SourceVersion? {
        var versions: [SourceVersion] = []
        for raw in app["versions"] as? [[String: Any]] ?? [] {
            guard let version = raw["version"] as? String,
                  VersionCompare.isVersionLike(version),
                  let download = (raw["downloadURL"] as? String).flatMap({ URL(string: $0, relativeTo: base)?.absoluteURL })
            else { continue }
            versions.append(SourceVersion(
                version: version,
                build: raw["buildVersion"] as? String,
                downloadURL: download,
                notes: raw["localizedDescription"] as? String,
                date: raw["date"] as? String,
                size: (raw["size"] as? NSNumber)?.int64Value,
                minOSVersion: raw["minOSVersion"] as? String))
        }
        if versions.isEmpty,
           let version = app["version"] as? String,
           VersionCompare.isVersionLike(version),
           let download = (app["downloadURL"] as? String).flatMap({ URL(string: $0, relativeTo: base)?.absoluteURL }) {
            versions.append(SourceVersion(
                version: version,
                build: app["buildVersion"] as? String,
                downloadURL: download,
                notes: app["versionDescription"] as? String,
                date: app["versionDate"] as? String,
                size: (app["size"] as? NSNumber)?.int64Value,
                minOSVersion: app["minOSVersion"] as? String))
        }
        // Sources list newest first, but do not trust the order.
        return versions.max {
            let byVersion = VersionCompare.compare($0.version, $1.version)
            if byVersion != .orderedSame { return byVersion == .orderedAscending }
            return VersionCompare.compare($0.build ?? "0", $1.build ?? "0") == .orderedAscending
        }
    }
}

// MARK: - State

@MainActor
final class UpdateState: ObservableObject {
    static let shared = UpdateState()

    @Published var updates: [AppUpdate] = []
    @Published var isChecking = false
    @Published var lastChecked: Date?
    @Published var sourceCount = 0
    @Published var installedCount = 0
    @Published var failedSources: [String] = []
    @Published var downloadingID: String?
    @Published var downloadProgress: Double = 0
    @Published var queuedIDs: [String] = []
    @Published var message: String?

    private var ignored: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "LCAppUpdates.ignored")
            as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "LCAppUpdates.ignored") }
    }

    private init() {}

    func checkIfStale(minInterval: TimeInterval = 30 * 60) async {
        if let lastChecked, Date().timeIntervalSince(lastChecked) < minInterval,
           !updates.isEmpty || sourceCount > 0 { return }
        await check()
    }

    func check() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }

        let installed = LCDiscovery.officialInstalledApps()
            ?? LCDiscovery.scannedInstalledApps()
        installedCount = installed.count
        let installedByID = Dictionary(
            installed.map { ($0.bundleID, $0) }, uniquingKeysWith: { first, _ in first })

        let urls = LCDiscovery.sourceURLs()
        sourceCount = urls.count
        var best: [String: AppUpdate] = [:]
        var failed: [String] = []

        await withTaskGroup(of: (String, [SourceApp])?.self) { group in
            for url in urls {
                group.addTask {
                    do { return try await SourceFetcher.fetch(url) }
                    catch { return nil }
                }
            }
            for await result in group {
                guard let (sourceName, apps) = result else {
                    failed.append("?")
                    continue
                }
                for app in apps {
                    guard let local = installedByID[app.bundleID],
                          VersionCompare.isNewer(app.latest, than: local),
                          ignored[app.bundleID] != app.latest.version else { continue }
                    let candidate = AppUpdate(
                        installed: local, latest: app.latest,
                        sourceName: sourceName, iconURL: app.iconURL,
                        developerName: app.developerName, subtitle: app.subtitle,
                        appDescription: app.appDescription, detailURL: app.detailURL)
                    if let existing = best[app.bundleID],
                       VersionCompare.compare(existing.latest.version, app.latest.version)
                        != .orderedAscending { continue }
                    best[app.bundleID] = candidate
                }
            }
        }

        updates = best.values.sorted {
            $0.installed.name.localizedCaseInsensitiveCompare($1.installed.name)
                == .orderedAscending
        }
        failedSources = failed
        lastChecked = Date()
        UpdateCoordinator.shared.applyBadge(updates.count)
    }

    func ignore(_ update: AppUpdate) {
        var dict = ignored
        dict[update.id] = update.latest.version
        ignored = dict
        updates.removeAll { $0.id == update.id }
        UpdateCoordinator.shared.applyBadge(updates.count)
    }

    func clearIgnored() {
        ignored = [:]
        Task { await check() }
    }

    // MARK: Download + hand off to LiveContainer's install flow

    func update(_ update: AppUpdate) {
        guard downloadingID == nil else {
            if !queuedIDs.contains(update.id) { queuedIDs.append(update.id) }
            return
        }
        Task { await performUpdate(update) }
    }

    func updateAll() {
        for update in updates where update.id != downloadingID
            && !queuedIDs.contains(update.id) {
            queuedIDs.append(update.id)
        }
        if downloadingID == nil, let first = queuedIDs.first,
           let update = updates.first(where: { $0.id == first }) {
            queuedIDs.removeFirst()
            Task { await performUpdate(update) }
        }
    }

    func cancelQueue() { queuedIDs = [] }

    private func performUpdate(_ update: AppUpdate) async {
        downloadingID = update.id
        downloadProgress = 0
        defer {
            downloadingID = nil
            downloadProgress = 0
            if let nextID = queuedIDs.first,
               let next = updates.first(where: { $0.id == nextID }) {
                queuedIDs.removeFirst()
                Task { await performUpdate(next) }
            }
        }
        do {
            let fileURL = try await Downloader.shared.download(
                update.latest.downloadURL,
                suggestedName: "\(update.installed.name)-\(update.latest.version).ipa"
            ) { [weak self] progress in
                Task { @MainActor in self?.downloadProgress = progress }
            }
            handOffToInstaller(fileURL)
            // The install prompt is LiveContainer's; refresh after it settles.
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            await check()
        } catch {
            message = "\(update.installed.name)：\(error.localizedDescription)"
        }
    }

    private func handOffToInstaller(_ fileURL: URL) {
        var components = URLComponents()
        components.scheme = "livecontainer"
        components.host = "install"
        components.queryItems = [URLQueryItem(name: "url", value: fileURL.absoluteString)]
        guard let url = components.url else { return }
        UIApplication.shared.open(url, options: [:]) { [weak self] success in
            if !success {
                Task { @MainActor in
                    self?.message = "无法调起 LiveContainer 安装流程，请确认 LC 为支持 Add-on 的版本。"
                }
            }
        }
    }
}

// MARK: - Downloader with progress

final class Downloader: NSObject, URLSessionDownloadDelegate {
    static let shared = Downloader()
    private var continuation: CheckedContinuation<URL, Error>?
    private var progressHandler: ((Double) -> Void)?
    private var destinationName = "update.ipa"
    private lazy var session = URLSession(
        configuration: .default, delegate: self, delegateQueue: nil)

    func download(_ url: URL, suggestedName: String,
                  progress: @escaping (Double) -> Void) async throws -> URL {
        destinationName = suggestedName
        progressHandler = progress
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            session.downloadTask(with: url).resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        progressHandler?(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LCAppUpdates", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let destination = dir.appendingPathComponent(destinationName)
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.moveItem(at: location, to: destination)
            continuation?.resume(returning: destination)
        } catch {
            continuation?.resume(throwing: error)
        }
        continuation = nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        guard let error, let continuation else { return }
        continuation.resume(throwing: error)
        self.continuation = nil
    }
}

// MARK: - Coordinator (tab lifecycle + badge)

@MainActor
final class UpdateCoordinator {
    static let shared = UpdateCoordinator()
    private var started = false
    private weak var hostingController: UIViewController?

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        NotificationCenter.default.addObserver(
            forName: UIScene.didActivateNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in await UpdateState.shared.checkIfStale() }
        }
        NotificationCenter.default.addObserver(
            forName: Notification.Name("LCUIAppListDidChangeNotification"),
            object: nil, queue: .main
        ) { _ in
            Task { @MainActor in await UpdateState.shared.check() }
        }
        Task { await UpdateState.shared.check() }
    }

    func makeTabViewController() -> UIViewController {
        start()
        let hosting = UIHostingController(rootView: UpdatesView())
        hosting.view.backgroundColor = .systemGroupedBackground
        hostingController = hosting
        Task { await UpdateState.shared.checkIfStale(minInterval: 5 * 60) }
        return hosting
    }

    func applyBadge(_ count: Int) {
        let selector = NSSelectorFromString("setBadge:forTab:")
        guard let cls = NSClassFromString("LCUITweakHelper"),
              let method = class_getClassMethod(cls, selector) else { return }
        typealias Fn = @convention(c) (AnyClass, Selector, NSString?, NSString) -> Bool
        let fn = unsafeBitCast(method_getImplementation(method), to: Fn.self)
        _ = fn(cls, selector, count > 0 ? "\(count)" as NSString : nil, "lcappupdates")
    }
}

// MARK: - UI

struct UpdatesView: View {
    @ObservedObject private var state = UpdateState.shared
    @State private var expandedID: String?

    var body: some View {
        NavigationStack {
            List {
                if state.sourceCount == 0 && !state.isChecking {
                    Section {
                        Label("还没有添加源。在 LiveContainer 的「源」里添加 AltStore 源后，这里会自动检查已安装应用的更新。",
                              systemImage: "books.vertical")
                            .foregroundStyle(.secondary)
                    }
                } else if state.updates.isEmpty && !state.isChecking {
                    Section {
                        Label("所有应用都是最新版", systemImage: "checkmark.circle")
                            .foregroundStyle(.secondary)
                    }
                }

                if !state.updates.isEmpty {
                    Section {
                        ForEach(state.updates) { update in
                            row(update)
                        }
                    } header: {
                        Text("\(state.updates.count) 个可用更新")
                    } footer: {
                        footerText
                    }
                }
            }
            .navigationTitle("更新")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if state.isChecking {
                        ProgressView()
                    } else {
                        Button {
                            Task { await state.check() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                }
                if state.updates.count > 1 {
                    ToolbarItem(placement: .topBarLeading) {
                        if state.queuedIDs.isEmpty {
                            Button("全部更新") { state.updateAll() }
                        } else {
                            Button("取消队列") { state.cancelQueue() }
                        }
                    }
                }
            }
            .refreshable { await state.check() }
            .alert("提示", isPresented: Binding(
                get: { state.message != nil },
                set: { if !$0 { state.message = nil } }
            )) {
                Button("好", role: .cancel) { state.message = nil }
            } message: {
                Text(state.message ?? "")
            }
        }
    }

    private var footerText: some View {
        var parts: [String] = []
        if let last = state.lastChecked {
            parts.append("上次检查 \(last.formatted(date: .omitted, time: .shortened))")
        }
        parts.append("已安装 \(state.installedCount) 个应用 · \(state.sourceCount) 个源")
        if !state.failedSources.isEmpty {
            parts.append("\(state.failedSources.count) 个源拉取失败")
        }
        return Text(parts.joined(separator: " · "))
    }

    @ViewBuilder
    private func row(_ update: AppUpdate) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                AsyncImage(url: update.iconURL) { image in
                    image.resizable().scaledToFit()
                } placeholder: {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.secondary.opacity(0.15))
                        .overlay(Image(systemName: "app").foregroundStyle(.secondary))
                }
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 2) {
                    Text(update.installed.name).font(.headline)
                    Text("\(update.installed.version ?? "?") → \(update.latest.version) · \(update.sourceName)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer()
                updateButton(update)
            }

            Button {
                withAnimation {
                    expandedID = expandedID == update.id ? nil : update.id
                }
            } label: {
                Label(expandedID == update.id ? "收起详情" : "查看详情",
                      systemImage: expandedID == update.id
                        ? "chevron.up" : "chevron.down")
                    .font(.subheadline)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tint)

            if expandedID == update.id {
            if let subtitle = update.subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let notes = update.latest.notes, !notes.isEmpty {
                Text(notes)
                    .font(.subheadline)
            } else if let description = update.appDescription, !description.isEmpty {
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Text(detailLine(update))
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack(spacing: 16) {
                if let detailURL = update.detailURL {
                    Link(destination: detailURL) {
                        Label("详情链接", systemImage: "safari")
                    }
                }
                Link(destination: update.latest.downloadURL) {
                    Label("下载地址", systemImage: "link")
                }
            }
            .font(.subheadline)
            }
        }
        .padding(.vertical, 4)
        .swipeActions(edge: .trailing) {
            Button("忽略此版本", role: .destructive) { state.ignore(update) }
        }
    }

    private func detailLine(_ update: AppUpdate) -> String {
        var parts: [String] = []
        if let developer = update.developerName, !developer.isEmpty {
            parts.append(developer)
        }
        if let build = update.latest.build, !build.isEmpty {
            parts.append("Build \(build)")
        }
        if let date = update.latest.date, !date.isEmpty {
            parts.append(String(date.prefix(10)))
        }
        if let size = update.latest.size, size > 0 {
            parts.append(ByteCountFormatter.string(
                fromByteCount: size, countStyle: .file))
        }
        if let minOS = update.latest.minOSVersion, !minOS.isEmpty {
            parts.append("iOS \(minOS)+")
        }
        parts.append(update.installed.bundleID)
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func updateButton(_ update: AppUpdate) -> some View {
        if state.downloadingID == update.id {
            ZStack {
                Circle().stroke(Color.secondary.opacity(0.25), lineWidth: 3)
                Circle()
                    .trim(from: 0, to: max(state.downloadProgress, 0.02))
                    .stroke(Color.accentColor,
                            style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 30, height: 30)
        } else if state.queuedIDs.contains(update.id) {
            Text("排队中").font(.subheadline).foregroundStyle(.secondary)
        } else {
            Button("更新") { state.update(update) }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
        }
    }
}
