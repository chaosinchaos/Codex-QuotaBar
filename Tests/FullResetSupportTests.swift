import Foundation

private final class MockRPC: FullResetRPCTransport {
  var limits: CodexResetClient.Limits
  var reads = 0, writes = 0
  var failRead = false, failWrite = false
  var beforeRead: (() -> Void)?
  var outcome: FullResetOutcome = .reset
  init(_ limits: CodexResetClient.Limits) { self.limits = limits }
  func readLimits() throws -> CodexResetClient.Limits {
    reads += 1
    beforeRead?()
    if failRead || reads > 1 { throw FullResetError.timedOut }
    return limits
  }
  func redeem(_ attempt: FullResetAttempt) throws -> FullResetOutcome {
    writes += 1
    if failWrite { throw FullResetError.timedOut }
    return outcome
  }
  func close() {}
}

@MainActor
private final class Fixture {
  static var suites: [String] = []
  let suite = "quotabar-confirmation-test-\(UUID().uuidString)"
  let defaults: UserDefaults
  var date = Date(timeIntervalSince1970: 1_800_000_000)
  var reads = 0, writes = 0
  var keys: [String] = []
  var results: [FullResetSubmission] = [.reply(.reset)]
  var read: ((Int) throws -> FullResetObservation)?
  var beforeSubmit: (() -> Void)?
  var onRead: (() -> Void)?
  var blocked: CheckedContinuation<FullResetSubmission, Never>?
  var blockSubmit = false
  init() {
    defaults = UserDefaults(suiteName: suite)!
    Self.suites.append(suite)
  }
  deinit { defaults.removePersistentDomain(forName: suite) }
  var credit: FullResetCredit {
    .init(id: "private-test-credit", expiresAt: date.addingTimeInterval(3600))
  }
  func snapshot(
    status: String? = "available", changed: Bool = false, account: String = "private-test-account",
    details: Bool = true
  ) -> FullResetObservation {
    .init(
      accountID: account, creditStatus: status, detailsAvailable: details,
      weeklyResetAt: Date(timeIntervalSince1970: changed ? 1_800_700_000 : 1_800_600_000),
      weeklyUsedPercent: changed ? 0 : 70)
  }
  lazy var scheduler = makeScheduler()
  func makeScheduler() -> FullResetScheduler {
    FullResetScheduler(
      defaults: defaults, scheduleTimers: false, now: { [unowned self] in self.date },
      observe: { [unowned self] _ in
        self.reads += 1
        self.onRead?()
        if let read = self.read { return try read(self.reads) }
        return self.snapshot(status: self.reads == 1 ? "available" : nil)
      },
      submit: { [unowned self] _, attempt in
        self.writes += 1
        self.keys.append(attempt.idempotencyKey)
        self.beforeSubmit?()
        if self.blockSubmit { return await withCheckedContinuation { self.blocked = $0 } }
        return self.results[min(self.writes - 1, self.results.count - 1)]
      })
  }
  func start(_ credit: FullResetCredit? = nil) {
    scheduler.update(
      accountID: "private-test-account", credit: credit ?? self.credit, detailsAvailable: true)
    scheduler.enabled = true
  }
  func savedRun() -> FullResetRun? {
    guard let data = defaults.data(forKey: "autoFullResetRun") else { return nil }
    return try? JSONDecoder().decode(FullResetRun.self, from: data)
  }
  func next(_ scheduler: FullResetScheduler? = nil) async {
    guard let run = savedRun() else { return }
    date = max(date, run.nextActionAt)
    await (scheduler ?? self.scheduler).performDueAction()
  }
}

