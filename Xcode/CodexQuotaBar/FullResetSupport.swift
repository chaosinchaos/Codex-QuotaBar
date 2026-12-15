import AppKit
import Foundation

struct FullResetCredit: Codable, Equatable {
  let id: String
  let expiresAt: Date
}
struct FullResetPlan: Codable, Equatable {
  let accountID: String
  let credit: FullResetCredit
  let fireAt: Date
  static let leadTime: TimeInterval = 7200
  static func make(accountID: String, credit: FullResetCredit, now: Date) -> Self? {
    guard credit.expiresAt > now else { return nil }
    return Self(
      accountID: accountID, credit: credit,
      fireAt: max(now, credit.expiresAt.addingTimeInterval(-leadTime)))
  }
  func retry(now: Date) -> Self? {
    let deadline = credit.expiresAt.addingTimeInterval(-60)
    guard deadline > now else { return nil }
    return Self(
      accountID: accountID, credit: credit, fireAt: min(now.addingTimeInterval(300), deadline))
  }
}
struct FullResetAttempt: Codable, Equatable {
  let accountID: String
  let creditID: String
  let idempotencyKey: String
}
enum FullResetOutcome: String, Codable {
  case reset, alreadyRedeemed, nothingToReset, noCredit, expired, creditUnavailable
  var isSuccess: Bool { self == .reset || self == .alreadyRedeemed }
}

// A changed quota window or a missing credit cannot identify who caused a reset.
struct FullResetObservation: Codable, Equatable {
  let accountID: String
  let creditStatus: String?
  let detailsAvailable: Bool
  let weeklyResetAt: Date?
  let weeklyUsedPercent: Double?
  var creditIsAvailable: Bool { detailsAvailable && creditStatus == "available" }
  var creditIsGone: Bool { detailsAvailable && (creditStatus == nil || creditStatus == "redeemed") }
  func changed(since baseline: Self?) -> Bool {
    guard let baseline, accountID == baseline.accountID else { return false }
    if let a = baseline.weeklyResetAt, let b = weeklyResetAt, abs(b.timeIntervalSince(a)) > 2 {
      return true
    }
    if let a = baseline.weeklyUsedPercent, let b = weeklyUsedPercent, a - b > 1 { return true }
    return baseline.creditIsAvailable && creditIsGone
  }
}

