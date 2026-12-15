import Combine
import Darwin
import Foundation

enum QuotaBarDisplayMode: String, CaseIterable, Identifiable {
  case codex, antigravity, both
  var id: String { rawValue }
  var title: String {
    switch self {
    case .codex: return "仅 Codex"
    case .antigravity: return "仅 Antigravity"
    case .both: return "Codex + Antigravity"
    }
  }
  var showsCodex: Bool { self != .antigravity }
  var showsAntigravity: Bool { self != .codex }
}

enum AntigravityWindow: String, CaseIterable, Identifiable {
  case weekly
  case fiveHour = "5h"
  var id: String { rawValue }
  var title: String { self == .weekly ? "周额度" : "5 小时额度" }
}

@MainActor
final class QuotaBarPreferences: ObservableObject {
  private let defaults: UserDefaults
  @Published var mode: QuotaBarDisplayMode {
    didSet { defaults.set(mode.rawValue, forKey: "menuBarDisplayMode") }
  }
  @Published var antigravityGroup: String {
    didSet { defaults.set(antigravityGroup, forKey: "antigravityMenuBarGroup") }
  }
  @Published var antigravityWindow: AntigravityWindow {
    didSet { defaults.set(antigravityWindow.rawValue, forKey: "antigravityMenuBarWindow") }
  }
  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    mode =
      QuotaBarDisplayMode(rawValue: defaults.string(forKey: "menuBarDisplayMode") ?? "") ?? .codex
    antigravityGroup = defaults.string(forKey: "antigravityMenuBarGroup") ?? ""
    antigravityWindow =
      AntigravityWindow(rawValue: defaults.string(forKey: "antigravityMenuBarWindow") ?? "")
      ?? .fiveHour
  }
}

struct AntigravityBucket: Identifiable, Equatable {
  let window: AntigravityWindow
  let remainingFraction: Double?
  let resetAt: Date?
  let notStarted: Bool
  var id: AntigravityWindow { window }
  var remainingPercent: Int? {
    remainingFraction.map { Int(($0 * 100).rounded(.down)) }
  }
  var percentageText: String { remainingPercent.map { "\($0)%" } ?? "暂不可用" }
  var resetText: String {
    if notStarted { return "尚未开始计时" }
    if let resetAt { return resetAt.formatted(date: .abbreviated, time: .shortened) }
    return "服务端未提供重置时间"
  }
}

struct AntigravityGroup: Identifiable, Equatable {
  let name: String
  let buckets: [AntigravityBucket]
  var id: String { name }
  func bucket(_ window: AntigravityWindow) -> AntigravityBucket? {
    buckets.first { $0.window == window }
  }
}

struct AntigravitySnapshot: Equatable {
  let groups: [AntigravityGroup]
  let fetchedAt: Date

  func group(selected name: String) -> AntigravityGroup? {
    if !name.isEmpty { return groups.first { $0.name == name } }
    return groups.first { $0.name.localizedCaseInsensitiveContains("gemini") } ?? groups.first
  }

