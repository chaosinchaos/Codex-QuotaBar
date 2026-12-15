import Foundation

@main @MainActor
struct AntigravitySupportTests {
  static var checks = 0
  static func check(_ value: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    precondition(value(), message)
  }
  static func payload(
    fraction: Any = 0.995, reset: String = "2030-01-08T01:02:03.123Z", status: String = "SUCCESS",
    command: String = "usage"
  ) throws -> Data {
    try JSONSerialization.data(withJSONObject: [
      "status": status,
      "command": [
        "name": command,
        "data": [
          "groups": [
            [
              "name": "Claude and GPT models",
              "buckets": [
                [
                  "window": "weekly", "remaining_fraction": 1, "reset_time": "2030-01-08T01:00:00Z",
                ],
                ["window": "5h", "remaining_fraction": 1, "reset_time": "1970-01-01T00:00:00Z"],
              ],
            ],
            [
              "name": "Gemini Models",
              "buckets": [
                ["window": "weekly", "remaining_fraction": fraction, "reset_time": reset],
                ["window": "5h", "remaining_fraction": 0.98, "reset_time": "2030-01-02T01:00:00Z"],
              ],
            ],
          ]
        ],
      ],
    ])
  }
  static func reject(_ data: Data, _ label: String) {
    do {
      _ = try AntigravitySnapshot.decode(data)
      preconditionFailure(label)
    } catch { check(error is AntigravityError, label) }
  }
  static func main() async throws {
    if CommandLine.arguments.contains("--live") {
      let result = try await AntigravityClient.fetch()
      for group in result.groups {
        for bucket in group.buckets {
          print(
            "LIVE \(group.name) \(bucket.window.rawValue) \(bucket.percentageText) reset=\(bucket.resetText)"
          )
        }
      }
      return
    }
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    let snapshot = try AntigravitySnapshot.decode(payload(), at: date)
    check(snapshot.groups.count == 2, "both model families retained")
    check(
      snapshot.group(selected: "")?.name == "Gemini Models",
      "auto selection prefers Gemini, not the first row")
    check(
      snapshot.group(selected: "missing") == nil,
      "missing explicit group cannot silently switch families")
    let gemini = snapshot.group(selected: "Gemini Models")!
    check(gemini.bucket(.weekly)?.remainingPercent == 99, "non-full quota never rounds up to 100")
    check(gemini.bucket(.fiveHour)?.remainingPercent == 98, "five-hour percentage")
    check(gemini.bucket(.weekly)?.resetAt != nil, "fractional ISO timestamp supported")
    let thirdParty = snapshot.group(selected: "Claude and GPT models")!
    check(thirdParty.bucket(.fiveHour)?.notStarted == true, "epoch means window not started")
    check(thirdParty.bucket(.fiveHour)?.resetAt == nil, "never show a 1970 reset date")
    check(thirdParty.bucket(.weekly)?.resetAt != nil, "plain ISO timestamp supported")
    let missing = try AntigravitySnapshot.decode(payload(fraction: NSNull()), at: date)
    check(
      missing.group(selected: "")?.bucket(.weekly)?.remainingPercent == nil,
      "missing fraction is unknown, never 100")
    check(
      missing.group(selected: "")?.bucket(.weekly)?.percentageText == "暂不可用",
      "unknown data has explicit text")
    let zero = try AntigravitySnapshot.decode(payload(fraction: 0))
    check(zero.group(selected: "")?.bucket(.weekly)?.remainingPercent == 0, "zero quota retained")
    reject(try payload(fraction: -0.1), "negative fraction rejected")
    reject(try payload(fraction: 1.1), "out-of-range fraction rejected")
    reject(try payload(fraction: "not-a-number"), "wrong fraction type rejected")
    reject(try payload(reset: "tomorrow"), "bad date rejected")
    reject(try payload(status: "ERROR"), "error envelope not shown as valid quota")
    reject(try payload(command: "other"), "wrong command not parsed as quota")
    reject(Data("not-json".utf8), "non-JSON rejected without echoing private text")
    reject(
      Data(#"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[]}}}"#.utf8),
      "empty response not shown as 100")

    let suite = "quotabar-agy-test-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer {
      defaults.removePersistentDomain(forName: suite)
      defaults.synchronize()
    }
    let prefs = QuotaBarPreferences(defaults: defaults)
    check(prefs.mode == .codex, "existing users keep Codex-only default until configured")
    check(prefs.antigravityWindow == .fiveHour, "five-hour default")
    prefs.mode = .both
    prefs.antigravityGroup = "Claude and GPT models"
    prefs.antigravityWindow = .weekly
    let restored = QuotaBarPreferences(defaults: defaults)
    check(
      restored.mode == .both && restored.antigravityGroup == prefs.antigravityGroup
        && restored.antigravityWindow == .weekly, "all choices restored")
    check(
      QuotaBarDisplayMode.both.showsCodex && QuotaBarDisplayMode.both.showsAntigravity,
      "both providers visible")
    check(
      !QuotaBarDisplayMode.codex.showsAntigravity && !QuotaBarDisplayMode.antigravity.showsCodex,
      "single-provider modes")
    defaults.set("future-invalid-mode", forKey: "menuBarDisplayMode")
    check(
      QuotaBarPreferences(defaults: defaults).mode == .codex,
      "unknown stored mode safely falls back")

    var shouldFail = false
    var clock = date
    var calls = 0
    let model = AntigravityModel(
      automaticRefresh: false, now: { clock },
      fetch: {
        calls += 1
        if shouldFail {
          throw NSError(
            domain: "test", code: 7,
            userInfo: [NSLocalizedDescriptionKey: "private-token /Users/private-person"])
        }
        return snapshot
      })
    check(
      model.percentageText(group: "", window: .weekly) == "!",
      "unavailable quota is not a fabricated percentage")
    await model.refresh()
    check(
      model.percentageText(group: "", window: .weekly) == "99%",
      "healthy weekly label is percentage only")
    check(
      model.percentageText(group: "", window: .fiveHour) == "98%",
      "five-hour label is percentage only")
    check(
      model.percentageText(group: "missing", window: .weekly) == "!",
      "missing selected group indicates error")
    shouldFail = true
    await model.refresh()
    check(
      model.snapshot == snapshot && model.percentageText(group: "", window: .weekly) == "99%*",
      "failed refresh preserves visibly stale data")
    check(
      model.updateText.contains("上次成功") && !model.updateText.contains("private-token"),
      "failure footer is explicit and redacted")
    shouldFail = false
    await model.refresh()
    check(!model.isStale && model.lastError == nil, "successful recovery clears stale marker")
    clock = date.addingTimeInterval(901)
    check(
      model.isStale && model.percentageText(group: "", window: .weekly).hasSuffix("*"),
      "old snapshot marked stale even without transport error")
    check(calls == 3, "no implicit CLI calls during deterministic tests")

    var continuation: CheckedContinuation<AntigravitySnapshot, Error>?
    var parallelCalls = 0
    let waiting = AntigravityModel(
      automaticRefresh: false,
      fetch: {
        parallelCalls += 1
        return try await withCheckedThrowingContinuation { continuation = $0 }
      })
    let first = Task { @MainActor in await waiting.refresh() }
    while continuation == nil { await Task.yield() }
    check(
      waiting.percentageText(group: "", window: .weekly) == "…",
      "initial loading distinguished from failure")
    await waiting.refresh()
    check(parallelCalls == 1, "concurrent refresh does not spawn duplicate CLI processes")
    continuation?.resume(returning: snapshot)
    await first.value
    check(!waiting.isRefreshing, "refresh state cleared after completion")

    if let fixtures = CommandLine.arguments.dropFirst().first {
      let root = URL(fileURLWithPath: fixtures)
      let bytes = try AntigravityClient.run(
        executable: root.appendingPathComponent("agy-success"), timeout: 2)
      let processSnapshot = try AntigravitySnapshot.decode(bytes)
      check(
        processSnapshot.group(selected: "")?.bucket(.fiveHour)?.remainingPercent == 98,
        "real Process pipe returns correct complete JSON")
      let start = ProcessInfo.processInfo.systemUptime
      do {
        _ = try AntigravityClient.run(
          executable: root.appendingPathComponent("agy-hang"), timeout: 0.1)
        preconditionFailure("timeout")
      } catch AntigravityError.timedOut {
        check(
          ProcessInfo.processInfo.systemUptime - start < 2,
          "hung CLI is terminated within a bounded time")
      }
      do {
        _ = try AntigravityClient.run(
          executable: root.appendingPathComponent("agy-oversized"), timeout: 2, maxBytes: 128)
        preconditionFailure("size cap")
      } catch AntigravityError.outputTooLarge { check(true, "oversized output terminated") }
      do {
        _ = try AntigravityClient.run(
          executable: root.appendingPathComponent("agy-fail"), timeout: 2)
        preconditionFailure("exit status")
      } catch AntigravityError.cliFailed(let code) {
        check(code == 7, "CLI exit status preserved without leaking stderr")
      }
    }
    print("PASS: \(checks) Antigravity checks; no model requests or reset calls")
  }
}