enum FullResetError: LocalizedError {
  case unavailable, unsupported, accountChanged, timedOut, invalidResponse, persistenceFailed
  case rpc(Int, String)
  case processExited(Int32)
  var errorDescription: String? {
    switch self {
    case .unavailable: return "未找到 Codex 客户端"
    case .unsupported: return "客户端不支持指定重置券，请更新 Codex"
    case .accountChanged: return "登录账号已变化，已停止本次兑换"
    case .timedOut: return "Codex 连接超时"
    case .invalidResponse: return "Codex 响应不完整或格式不兼容"
    case .persistenceFailed: return "无法保存执行状态，为避免重复兑换已停止请求"
    case .rpc(let code, let category): return "Codex 服务错误（RPC \(code)，\(category)）"
    case .processExited(let code): return "Codex 子进程退出（\(code)）"
    }
  }
  // Persist controlled categories and numeric codes, never raw backend messages.
  static func remote(code: Int, message: String) -> Self {
    let m = message.lowercased()
    let category: String
    if m.contains("401") || m.contains("unauthorized") || m.contains("unauthenticated") {
      category = "登录认证失败"
    } else if m.contains("403") || m.contains("forbidden") {
      category = "访问被拒绝"
    } else if m.contains("429") || m.contains("rate limit") {
      category = "请求受限"
    } else if m.contains("timeout") || m.contains("timed out") {
      category = "网络超时"
    } else if m.contains("connection") || m.contains("dns") || m.contains("error sending request") {
      category = "网络连接失败"
    } else if m.contains("experimentalapi") {
      category = "客户端能力不兼容"
    } else {
      category = "服务拒绝请求"
    }
    return .rpc(code, category)
  }
  static func safeMessage(_ error: Error) -> String {
    if let e = error as? Self { return e.errorDescription! }
    if error is DecodingError { return "Codex 响应解码失败（字段格式不兼容）" }
    return "本机连接或进程错误（代码 \((error as NSError).code)）"
  }
}
enum FullResetSubmission {
  case reply(FullResetOutcome)
  case notSent(String)  // Definitely before the write; may retry before expiry.
  case uncertain(String)  // May have reached the service; subsequent checks are GET-only.
}
protocol FullResetRPCTransport {
  func readLimits() throws -> CodexResetClient.Limits
  func redeem(_ attempt: FullResetAttempt) throws -> FullResetOutcome
  func close()
}
enum CodexResetClient {
  struct Limits: Decodable {
    let accountId: String?
    let rateLimitResetCredits: Credits?
    let rateLimits: Rate?
    struct Rate: Decodable {
      let primary: Window?
      let secondary: Window?
    }
    struct Window: Decodable {
      let usedPercent: Double
      let resetsAt: Double?
      let windowDurationMins: Int?
    }
  }
  struct Credits: Decodable {
    let availableCount: Int
    let credits: [Credit]?
  }
  struct Credit: Decodable {
    let id: String
    let resetType: String
    let status: String
    let expiresAt: Double?
  }
  struct ConsumeResponse: Decodable { let outcome: FullResetOutcome }
  static func observation(_ limits: Limits, for plan: FullResetPlan) throws -> FullResetObservation
  {
    guard let account = limits.accountId else { throw FullResetError.invalidResponse }
    guard account == plan.accountID else { throw FullResetError.accountChanged }
    let weekly = [limits.rateLimits?.primary, limits.rateLimits?.secondary].compactMap { $0 }.first
    { $0.windowDurationMins == 10080 }
    return FullResetObservation(
      accountID: account,
      creditStatus: limits.rateLimitResetCredits?.credits?.first { $0.id == plan.credit.id }?
        .status,
      detailsAvailable: limits.rateLimitResetCredits?.credits != nil,
      weeklyResetAt: weekly?.resetsAt.map(Date.init(timeIntervalSince1970:)),
      weeklyUsedPercent: weekly?.usedPercent)
  }
  static func observe(_ plan: FullResetPlan) async throws -> FullResetObservation {
    try await Task.detached(priority: .utility) {
      let rpc = try CodexRPC()
      defer { rpc.close() }
      return try observation(try rpc.readLimits(), for: plan)
    }.value
  }
  static func submit(_ plan: FullResetPlan, _ attempt: FullResetAttempt) async
    -> FullResetSubmission
  {
    await Task.detached(priority: .utility) {
      do {
        let rpc = try CodexRPC()
        defer { rpc.close() }
        return submit(plan, attempt, rpc: rpc, now: { .now })
      } catch { return .notSent(FullResetError.safeMessage(error)) }
    }.value
  }
  // No GET after redeem here: the successful reply must reach durable storage first.
  static func submit(
    _ plan: FullResetPlan, _ attempt: FullResetAttempt, rpc: FullResetRPCTransport, now: () -> Date
  ) -> FullResetSubmission {
    do {
      guard attempt.accountID == plan.accountID, attempt.creditID == plan.credit.id else {
        throw FullResetError.accountChanged
      }
      guard !attempt.creditID.isEmpty, !attempt.idempotencyKey.isEmpty else {
        throw FullResetError.invalidResponse
      }
      let limits = try rpc.readLimits()
      let snapshot = try observation(limits, for: plan)
      guard snapshot.detailsAvailable else { throw FullResetError.invalidResponse }
      guard snapshot.creditIsAvailable else { return .reply(.creditUnavailable) }
      guard
        let selected = limits.rateLimitResetCredits?.credits?.first(where: {
          $0.id == plan.credit.id && $0.resetType == "codexRateLimits"
        }),
        let expiry = selected.expiresAt
      else { throw FullResetError.invalidResponse }
      let checkedAt = now()
      guard expiry > checkedAt.timeIntervalSince1970 else { return .reply(.expired) }
      guard expiry - checkedAt.timeIntervalSince1970 <= FullResetPlan.leadTime else {
        throw FullResetError.invalidResponse
      }
    } catch { return .notSent(FullResetError.safeMessage(error)) }
    do { return .reply(try rpc.redeem(attempt)) } catch {
      return .uncertain(FullResetError.safeMessage(error))
    }
  }
  static func readOnlyCheck() async throws -> Int {
    try await Task.detached(priority: .utility) {
      let rpc = try CodexRPC()
      defer { rpc.close() }
      return try rpc.readLimits().rateLimitResetCredits?.availableCount ?? 0
    }.value
  }
}