  static func decode(_ data: Data, at date: Date = .now) throws -> Self {
    struct Envelope: Decodable {
      let status: String
      let command: Command?
      struct Command: Decodable {
        let name: String
        let data: Content?
      }
      struct Content: Decodable { let groups: [Group] }
      struct Group: Decodable {
        let name: String
        let buckets: [Bucket]
      }
      struct Bucket: Decodable {
        let window: String
        let remaining_fraction: Double?
        let reset_time: String?
      }
    }
    let envelope: Envelope
    do { envelope = try JSONDecoder().decode(Envelope.self, from: data) } catch {
      throw AntigravityError.invalidData
    }
    guard envelope.status == "SUCCESS" else { throw AntigravityError.queryFailed }
    guard envelope.command?.name == "usage",
      let rows = envelope.command?.data?.groups, !rows.isEmpty, rows.count <= 32
    else { throw AntigravityError.invalidData }
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let standard = ISO8601DateFormatter()
    standard.formatOptions = [.withInternetDateTime]
    var names = Set<String>()
    var usableCount = 0
    let groups = try rows.map { row -> AntigravityGroup in
      guard !row.name.isEmpty, row.name.count <= 120, !row.name.contains("\n"),
        names.insert(row.name).inserted, row.buckets.count <= 16
      else { throw AntigravityError.invalidData }
      var windows = Set<AntigravityWindow>()
      let buckets = try row.buckets.compactMap { item -> AntigravityBucket? in
        // New unknown windows are not silently relabelled as a five-hour or weekly limit.
        guard let window = AntigravityWindow(rawValue: item.window) else { return nil }
        guard windows.insert(window).inserted else { throw AntigravityError.invalidData }
        if let fraction = item.remaining_fraction {
          guard fraction.isFinite, (0...1).contains(fraction) else {
            throw AntigravityError.invalidData
          }
          usableCount += 1
        }
        var resetAt: Date?
        var notStarted = false
        if let raw = item.reset_time, !raw.isEmpty {
          guard let parsed = fractional.date(from: raw) ?? standard.date(from: raw) else {
            throw AntigravityError.invalidData
          }
          // The official CLI reports Unix epoch for an unused window; do not show 1970.
          if parsed.timeIntervalSince1970 <= 1 {
            notStarted = item.remaining_fraction == 1
          } else {
            resetAt = parsed
          }
        }
        return AntigravityBucket(
          window: window, remainingFraction: item.remaining_fraction,
          resetAt: resetAt, notStarted: notStarted)
      }
      return AntigravityGroup(name: row.name, buckets: buckets)
    }
    guard usableCount > 0 else { throw AntigravityError.invalidData }
    return Self(groups: groups, fetchedAt: date)
  }
}

enum AntigravityError: LocalizedError {
  case cliMissing
  case cliFailed(Int32)
  case timedOut, outputTooLarge, invalidData, localFailure, queryFailed
  var errorDescription: String? {
    switch self {
    case .cliMissing: return "未找到 agy CLI，请安装 Google 官方 Antigravity CLI"
    case .cliFailed(let code): return "agy 额度查询失败（退出码 \(code)）；请在 Antigravity 中检查登录状态"
    case .timedOut: return "agy 额度查询超时"
    case .outputTooLarge: return "agy 响应超出安全大小限制"
    case .invalidData: return "agy 返回的额度格式不兼容或数据不完整"
    case .localFailure: return "无法启动 agy 额度查询"
    case .queryFailed: return "Antigravity 未返回成功结果；请检查登录状态或稍后刷新"
    }
  }
}

enum AntigravityClient {
  static func executable(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
    [
      home.appendingPathComponent(".local/bin/agy"), URL(fileURLWithPath: "/opt/homebrew/bin/agy"),
      URL(fileURLWithPath: "/usr/local/bin/agy"),
    ].first {
      FileManager.default.isExecutableFile(atPath: $0.path)
    }
  }
  static func fetch() async throws -> AntigravitySnapshot {
    try await Task.detached(priority: .utility) {
      guard let executable = executable() else { throw AntigravityError.cliMissing }
      return try AntigravitySnapshot.decode(run(executable: executable))
    }.value
  }