@main @MainActor
struct FullResetSupportTests {
  static var checks = 0
  static func check(_ value: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    precondition(value(), message)
  }
  static func main() async throws {
    defer {
      for suite in Fixture.suites {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
      }
    }
    if CommandLine.arguments.contains("--read-only") {
      print("READ_ONLY_OK available=\(try await CodexResetClient.readOnlyCheck())")
      return
    }
    let base = Date(timeIntervalSince1970: 1_800_000_000)
    let credit = FullResetCredit(
      id: "private-test-credit", expiresAt: base.addingTimeInterval(3600))
    let plan = FullResetPlan.make(accountID: "private-test-account", credit: credit, now: base)!
    check(plan.fireAt == base, "catch-up inside two-hour lead")
    let future = FullResetCredit(id: "future", expiresAt: base.addingTimeInterval(86400))
    check(
      FullResetPlan.make(accountID: plan.accountID, credit: future, now: base)?.fireAt
        == future.expiresAt.addingTimeInterval(-7200), "two-hour one-shot")
    check(
      FullResetPlan.make(
        accountID: plan.accountID, credit: .init(id: "expired", expiresAt: base), now: base) == nil,
      "expired not scheduled")
    check(
      plan.retry(now: base)?.fireAt == base.addingTimeInterval(300), "five-minute one-shot retry")
    check(
      plan.retry(now: credit.expiresAt.addingTimeInterval(-60)) == nil, "one-minute stop margin")

    // Regression: a POST succeeds but an immediate GET would fail or be stale.
    let limits = CodexResetClient.Limits(
      accountId: plan.accountID,
      rateLimitResetCredits: .init(
        availableCount: 1,
        credits: [
          .init(
            id: credit.id, resetType: "codexRateLimits", status: "available",
            expiresAt: credit.expiresAt.timeIntervalSince1970)
        ]), rateLimits: nil)
    let attempt = FullResetAttempt(
      accountID: plan.accountID, creditID: credit.id, idempotencyKey: "test-key")
    let rpc = MockRPC(limits)
    if case .reply(.reset) = CodexResetClient.submit(plan, attempt, rpc: rpc, now: { base }) {
    } else {
      preconditionFailure("must preserve successful receipt")
    }
    check(rpc.reads == 1 && rpc.writes == 1, "no post-submit GET before returning receipt")
    let bad = MockRPC(limits)
    bad.failRead = true
    if case .notSent = CodexResetClient.submit(plan, attempt, rpc: bad, now: { base }) {
    } else {
      preconditionFailure("preflight failure")
    }
    check(bad.writes == 0, "preflight failure never sends POST")
    let lost = MockRPC(limits)
    lost.failWrite = true
    if case .uncertain = CodexResetClient.submit(plan, attempt, rpc: lost, now: { base }) {
    } else {
      preconditionFailure("lost receipt ambiguous")
    }
    check(lost.writes == 1, "lost receipt only one write")
    let changedAccount = MockRPC(
      .init(
        accountId: "other", rateLimitResetCredits: limits.rateLimitResetCredits, rateLimits: nil))
    _ = CodexResetClient.submit(plan, attempt, rpc: changedAccount, now: { base })
    check(changedAccount.writes == 0, "account mismatch blocks write")
    let slow = MockRPC(limits)
    _ = CodexResetClient.submit(
      plan, attempt, rpc: slow, now: { credit.expiresAt.addingTimeInterval(1) })
    check(slow.writes == 0, "fresh expiry check after slow preflight")

    let off = Fixture()
    off.scheduler.update(accountID: plan.accountID, credit: off.credit, detailsAvailable: true)
    await off.scheduler.performDueAction()
    check(!off.scheduler.enabled && off.writes == 0, "public default off")
    off.scheduler.enabled = true
    let initialTime = off.scheduler.nextExecution
    off.scheduler.update(accountID: plan.accountID, credit: nil, detailsAvailable: false)
    check(
      off.scheduler.nextExecution == initialTime, "transient missing details preserves schedule")

    let success = Fixture()
    success.read = { n in
      if n > 1 { throw FullResetError.timedOut }
      return success.snapshot()
    }
    success.beforeSubmit = {
      check(success.savedRun()?.phase == .awaitingReceipt, "pending state saved BEFORE POST")
      check(success.savedRun()?.baseline != nil, "baseline persisted before POST")
    }
    success.start()
    await success.scheduler.performDueAction()
    check(
      success.writes == 1 && success.scheduler.lastSuccess != nil,
      "receipt means success despite GET failure")
    check(success.savedRun()?.receipt == .reset, "success receipt durably saved")
    let resumedSuccess = success.makeScheduler()
    for _ in 0..<7 { await success.next(resumedSuccess) }
    check(success.writes == 1, "restart and six failed GETs never repeat POST")
    check(
      resumedSuccess.lastResult?.contains("已确认") == true && success.savedRun() == nil,
      "GET failure cannot downgrade success")
    check(
      resumedSuccess.historyText.contains("刷新") && resumedSuccess.historyText.contains("成功"),
      "success and refresh failures separately recorded")
    let resultBefore = resumedSuccess.lastResult
    resumedSuccess.update(accountID: plan.accountID, credit: future, detailsAvailable: true)
    check(resumedSuccess.lastResult == resultBefore, "new schedule preserves prior result")

    let stale = Fixture()
    stale.read = { _ in stale.snapshot() }
    stale.start()
    await stale.scheduler.performDueAction()
    for _ in 0..<7 { await stale.next() }
    check(
      stale.writes == 1 && stale.scheduler.lastResult?.contains("已确认") == true,
      "stale credit details cannot negate receipt")

    let already = Fixture()
    already.results = [.reply(.alreadyRedeemed)]
    already.start()
    await already.scheduler.performDueAction()
    check(
      already.scheduler.lastSuccess != nil && already.savedRun() == nil,
      "alreadyRedeemed is authoritative success")

    let external = Fixture()
    external.results = [.uncertain("连接超时")]
    external.read = { n in external.snapshot(status: n == 1 ? "available" : nil, changed: n > 1) }
    external.start()
    await external.scheduler.performDueAction()
    let originalKey = external.savedRun()?.attempt.idempotencyKey
    await external.next()
    check(
      external.scheduler.lastResult?.contains("来源未确认") == true,
      "official reset not attributed to app")
    check(
      external.scheduler.lastSuccess == nil && external.writes == 1,
      "observed window change never fabricates success")
    external.scheduler.update(accountID: plan.accountID, credit: future, detailsAvailable: true)
    check(
      external.savedRun()?.attempt.idempotencyKey == originalKey,
      "next credit does not replace pending request")
    let restored = external.makeScheduler()
    external.date = credit.expiresAt.addingTimeInterval(60)
    for _ in 0..<8 { await external.next(restored) }
    check(external.writes == 1, "ambiguous request is GET-only, even after expiry and restart")
    check(
      restored.lastSuccess == nil && restored.lastResult?.contains("未确认") == true,
      "unconfirmed outcome remains explicit after checks exhausted")
    check(
      restored.nextExecution == future.expiresAt.addingTimeInterval(-7200),
      "next schedule resumes without hiding previous result")
    check(
      !restored.historyText.contains("private-test-")
        && !restored.historyText.contains(originalKey!),
      "exported history omits account/credit/request IDs")

    let none = Fixture()
    none.results = [.reply(.nothingToReset), .reply(.reset)]
    none.read = { n in none.snapshot(status: n > 2 ? nil : "available") }
    none.start()
    await none.scheduler.performDueAction()
    check(
      none.savedRun()?.phase == .prepared && none.scheduler.lastSuccess == nil,
      "nothingToReset not a success")
    await none.next()
    check(
      none.writes == 2 && none.keys[0] != none.keys[1],
      "definitive non-redemption gets new logical request ID")
    check(
      none.scheduler.historyText.contains("nothingToReset") && none.scheduler.lastSuccess != nil,
      "outcome codes retained")

    let notSent = Fixture()
    notSent.results = [.notSent("客户端暂不可用"), .reply(.reset)]
    notSent.read = { n in notSent.snapshot(status: n > 2 ? nil : "available") }
    notSent.start()
    await notSent.scheduler.performDueAction()
    await notSent.next()
    check(
      notSent.keys.count == 2 && notSent.keys[0] == notSent.keys[1],
      "definitely unsent retry keeps request ID")

    let mismatch = Fixture()
    mismatch.read = { _ in mismatch.snapshot(account: "other") }
    mismatch.start()
    await mismatch.scheduler.performDueAction()
    check(
      mismatch.writes == 0 && mismatch.scheduler.lastResult?.contains("账号") == true,
      "account change halts before POST")
    let expiry = Fixture()
    let expiring = expiry.credit
    expiry.onRead = { expiry.date = expiring.expiresAt.addingTimeInterval(1) }
    expiry.start(expiring)
    await expiry.scheduler.performDueAction()
    check(
      expiry.writes == 0 && expiry.scheduler.lastResult?.contains("过期") == true,
      "expiry during asynchronous preflight blocks write")
    let asleep = Fixture()
    asleep.start()
    asleep.date = asleep.credit.expiresAt.addingTimeInterval(4000)
    await asleep.scheduler.performDueAction()
    check(asleep.writes == 0, "wake after expiry skips redemption")

    let concurrent = Fixture()
    concurrent.blockSubmit = true
    concurrent.start()
    let task = Task { @MainActor in await concurrent.scheduler.performDueAction() }
    while concurrent.blocked == nil { await Task.yield() }
    await concurrent.scheduler.performDueAction()
    check(concurrent.writes == 1, "overlapping timer/refresh cannot double submit")
    concurrent.scheduler.enabled = false
    concurrent.blocked?.resume(returning: .reply(.reset))
    await task.value
    check(
      concurrent.scheduler.lastSuccess != nil && concurrent.writes == 1,
      "disabling during flight retains genuine receipt")

    let corrupt = Fixture()
    corrupt.defaults.set(Data("broken".utf8), forKey: "autoFullResetRun")
    corrupt.start()
    await corrupt.scheduler.performDueAction()
    check(
      corrupt.writes == 0 && corrupt.scheduler.status.contains("暂停"),
      "corrupt execution state fails closed")
    let legacy = Fixture()
    legacy.defaults.set(try JSONEncoder().encode(plan), forKey: "autoFullResetPlan")
    legacy.defaults.set(try JSONEncoder().encode(attempt), forKey: "autoFullResetAttempt")
    legacy.defaults.set(true, forKey: "autoFullResetEnabled")
    let migrated = legacy.makeScheduler()
    await migrated.performDueAction()
    check(
      legacy.writes == 0 && legacy.savedRun()?.phase == .awaitingReceipt,
      "legacy ambiguous attempt migrates to GET-only")
    let historical = Fixture()
    historical.defaults.set("old-private-credit", forKey: "autoFullResetStoppedCredit")
    let historicalScheduler = historical.makeScheduler()
    check(
      historicalScheduler.lastSuccess == nil
        && historicalScheduler.lastResult?.contains("未确认") == true,
      "no retroactive success inferred for old stop flag")
    check(
      !historicalScheduler.historyText.contains("old-private-credit"), "migration history redacted")
    let partial = Fixture()
    partial.defaults.set(try JSONEncoder().encode(attempt), forKey: "autoFullResetAttempt")
    partial.start()
    await partial.scheduler.performDueAction()
    check(
      partial.writes == 0 && partial.scheduler.status.contains("暂停"),
      "incomplete legacy state fails closed")

    let manual = Fixture()
    manual.results = [.uncertain("连接中断")]
    manual.start()
    await manual.scheduler.performDueAction()
    manual.scheduler.enabled = false
    let priorReads = manual.reads
    await manual.scheduler.confirmPendingNow()
    check(
      manual.reads == priorReads + 1 && manual.writes == 1,
      "explicit check while disabled is read-only")
    await off.scheduler.confirmPendingNow()
    check(
      off.writes == 0 && off.reads == 0, "manual confirmation cannot start a prepared redemption")

    let secret = "Bearer fake-secret /Users/private-name private@example.test"
    let safe = FullResetError.safeMessage(
      FullResetError.remote(code: -32603, message: "401 " + secret))
    check(
      safe.contains("认证") && safe.contains("-32603"), "safe failure retains category and RPC code")
    check(
      !safe.contains("fake-secret") && !safe.contains("/Users/") && !safe.contains("@"),
      "raw backend text never persisted")
    check(
      !FullResetError.safeMessage(
        NSError(domain: "test", code: 7, userInfo: [NSLocalizedDescriptionKey: secret])
      ).contains("private"), "generic errors do not expose file paths")
    check(!off.scheduler.historyText.contains("fake-secret"), "no secret in history")
    print("PASS: \(checks) deterministic checks; RPC mocked; zero real reset consumptions")
  }
}