private final class CodexRPC: FullResetRPCTransport {
  private let process = Process(), input = Pipe(), output = Pipe()
  private var sequence = 0
  private var buffer = Data()
  init() throws {
    let candidates = [
      "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
      "/Applications/Codex.app/Contents/Resources/codex",
      FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/codex")
        .path,
    ]
    guard let binary = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
    else { throw FullResetError.unavailable }
    try Self.validateSchema(binary)
    process.executableURL = URL(fileURLWithPath: binary)
    process.arguments = ["app-server", "--stdio"]
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice  // Never log arbitrary stderr with credentials.
    try process.run()
    do {
      let _: Empty = try call(
        "initialize", params: ["clientInfo": ["name": "quotabar_full_reset", "version": "1.0.8"]])
      try send(["method": "initialized"])
    } catch {
      close()
      throw error
    }
  }
  private struct Empty: Decodable {}
  private static func validateSchema(_ binary: String) throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
      "quotabar-schema-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let child = Process()
    child.executableURL = URL(fileURLWithPath: binary)
    child.arguments = ["app-server", "generate-json-schema", "--out", dir.path]
    child.standardOutput = FileHandle.nullDevice
    child.standardError = FileHandle.nullDevice
    try child.run()
    let timeout = DispatchWorkItem { if child.isRunning { child.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timeout)
    child.waitUntilExit()
    timeout.cancel()
    guard child.terminationStatus == 0,
      let data = try? Data(
        contentsOf: dir.appendingPathComponent("v2/ConsumeAccountRateLimitResetCreditParams.json")),
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let props = json["properties"] as? [String: Any], props["creditId"] != nil
    else { throw FullResetError.unsupported }
  }
  func readLimits() throws -> CodexResetClient.Limits { try call("account/rateLimits/read") }
  func redeem(_ attempt: FullResetAttempt) throws -> FullResetOutcome {
    let reply: CodexResetClient.ConsumeResponse = try call(
      "account/rateLimitResetCredit/consume",
      params: ["creditId": attempt.creditID, "idempotencyKey": attempt.idempotencyKey])
    return reply.outcome
  }
  private func send(_ message: [String: Any]) throws {
    var data = try JSONSerialization.data(withJSONObject: message)
    data.append(10)
    try input.fileHandleForWriting.write(contentsOf: data)
  }
  private func call<T: Decodable>(_ method: String, params: [String: Any]? = nil) throws -> T {
    sequence += 1
    let id = sequence
    var message: [String: Any] = ["id": id, "method": method]
    if let params { message["params"] = params }
    try send(message)
    let timeout = DispatchWorkItem { [process] in if process.isRunning { process.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + 40, execute: timeout)
    defer { timeout.cancel() }
    while true {
      if let end = buffer.firstIndex(of: 10) {
        let line = buffer.prefix(upTo: end)
        buffer.removeSubrange(...end)
        guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
          json["id"] as? Int == id
        else { continue }
        if let error = json["error"] as? [String: Any] {
          throw FullResetError.remote(
            code: error["code"] as? Int ?? 0, message: error["message"] as? String ?? "")
        }
        guard let result = json["result"] else { throw FullResetError.invalidResponse }
        return try JSONDecoder().decode(
          T.self, from: JSONSerialization.data(withJSONObject: result))
      }
      let data = output.fileHandleForReading.availableData
      guard !data.isEmpty else {
        if !process.isRunning { throw FullResetError.processExited(process.terminationStatus) }
        throw FullResetError.timedOut
      }
      buffer.append(data)
    }
  }
  func close() {
    try? input.fileHandleForWriting.close()
    if process.isRunning { process.terminate() }
    try? output.fileHandleForReading.close()
    process.waitUntilExit()
  }
}

enum FullResetPhase: String, Codable { case prepared, awaitingReceipt, receiptConfirmed }
struct FullResetRun: Codable {
  let plan: FullResetPlan
  let attempt: FullResetAttempt
  var phase: FullResetPhase
  var baseline: FullResetObservation?
  var submittedAt: Date?
  var receipt: FullResetOutcome?
  var checks = 0
  var nextActionAt: Date
}
struct FullResetEvent: Codable, Identifiable {
  var id = UUID()
  let date: Date
  let detail: String  // Controlled text: never account IDs, credit IDs, request IDs or tokens.
}

@MainActor
final class FullResetScheduler: ObservableObject {
  @Published var enabled: Bool {
    didSet {
      defaults.set(enabled, forKey: "autoFullResetEnabled")
      if enabled {
        onRefresh?()
        arm()
      } else {
        timer?.invalidate()
        nextExecution = nil
        status = "自动重置：已关闭"
      }
    }
  }
  @Published private(set) var nextExecution: Date?
  @Published private(set) var status = "自动重置：等待额度数据"
  @Published private(set) var lastSuccess: String?
  @Published private(set) var lastResult: String?
  @Published private(set) var history: [FullResetEvent] = []
  var onRefresh: (() -> Void)?
  private let defaults: UserDefaults
  private let observe: (FullResetPlan) async throws -> FullResetObservation
  private let submit: (FullResetPlan, FullResetAttempt) async -> FullResetSubmission
  private let now: () -> Date
  private let scheduleTimers: Bool
  private var plan: FullResetPlan?
  private var run: FullResetRun?
  private var handled: [String]
  private var timer: Timer?
  private var wakeObserver: NSObjectProtocol?, clockObserver: NSObjectProtocol?
  private var isExecuting = false
  private var stateUnreadable = false
  private static let confirmationDelays: [TimeInterval] = [15, 30, 60, 300, 900, 1800]