  // Never invoke a shell. Bounded non-blocking reads also handle a hung/very verbose CLI.
  static func run(executable: URL, timeout: TimeInterval = 35, maxBytes: Int = 2_000_000) throws
    -> Data
  {
    let process = Process()
    let output = Pipe()
    process.executableURL = executable
    process.arguments = ["usage", "--json"]
    process.currentDirectoryURL = FileManager.default.temporaryDirectory
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice  // No raw login/error text in logs or on disk.
    do { try process.run() } catch { throw AntigravityError.localFailure }
    defer {
      if process.isRunning { stop(process) }
      try? output.fileHandleForReading.close()
    }
    let fd = output.fileHandleForReading.fileDescriptor
    let flags = fcntl(fd, F_GETFL)
    guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
      throw AntigravityError.localFailure
    }
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 16_384)
    while true {
      if ProcessInfo.processInfo.systemUptime >= deadline { throw AntigravityError.timedOut }
      var descriptor = pollfd(fd: fd, events: Int16(POLLIN | POLLHUP), revents: 0)
      _ = poll(&descriptor, 1, 100)
      while true {
        let count = Darwin.read(fd, &buffer, buffer.count)
        if count > 0 {
          guard data.count + count <= maxBytes else { throw AntigravityError.outputTooLarge }
          data.append(contentsOf: buffer.prefix(count))
        } else {
          break
        }
      }
      if !process.isRunning { break }
      if descriptor.revents & Int16(POLLHUP) != 0 { Thread.sleep(forTimeInterval: 0.01) }
    }
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      throw AntigravityError.cliFailed(process.terminationStatus)
    }
    return data
  }
  private static func stop(_ process: Process) {
    guard process.isRunning else { return }
    process.terminate()
    let deadline = ProcessInfo.processInfo.systemUptime + 0.5
    while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
      Thread.sleep(forTimeInterval: 0.01)
    }
    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    process.waitUntilExit()
  }
}

@MainActor
final class AntigravityModel: ObservableObject {
  @Published private(set) var snapshot: AntigravitySnapshot?
  @Published private(set) var isRefreshing = false
  @Published private(set) var lastError: String?
  private let fetch: () async throws -> AntigravitySnapshot
  private let now: () -> Date
  private let diagnosticDefaults: UserDefaults?
  private var polling: Task<Void, Never>?

  init(
    automaticRefresh: Bool = true, now: @escaping () -> Date = { .now },
    diagnosticDefaults: UserDefaults? = nil,
    fetch: @escaping () async throws -> AntigravitySnapshot = AntigravityClient.fetch
  ) {
    self.fetch = fetch
    self.now = now
    self.diagnosticDefaults = diagnosticDefaults
    if automaticRefresh {
      polling = Task { [weak self] in
        await self?.refresh()
        while !Task.isCancelled {
          do { try await Task.sleep(for: .seconds(300)) } catch { return }
          await self?.refresh()
        }
      }
    }
  }
  deinit { polling?.cancel() }
  var isStale: Bool {
    guard let snapshot else { return false }
    return lastError != nil || now().timeIntervalSince(snapshot.fetchedAt) > 900
  }
  func percentageText(group: String, window: AntigravityWindow) -> String {
    guard let snapshot else { return isRefreshing ? "…" : "!" }
    guard let percentage = snapshot.group(selected: group)?.bucket(window)?.remainingPercent else {
      return "!"
    }
    return "\(percentage)%" + (isStale ? "*" : "")
  }
  var updateText: String {
    guard let snapshot else { return lastError ?? "正在读取 Antigravity 额度…" }
    let time = snapshot.fetchedAt.formatted(date: .abbreviated, time: .shortened)
    if let lastError { return "\(lastError)；显示上次成功数据（\(time)）" }
    if isStale { return "数据已过期，等待刷新；上次成功：\(time)" }
    return "更新于 \(time)"
  }
  func refresh() async {
    guard !isRefreshing else { return }
    isRefreshing = true
    defer { isRefreshing = false }
    do {
      snapshot = try await fetch()
      lastError = nil
      diagnosticDefaults?.set("success", forKey: "antigravityLastRefreshStatus")
      diagnosticDefaults?.set(now(), forKey: "antigravityLastSuccessAt")
    } catch {
      lastError =
        (error as? AntigravityError)?.errorDescription
        ?? AntigravityError.localFailure.errorDescription
      diagnosticDefaults?.set("failed", forKey: "antigravityLastRefreshStatus")
    }
  }
}