  init(
    defaults: UserDefaults = .standard, scheduleTimers: Bool = true,
    now: @escaping () -> Date = { .now },
    observe: @escaping (FullResetPlan) async throws -> FullResetObservation = CodexResetClient
      .observe,
    submit: @escaping (FullResetPlan, FullResetAttempt) async -> FullResetSubmission =
      CodexResetClient.submit
  ) {
    self.defaults = defaults
    self.observe = observe
    self.submit = submit
    self.now = now
    self.scheduleTimers = scheduleTimers
    enabled = defaults.bool(forKey: "autoFullResetEnabled")
    handled = defaults.stringArray(forKey: "autoFullResetHandledCredits") ?? []
    lastSuccess = defaults.string(forKey: "autoFullResetLastResult")
    lastResult = defaults.string(forKey: "autoFullResetLastRunResult") ?? lastSuccess
    if let data = defaults.data(forKey: "autoFullResetHistory") {
      history = (try? JSONDecoder().decode([FullResetEvent].self, from: data)) ?? []
    }
    if let data = defaults.data(forKey: "autoFullResetPlan") {
      plan = try? JSONDecoder().decode(FullResetPlan.self, from: data)
    }
    if let data = defaults.data(forKey: "autoFullResetRun") {
      run = try? JSONDecoder().decode(FullResetRun.self, from: data)
      if run == nil {
        stateUnreadable = true
        setResult("执行状态无法读取，自动兑换已暂停；请保留执行记录并检查")
      }
    }
    if run == nil, let plan, let data = defaults.data(forKey: "autoFullResetAttempt"),
      let old = try? JSONDecoder().decode(FullResetAttempt.self, from: data),
      old.accountID == plan.accountID, old.creditID == plan.credit.id
    {
      run = FullResetRun(plan: plan, attempt: old, phase: .awaitingReceipt, nextActionAt: now())
      _ = saveRun()
      record("迁移：旧版请求结果待确认；仅做只读核验，不重新兑换")
    }
    if run == nil, defaults.data(forKey: "autoFullResetAttempt") != nil {
      stateUnreadable = true
      setResult("旧版请求状态不完整，无法确认是否已提交；自动兑换已暂停")
      record("迁移：旧版请求状态不完整，暂停兑换，避免重复消耗")
    }
    if let stopped = defaults.string(forKey: "autoFullResetStoppedCredit"),
      !handled.contains(stopped)
    {
      markHandled(stopped)
      setResult("旧版曾停止重试，但没有成功回执；历史结果及来源未确认")
      record("迁移：旧版历史结果未确认，不根据额度时间推断兑换来源")
    }
    if enabled { arm() } else { status = "自动重置：已关闭" }
    if scheduleTimers {
      wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
      ) { [weak self] _ in
        Task { @MainActor in self?.reconcileAfterWake() }
      }
      clockObserver = NotificationCenter.default.addObserver(
        forName: .NSSystemClockDidChange, object: nil, queue: .main
      ) { [weak self] _ in
        Task { @MainActor in self?.reconcileAfterWake() }
      }
    }
  }
  var historyText: String {
    history.map { "\(Self.timestamp($0.date)) · \($0.detail)" }.joined(separator: "\n")
  }
  var hasPendingConfirmation: Bool {
    guard let run else { return false }
    return run.phase != .prepared
  }
  // This explicit user action is safe even when automatic redemption is switched off.
  func confirmPendingNow() async {
    guard hasPendingConfirmation, !isExecuting, !stateUnreadable else { return }
    isExecuting = true
    timer?.invalidate()
    await confirmReadOnly()
    isExecuting = false
    arm()
    onRefresh?()
  }
  func update(accountID: String, credit: FullResetCredit?, detailsAvailable: Bool) {
    guard !isExecuting else { return }
    if let active = run, active.plan.accountID != accountID {
      finish(
        active.receipt?.isSuccess == true ? "服务端已确认本 App 重置成功；账号变化，停止后续核验" : "账号已变化；此前请求结果无法继续核验")
    }
    if let plan, plan.accountID != accountID {
      self.plan = nil
      persistPlan()
    }
    guard detailsAvailable else { return }
    let fresh = credit.flatMap { FullResetPlan.make(accountID: accountID, credit: $0, now: now()) }
    if fresh?.credit == plan?.credit, fresh?.accountID == plan?.accountID { return }
    plan = fresh
    persistPlan()
    arm()
  }
  private func reconcileAfterWake() {
    guard enabled else { return }
    onRefresh?()
    arm()
  }
  private func arm() {
    timer?.invalidate()
    nextExecution = nil
    guard enabled else {
      status = "自动重置：已关闭"
      return
    }
    guard !stateUnreadable else {
      status = "执行状态无法读取，自动兑换已暂停"
      return
    }
    guard !isExecuting else { return }
    let fireAt: Date
    if let run {
      fireAt = max(run.nextActionAt, now())
      if run.phase == .prepared {
        status = "尚未提交：\(Self.timestamp(fireAt)) 重试"
      } else if run.receipt?.isSuccess == true {
        status = "服务端已确认成功；\(Self.timestamp(fireAt)) 只读刷新"
      } else {
        status = "结果待确认；\(Self.timestamp(fireAt)) 只读核验，不再兑换"
      }
    } else if let plan, !handled.contains(plan.credit.id) {
      fireAt = max(plan.fireAt, now())
      nextExecution = fireAt
      status = "下次自动使用 Full reset：\(Self.timestamp(fireAt))"
    } else {
      status = "自动重置：暂无待执行的 Full reset"
      return
    }
    guard scheduleTimers else { return }
    let timer = Timer(fire: fireAt, interval: 0, repeats: false) { [weak self] _ in
      Task { @MainActor in await self?.performDueAction() }
    }
    self.timer = timer
    RunLoop.main.add(timer, forMode: .common)
  }
  // Timers and deterministic tests share exactly the same entry point.
  func performDueAction() async {
    guard enabled, !isExecuting, !stateUnreadable else { return }
    if run == nil {
      guard let plan, plan.fireAt <= now(), !handled.contains(plan.credit.id) else { return }
      guard plan.credit.expiresAt > now() else {
        markHandled(plan.credit.id)
        setResult("Full reset 已过期，未发送兑换请求")
        record("跳过：券已过期，未发送兑换请求")
        arm()
        onRefresh?()
        return
      }
      run = FullResetRun(
        plan: plan,
        attempt: FullResetAttempt(
          accountID: plan.accountID, creditID: plan.credit.id, idempotencyKey: UUID().uuidString),
        phase: .prepared, nextActionAt: now())
      guard saveRun() else {
        finish(FullResetError.persistenceFailed.errorDescription!)
        arm()
        return
      }
    }
    guard let active = run, active.nextActionAt <= now() else { return }
    isExecuting = true
    timer?.invalidate()
    nextExecution = nil
    if active.phase == .prepared { await prepareAndSubmit() } else { await confirmReadOnly() }
    isExecuting = false
    arm()
    onRefresh?()
  }
  private func prepareAndSubmit() async {
    guard var active = run else { return }
    guard active.plan.credit.expiresAt > now() else {
      finish("Full reset 已过期，未发送兑换请求")
      return
    }
    status = "自动重置：正在校验账号和券状态…"
    do {
      let baseline = try await observe(active.plan)
      guard baseline.accountID == active.plan.accountID else { throw FullResetError.accountChanged }
      guard baseline.detailsAvailable else { throw FullResetError.invalidResponse }
      guard baseline.creditIsAvailable else {
        finish("计划中的券已不可用，未发送请求；来源未确认")
        return
      }
      guard enabled else {
        record("用户已关闭：尚未提交，保留计划")
        return
      }
      guard active.plan.credit.expiresAt > now() else {
        finish("校验时券已过期，未发送请求")
        return
      }
      active.baseline = baseline
      active.submittedAt = now()
      active.phase = .awaitingReceipt
      active.nextActionAt = now().addingTimeInterval(Self.confirmationDelays[0])
      run = active
      // Flush before the write: a crash/restart must never replay an uncertain request.
      guard saveRun() else {
        finish(FullResetError.persistenceFailed.errorDescription!)
        return
      }
    } catch {
      if case FullResetError.accountChanged = error {
        finish(FullResetError.safeMessage(error))
        return
      }
      retryBeforeSubmission(FullResetError.safeMessage(error))
      return
    }
    record("提交：已校验账号、指定券及有效期；请求状态已保存")
    status = "自动重置：正在提交兑换请求…"
    switch await submit(active.plan, active.attempt) {
    case .reply(let outcome) where outcome.isSuccess:
      active.phase = .receiptConfirmed
      active.receipt = outcome
      active.nextActionAt = now()
      run = active
      let saved = saveRun()
      markHandled(active.plan.credit.id)
      let text = "\(Self.timestamp(now())) 本 App 自动重置成功（服务端确认）"
      lastSuccess = text
      defaults.set(text, forKey: "autoFullResetLastResult")
      setResult(text)
      record("服务端确认成功：\(outcome.rawValue)；刷新失败不会改判或重新兑换")
      if !saved { record("警告：成功回执保存异常；本次不会重新兑换") }
      await confirmReadOnly()
    case .reply(.nothingToReset):
      record("服务端返回 nothingToReset：本次未兑换，没有可重置窗口")
      retryBeforeSubmission("没有可重置窗口（nothingToReset）", newLogicalAttempt: true)
    case .reply(let outcome): finish("未完成兑换：服务端返回 \(outcome.rawValue)")
    case .notSent(let reason): retryBeforeSubmission(reason)
    case .uncertain(let reason):
      setResult("本次兑换结果待确认：\(reason)；不重复兑换")
      record("提交结果不明：\(reason)；切换为只读核验")
    }
  }
  private func confirmReadOnly() async {
    guard var active = run else { return }
    let hasReceipt = active.receipt?.isSuccess == true
    active.checks += 1
    status = hasReceipt ? "服务端已确认成功；正在只读刷新…" : "结果待确认；正在只读核验，未发送兑换请求…"
    do {
      let snapshot = try await observe(active.plan)
      guard snapshot.accountID == active.plan.accountID else { throw FullResetError.accountChanged }
      if hasReceipt && snapshot.creditIsGone {
        run = active
        finish("本 App 自动重置成功，额度已刷新（服务端确认）")
        return
      }
      if hasReceipt {
        record("只读刷新：成功回执已收到，券详情尚未同步；保留成功状态")
      } else if snapshot.changed(since: active.baseline) || snapshot.creditIsGone {
        setResult("检测到额度或券状态变化，来源未确认；可能为官方重置或其他客户端操作")
        record("只读核验：检测到额度或券状态变化，不能据此归因于本 App")
      } else {
        record("只读核验：尚无可归属本次请求的成功回执")
      }
    } catch {
      record("只读核验异常：\(FullResetError.safeMessage(error))；不会重新兑换")
      if case FullResetError.accountChanged = error {
        run = active
        finish(hasReceipt ? "服务端已确认成功；账号变化，停止后续核验" : "账号变化，无法继续核验此前结果")
        return
      }
    }
    run = active
    if active.checks >= Self.confirmationDelays.count {
      finish(hasReceipt ? "服务端已确认本 App 重置成功；额度刷新暂未完成" : "本次兑换结果及来源未确认，已停止本次兑换；请在 Codex 中核对")
    } else {
      active.nextActionAt = now().addingTimeInterval(Self.confirmationDelays[active.checks])
      run = active
      _ = saveRun()
    }
  }
  private func retryBeforeSubmission(_ reason: String, newLogicalAttempt: Bool = false) {
    guard var active = run else { return }
    record("未兑换：\(reason)")
    setResult("本次尚未兑换：\(reason)")
    guard let retry = active.plan.retry(now: now()) else {
      finish("到期前停止重试：\(reason)")
      return
    }
    if newLogicalAttempt {
      active = FullResetRun(
        plan: active.plan,
        attempt: FullResetAttempt(
          accountID: active.plan.accountID, creditID: active.plan.credit.id,
          idempotencyKey: UUID().uuidString), phase: .prepared, nextActionAt: retry.fireAt)
    } else {
      active.phase = .prepared
      active.submittedAt = nil
      active.nextActionAt = retry.fireAt
    }
    run = active
    _ = saveRun()
  }
  private func finish(_ message: String) {
    if let active = run { markHandled(active.plan.credit.id) }
    setResult("\(Self.timestamp(now())) · \(message)")
    record(message)
    run = nil
    defaults.removeObject(forKey: "autoFullResetRun")
    defaults.removeObject(forKey: "autoFullResetAttempt")
    defaults.synchronize()
  }
  private func markHandled(_ id: String) {
    if !handled.contains(id) { handled.append(id) }
    handled = Array(handled.suffix(100))
    defaults.set(handled, forKey: "autoFullResetHandledCredits")
  }
  private func saveRun() -> Bool {
    guard let run, let data = try? JSONEncoder().encode(run) else { return false }
    defaults.set(data, forKey: "autoFullResetRun")
    return defaults.synchronize()
  }
  private func persistPlan() {
    defaults.set(try? JSONEncoder().encode(plan), forKey: "autoFullResetPlan")
  }
  private func setResult(_ text: String) {
    lastResult = text
    defaults.set(text, forKey: "autoFullResetLastRunResult")
  }
  private func record(_ detail: String) {
    history.insert(FullResetEvent(date: now(), detail: detail), at: 0)
    history = Array(history.prefix(50))
    defaults.set(try? JSONEncoder().encode(history), forKey: "autoFullResetHistory")
    defaults.synchronize()
  }
  private static func timestamp(_ date: Date) -> String {
    date.formatted(date: .abbreviated, time: .standard)
  }
}
