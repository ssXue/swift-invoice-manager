import Foundation
import AppKit
import Network
import SwiftData

/// MCP 入口（Model Context Protocol，stdio 传输）。
///
/// 形态与 bowel 一致：ZCode 以 `InvoiceManager mcp` 拉起一个桥接进程；
/// 桥接进程本地应答 initialize / ping / tools/list，只有 tools/call 才经
/// Unix domain socket 连到运行中的 GUI 主进程（没开则后台拉起）。
/// 库始终只由 GUI 进程打开，工具在主线程执行，界面实时反映回写结果。
///
/// 协议为 JSON-RPC 2.0，一行一条消息。桥接进程的 stdout 只走协议，不写别的。
enum MCP {
    static let serverName = "invoicemanager"
    static let latestVersion = "2025-06-18"
    static let knownVersions: Set<String> = ["2024-11-05", "2025-03-26", "2025-06-18"]

    /// socket 与数据同目录。sun_path 上限 104 字节，超长时退到用户临时目录。
    static var socketPath: String {
        let preferred = InvoiceStore.dataDirectory.appendingPathComponent("mcp.sock").path
        return preferred.utf8.count < 104
            ? preferred
            : NSTemporaryDirectory() + "InvoiceManager-\(getuid()).mcp.sock"
    }

    struct Tool {
        let name: String
        let description: String
        let inputSchema: [String: Any]
    }

    /// 工具目录：桥接进程据此本地应答 tools/list，GUI 进程据此执行，只此一处。
    static let tools: [Tool] = [
        Tool(
            name: "list_entities",
            description: "列出报销主体（名称、税号、发票数、未报销数）和待建档发票数。用于核对发票的购方抬头/税号属于哪个主体。",
            inputSchema: ["type": "object", "properties": [:], "additionalProperties": false]
        ),
        Tool(
            name: "query_invoices",
            description: "查询发票库。返回识别字段、报销状态、所属记录、归属主体，以及原件 PDF 的绝对路径 pdfPath（可直接读取或上传）。status：unreimbursed 未报销 / exported 已提交（界面显示「已导出」）/ reimbursed 已报销；缺省返回全部状态。",
            inputSchema: [
                "type": "object",
                "properties": [
                    "invoice_numbers": ["type": "array", "items": ["type": "string"],
                                        "description": "按发票号码精确匹配"],
                    "status": ["type": "string", "enum": ["unreimbursed", "exported", "reimbursed"],
                               "description": "按报销状态筛选；缺省=全部"],
                    "entity_id": ["type": "string", "description": "报销主体 id（list_entities 返回）"],
                    "record_id": ["type": "string", "description": "报销记录 id（list_records 返回）"],
                    "unmatched": ["type": "boolean", "description": "只看购方抬头未建档的发票"],
                    "keyword": ["type": "string", "description": "号码/购销方/商品/原文件名包含匹配"],
                    "limit": ["type": "integer", "description": "最多返回条数，默认 50，上限 200"]
                ],
                "additionalProperties": false
            ]
        ),
        Tool(
            name: "list_records",
            description: "列出报销记录（标题、状态、事由、金额、发票 id），可按 status 筛选。用于找回要转为已报销的记录。",
            inputSchema: [
                "type": "object",
                "properties": [
                    "status": ["type": "string", "enum": ["exported", "reimbursed"],
                               "description": "exported 已提交 / reimbursed 已报销；缺省=全部"],
                    "limit": ["type": "integer", "description": "最多返回条数，默认 100，上限 500"]
                ],
                "additionalProperties": false
            ]
        ),
        Tool(
            name: "record_reimbursement",
            description: "回写报销结果，两种用法：① 新建记录——传 invoice_ids（一组未报销发票）和 title，记为已提交（界面显示「已导出」，发票随即锁定）；② 转已报销——审批通过后传 record_id、approved=true、confirm=true，把已提交的记录推进为已报销（终态，不可撤销）。已在记录中的发票一律拒收，以防重复报销。",
            inputSchema: [
                "type": "object",
                "properties": [
                    "invoice_ids": ["type": "array", "items": ["type": "string"],
                                    "description": "新建记录时必填：要回写的发票 id（query_invoices 返回）"],
                    "title": ["type": "string", "description": "新建记录时的名称，如「新乡出差（10.25去程、10.29返程）」"],
                    "reason": ["type": "string", "description": "报销事由/备注，可写飞书单号"],
                    "record_id": ["type": "string", "description": "转已报销时必填：记录 id（list_records 返回）"],
                    "approved": ["type": "boolean", "description": "true = 记为/转为已报销（需 confirm=true）；缺省 false = 已提交"],
                    "confirm": ["type": "boolean", "description": "approved=true 时必须为 true"]
                ],
                "additionalProperties": false
            ]
        ),
        Tool(
            name: "export_package",
            description: "导出报销包（与界面「导出报销包」同一套代码）：把一组发票的 Excel 详单和全部 PDF 原件打成一个 zip，返回 zipPath。两种用法：① 新建记录——传 invoice_ids（一组未报销发票）、title、output_path，成功后生成一条已提交记录（界面显示「已导出」）并锁定发票；② 重新导出——传已有记录的 record_id 和 output_path，不改变记录状态。提醒类问题（抬头未建档或不一致、金额异常等）会先拒绝并列出，确认后带 force=true；PDF 原件缺失始终拒绝。导出失败不产生任何库变更。",
            inputSchema: [
                "type": "object",
                "properties": [
                    "invoice_ids": ["type": "array", "items": ["type": "string"],
                                    "description": "新建记录时必填：要打包的未报销发票 id（query_invoices 返回）"],
                    "title": ["type": "string", "description": "新建记录时的名称，如「示例公司-2026年12月报销」"],
                    "reason": ["type": "string", "description": "报销事由/备注，可写飞书单号"],
                    "record_id": ["type": "string", "description": "重新导出时必填：记录 id（list_records 返回）"],
                    "output_path": ["type": "string", "description": "zip 存到哪里：已有目录（用建议文件名）或完整文件路径；不会覆盖已有文件"],
                    "force": ["type": "boolean", "description": "true = 越过提醒类问题；缺省 false"]
                ],
                "additionalProperties": false
            ]
        )
    ]

    typealias ToolExecutor = (_ name: String, _ arguments: [String: Any]) async throws -> [String: Any]

    /// 处理一条入站消息，返回应答对象（通知与对端发来的应答不回）。
    /// `execute` 返回 JSON-RPC 应答的主体（result 或 error），这里补上 jsonrpc 与 id。
    static func handle(_ line: String, execute: ToolExecutor) async -> [String: Any]? {
        guard let message = JSON.object(line) else {
            return ["jsonrpc": "2.0", "id": NSNull(),
                    "error": ["code": -32700, "message": "Parse error"]]
        }
        guard let method = message["method"] as? String else { return nil }
        let id: Any = message["id"] ?? NSNull()
        guard message["id"] != nil else { return nil }      // 通知：initialized / cancelled 等
        func respond(_ body: [String: Any]) -> [String: Any] {
            var response = body
            response["jsonrpc"] = "2.0"
            response["id"] = id
            return response
        }

        switch method {
        case "initialize":
            let params = message["params"] as? [String: Any]
            let requested = params?["protocolVersion"] as? String
            let version = requested.flatMap { knownVersions.contains($0) ? $0 : nil } ?? latestVersion
            return respond(["result": [
                "protocolVersion": version,
                "capabilities": ["tools": [:]],
                "serverInfo": [
                    "name": serverName,
                    "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
                ]
            ]])
        case "ping":
            return respond(["result": [:]])
        case "tools/list":
            return respond(["result": ["tools": tools.map {
                ["name": $0.name, "description": $0.description, "inputSchema": $0.inputSchema]
            }]])
        case "tools/call":
            guard let params = message["params"] as? [String: Any],
                  let name = params["name"] as? String,
                  tools.contains(where: { $0.name == name }) else {
                return respond(["error": ["code": -32602, "message": "Unknown tool"]])
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            do {
                return respond(try await execute(name, arguments))
            } catch {
                return respond(["error": ["code": -32000, "message": String(describing: error)]])
            }
        default:
            return respond(["error": ["code": -32601, "message": "Method not found: \(method)"]])
        }
    }
}

// MARK: - JSON

private enum JSON {
    static func object(_ line: String) -> [String: Any]? {
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return object as? [String: Any]
    }

    /// 单行、键有序的 JSON 文本（不含换行，可直接按行封帧）。
    static func text(_ object: Any) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object,
                                                options: [.sortedKeys, .withoutEscapingSlashes]))
            ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - stdio 桥接进程（`InvoiceManager mcp`）

enum MCPBridge {
    /// stdin 关闭（ZCode 结束会话）即退出。
    static func run() -> Never {
        let link = MCPLink()
        let output = Stdout()
        let inflight = DispatchGroup()
        while let line = readLine(strippingNewline: true) {
            let text = line.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            inflight.enter()
            Task {
                if let response = await MCP.handle(text, execute: { try await link.call($0, $1) }) {
                    output.write(response)
                }
                inflight.leave()
            }
        }
        // stdin 已关：等在途请求写完应答再退（管道方式调用时，调用方还要读完 stdout）。
        _ = inflight.wait(timeout: .now() + 150)
        exit(0)
    }
}

private final class Stdout: @unchecked Sendable {
    private let lock = NSLock()

    func write(_ object: [String: Any]) {
        lock.lock()
        defer { lock.unlock() }
        FileHandle.standardOutput.write(Data((JSON.text(object) + "\n").utf8))
    }
}

/// 只执行一次的收尾：连接就绪、失败、超时三条路径只会触发其中第一条。
private final class Once: @unchecked Sendable {
    private var done = false

    func run(_ body: () -> Void) {
        guard !done else { return }
        done = true
        body()
    }
}

/// 与 GUI 主进程的一条连接：按内部整数 id 把 tools/call 转发过去并等应答。
/// 可变状态只在 `queue` 上访问。
private final class MCPLink: @unchecked Sendable {
    private let queue = DispatchQueue(label: "io.github.invoicemanager.mcp.link")
    private var connection: NWConnection?
    private var nextID = 1
    private var pending: [Int: (Result<[String: Any], Error>) -> Void] = [:]
    private var buffer = Data()
    private let connectTimeout: TimeInterval = 2
    private let callTimeout: TimeInterval = 120

    struct Unreachable: LocalizedError {
        let errorDescription: String?
    }

    static let disconnected = Unreachable(errorDescription: "与「发票管理」的连接已断开，请重试")

    func call(_ name: String, _ arguments: [String: Any]) async throws -> [String: Any] {
        try await ensureConnected()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                let id = self.nextID
                self.nextID += 1
                guard self.connection != nil else {
                    continuation.resume(throwing: MCPLink.disconnected)
                    return
                }
                self.pending[id] = { continuation.resume(with: $0) }
                self.send(["jsonrpc": "2.0", "id": id, "method": "tools/call",
                           "params": ["name": name, "arguments": arguments]])
                self.queue.asyncAfter(deadline: .now() + self.callTimeout) {
                    self.settle(id, .failure(MCPLink.Unreachable(errorDescription: "发票管理未在 120 秒内应答")))
                }
            }
        }
    }

    /// 已连接则直接用；连不上就后台拉起 GUI 再等它就绪。
    private func ensureConnected() async throws {
        if queue.sync(execute: { connection != nil }) { return }
        if try await connect() { return }
        launchApp()
        let deadline = Date().addingTimeInterval(40)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 500_000_000)
            if try await connect() { return }
        }
        throw Unreachable(errorDescription:
            "连不上「发票管理」。请确认它已打开；若升级前就开着，需退出后重新打开。")
    }

    private func connect() async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            let conn = NWConnection(to: .unix(path: MCP.socketPath), using: .tcp)
            let once = Once()
            let timeout = DispatchWorkItem { conn.cancel(); once.run { continuation.resume(returning: false) } }
            conn.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    timeout.cancel()
                    self?.adopt(conn)
                    once.run { continuation.resume(returning: true) }
                case .failed, .cancelled:
                    if self?.connection === conn { self?.connection = nil; self?.failAll() }
                    once.run { continuation.resume(returning: false) }
                default:
                    break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + connectTimeout, execute: timeout)
        }
    }

    private func launchApp() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        // -g 不抢前台；-j 隐藏启动（窗口不弹到眼前，点 Dock 图标才出现）。
        process.arguments = ["-g", "-j", "-a", Bundle.main.bundleURL.path]
        try? process.run()
    }

    private func adopt(_ conn: NWConnection) {
        connection?.cancel()      // 并发建连时以最后一条为准（旧连接被取消不会结清在途请求）
        connection = conn
        buffer.removeAll()
        receive(conn)
    }

    private func receive(_ conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data { self.buffer.append(data) }
            while let newline = self.buffer.firstIndex(of: 0x0A) {
                let lineData = self.buffer.subdata(in: self.buffer.startIndex..<newline)
                self.buffer.removeSubrange(self.buffer.startIndex...newline)
                guard let message = JSON.object(String(decoding: lineData, as: UTF8.self)),
                      let id = (message["id"] as? NSNumber)?.intValue else { continue }
                var body: [String: Any] = [:]
                if let result = message["result"] { body["result"] = result }
                if let failure = message["error"] { body["error"] = failure }
                self.settle(id, .success(body))
            }
            if isComplete || error != nil {
                conn.cancel()      // stateUpdateHandler 里清连接、结清在途请求
                return
            }
            self.receive(conn)
        }
    }

    private func send(_ request: [String: Any]) {
        connection?.send(content: Data((JSON.text(request) + "\n").utf8),
                         completion: .contentProcessed { _ in })
    }

    private func settle(_ id: Int, _ result: Result<[String: Any], Error>) {
        pending.removeValue(forKey: id)?(result)
    }

    private func failAll() {
        let failure = Result<[String: Any], Error>.failure(Self.disconnected)
        for id in Array(pending.keys) { settle(id, failure) }
    }
}

// MARK: - GUI 主进程内的监听

final class MCPServer: @unchecked Sendable {
    static let shared = MCPServer()

    private final class Client {
        let connection: NWConnection
        var buffer = Data()
        init(connection: NWConnection) { self.connection = connection }
    }

    private let queue = DispatchQueue(label: "io.github.invoicemanager.mcp.server")
    private var listener: NWListener?
    private var clients: [ObjectIdentifier: Client] = [:]
    private var container: ModelContainer?

    private init() {}

    /// GUI 启动后调用。监听失败只记日志，不影响界面。
    func start(container: ModelContainer) {
        self.container = container
        queue.async { [self] in listen() }
    }

    private func listen() {
        // 本 App 开了 NSSupportsSuddenTermination：退出走突然终止，willTerminate 与 atexit
        // 都不执行，socket 文件只能留到下次启动来清（清掉残留后重新 bind，以最后启动的实例为准）。
        try? FileManager.default.removeItem(atPath: MCP.socketPath)
        let path = MCP.socketPath
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.unix(path: path)
        do {
            let listener = try NWListener(using: parameters)
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready: chmod(path, 0o600)       // 仅本用户可连
                case .failed(let error):
                    NSLog("[MCP] 监听失败：\(error)")
                    self?.listener = nil
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { return }
                let client = Client(connection: connection)
                self.clients[ObjectIdentifier(client)] = client
                connection.start(queue: self.queue)
                self.receive(client)
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            NSLog("[MCP] 无法创建监听：\(error)")
        }
    }

    private func receive(_ client: Client) {
        client.connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self, weak client] data, _, isComplete, error in
            guard let self, let client else { return }
            if let data { client.buffer.append(data) }
            while let newline = client.buffer.firstIndex(of: 0x0A) {
                let lineData = client.buffer.subdata(in: client.buffer.startIndex..<newline)
                client.buffer.removeSubrange(client.buffer.startIndex...newline)
                let line = String(decoding: lineData, as: UTF8.self).trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty else { continue }
                Task {
                    if let response = await MCP.handle(line, execute: { await self.execute($0, $1) }) {
                        client.connection.send(content: Data((JSON.text(response) + "\n").utf8),
                                                completion: .contentProcessed { _ in })
                    }
                }
            }
            if isComplete || error != nil {
                client.connection.cancel()
                self.clients[ObjectIdentifier(client)] = nil
                return
            }
            self.receive(client)
        }
    }

    /// 工具在主线程执行：与界面共用主上下文，回写即刻反映到界面。
    @MainActor
    private func execute(_ name: String, _ arguments: [String: Any]) -> [String: Any] {
        guard let context = container?.mainContext else {
            return ["error": ["code": -32000, "message": "数据库尚未就绪"]]
        }
        do {
            let payload = try MCPServices.perform(name, arguments, context: context)
            return ["result": ["content": [["type": "text", "text": JSON.text(payload)]],
                                "isError": false]]
        } catch {
            let message = (error as? MCPServices.Failure)?.message ?? error.localizedDescription
            return ["result": ["content": [["type": "text", "text": message]], "isError": true]]
        }
    }
}

// MARK: - 工具实现（主线程）

@MainActor
private enum MCPServices {
    struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    static func perform(_ name: String, _ arguments: [String: Any], context: ModelContext) throws -> Any {
        switch name {
        case "list_entities": return try listEntities(context: context)
        case "query_invoices": return try queryInvoices(arguments, context: context)
        case "list_records": return try listRecords(arguments, context: context)
        case "record_reimbursement": return try recordReimbursement(arguments, context: context)
        case "export_package": return try exportPackage(arguments, context: context)
        default: throw Failure("未知工具：\(name)")
        }
    }

    // MARK: 读

    private static func listEntities(context: ModelContext) throws -> [String: Any] {
        let entities = try context.fetch(FetchDescriptor<ReimburseEntity>())
            .sorted { $0.createdAt < $1.createdAt }
        let invoices = try context.fetch(FetchDescriptor<Invoice>())
        let index = EntityTitleMatcher.index(entities.map(\.snapshot))
        var coverage: [UUID: Int] = [:]
        var unreimbursed: [UUID: Int] = [:]
        var unmatched = 0
        for invoice in invoices {
            guard let entity = EntityTitleMatcher.resolve(invoice.titleSnapshot, in: index) else {
                unmatched += 1
                continue
            }
            coverage[entity.id, default: 0] += 1
            if invoice.group == nil { unreimbursed[entity.id, default: 0] += 1 }
        }
        return [
            "invoiceCount": invoices.count,
            "unmatchedInvoiceCount": unmatched,
            "entities": entities.map { entity in
                ["id": entity.id.uuidString,
                 "name": entity.name,
                 "taxCode": entity.taxCode ?? "",
                 "invoiceCount": coverage[entity.id] ?? 0,
                 "unreimbursedCount": unreimbursed[entity.id] ?? 0]
            }
        ]
    }

    private static func queryInvoices(_ arguments: [String: Any], context: ModelContext) throws -> [String: Any] {
        let index = try entityIndex(context)
        var invoices = try context.fetch(FetchDescriptor<Invoice>())
            .sorted { $0.createdAt > $1.createdAt }

        if let numbers = arguments["invoice_numbers"] as? [String], !numbers.isEmpty {
            let wanted = Set(numbers.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            invoices = invoices.filter { invoice in
                invoice.invoiceNumber.map {
                    wanted.contains($0.trimmingCharacters(in: .whitespacesAndNewlines))
                } ?? false
            }
        }
        if let status = arguments["status"] as? String, !status.isEmpty {
            invoices = invoices.filter { statusCode(of: $0) == status }
        }
        if let id = uuid(arguments["entity_id"]) {
            invoices = invoices.filter { EntityTitleMatcher.resolve($0.titleSnapshot, in: index)?.id == id }
        }
        if let id = uuid(arguments["record_id"]) {
            invoices = invoices.filter { $0.group?.id == id }
        }
        if arguments["unmatched"] as? Bool == true {
            invoices = invoices.filter { EntityTitleMatcher.resolve($0.titleSnapshot, in: index) == nil }
        }
        if let keyword = (arguments["keyword"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !keyword.isEmpty {
            invoices = invoices.filter { invoice in
                [invoice.invoiceNumber ?? "", invoice.sellerName ?? "", invoice.itemName ?? "",
                 invoice.buyerName ?? "", invoice.originalFileName]
                    .contains { $0.localizedCaseInsensitiveContains(keyword) }
            }
        }

        let matched = invoices.count
        let limit = min(max(int(arguments, name: "limit", default: 50), 1), 200)
        return [
            "matched": matched,
            "returned": min(matched, limit),
            "truncated": matched > limit,
            "invoices": invoices.prefix(limit).map { invoiceJSON($0, index: index) }
        ]
    }

    private static func listRecords(_ arguments: [String: Any], context: ModelContext) throws -> [String: Any] {
        var records = try context.fetch(FetchDescriptor<ReimburseGroup>())
            .sorted { $0.createdAt > $1.createdAt }
        if let status = arguments["status"] as? String, !status.isEmpty {
            records = records.filter { $0.status.rawValue == status }
        }
        let limit = min(max(int(arguments, name: "limit", default: 100), 1), 500)
        return [
            "matched": records.count,
            "returned": min(records.count, limit),
            "records": records.prefix(limit).map { recordJSON($0) }
        ]
    }

    // MARK: 写

    /// 回写报销结果，两种用法：
    /// - `invoice_ids` + `title`：把一组未报销发票记成一条新记录（approved 时直接记为已报销）；
    /// - `record_id` + approved：把一条「已提交」记录推进为「已报销」。
    /// 守卫：
    /// - 已在记录中的发票一律拒收（一张票进不了第二条记录）；
    /// - 已报销为终态，必须显式 confirm；
    /// - 界面有未关闭的面板 / 未完成的导出时拒绝，避免把界面未落库的半成品一并存掉。
    private static func recordReimbursement(_ arguments: [String: Any], context: ModelContext) throws -> [String: Any] {
        let approved = arguments["approved"] as? Bool ?? false
        let confirm = arguments["confirm"] as? Bool ?? false
        if approved, !confirm { throw Failure("记为已报销后不可撤销，需同时传 confirm=true") }

        if let recordID = uuid(arguments["record_id"]) {
            guard approved else {
                throw Failure("按 record_id 回写只能用于把记录转为已报销（approved=true、confirm=true）")
            }
            guard let record = try context.fetch(FetchDescriptor<ReimburseGroup>())
                .first(where: { $0.id == recordID }) else {
                throw Failure("找不到这条报销记录，请重新 list_records")
            }
            guard record.status == .exported else {
                throw Failure("记录「\(record.title)」已是\(record.status.displayName)，不能变更")
            }
            try ensureIdle(context: context)
            record.status = .reimbursed
            try context.save()
            return recordJSON(record)
        }

        guard let idStrings = arguments["invoice_ids"] as? [String], !idStrings.isEmpty else {
            throw Failure("缺少 invoice_ids（新建记录）或 record_id（转为已报销）")
        }
        let ids = Set(idStrings.compactMap { UUID(uuidString: $0) })
        guard ids.count == idStrings.count else { throw Failure("invoice_ids 里有无法识别的 id") }
        let invoices = try context.fetch(FetchDescriptor<Invoice>()).filter { ids.contains($0.id) }
        guard invoices.count == ids.count else {
            throw Failure("有 \(ids.count - invoices.count) 张发票不在发票库里，请重新 query_invoices")
        }
        if let record = invoices.first(where: { $0.group != nil })?.group {
            let recorded = invoices.filter { $0.group != nil }
            throw Failure("以下发票已在记录「\(record.title)」（\(record.status.displayName)）中，不能重复报销：\(numbers(recorded))")
        }

        let title = (arguments["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !title.isEmpty else {
            throw Failure("新建报销记录需要 title（如「新乡出差（10.25去程、10.29返程）」）")
        }
        try ensureIdle(context: context)
        try context.save()      // 先存现场，保证 rollback 只撤本次变更

        let reason = (arguments["reason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let record = ReimburseGroup(title: title, reason: reason, date: .now)
        context.insert(record)
        // 记录在内存里成形、保存前才置状态：「未导出」态不落库。
        guard Invoice.reassign(invoices, to: record) else {
            context.delete(record)
            throw Failure("所选发票无法归入报销记录")
        }
        record.status = approved ? .reimbursed : .exported
        do {
            try context.save()
        } catch {
            context.rollback()
            throw Failure("保存失败，未写入任何记录：\(error.localizedDescription)")
        }
        return recordJSON(record)
    }

    /// 导出报销包，两种用法：
    /// - `invoice_ids` + `title`：把一组未报销发票打成一个报销包，并生成一条新记录；
    /// - `record_id`：把已有记录原样再导出一次，状态不变。
    /// 校验口径与界面一致（见 `ExportValidator`）：阻断问题一律拒绝，提醒类问题要人确认后才能越过。
    /// 守卫：新记录在导出成功后才落库，导出失败不留下任何记录；不覆盖已有文件。
    private static func exportPackage(_ arguments: [String: Any], context: ModelContext) throws -> [String: Any] {
        let entities = try context.fetch(FetchDescriptor<ReimburseEntity>()).map(\.snapshot)
        let destination = try exportDestination(arguments["output_path"])

        if let recordID = uuid(arguments["record_id"]) {
            guard let record = try context.fetch(FetchDescriptor<ReimburseGroup>())
                .first(where: { $0.id == recordID }) else {
                throw Failure("找不到这条报销记录，请重新 list_records")
            }
            guard !record.invoices.isEmpty else {
                throw Failure("记录「\(record.title)」下没有发票，无法导出")
            }
            let report = ExportValidator.validate(group: record, entities: entities)
            try checkBeforeExport(report, arguments)
            let url = try destination.url(suggestedName: ReimbursementPackageExporter.suggestedFilename(record))
            try ensureIdle(context: context)
            try ReimbursementPackageExporter.export(group: record, to: url)
            let previousStatus = record.status
            record.markExported()
            do {
                try context.save()
            } catch {
                record.status = previousStatus
                throw Failure("报销包已导出到 \(url.path)，但记录状态未能保存：\(error.localizedDescription)")
            }
            return exportJSON(record, to: url, report)
        }

        guard let idStrings = arguments["invoice_ids"] as? [String], !idStrings.isEmpty else {
            throw Failure("缺少 invoice_ids（新建记录并导出）或 record_id（重新导出）")
        }
        let ids = Set(idStrings.compactMap { UUID(uuidString: $0) })
        guard ids.count == idStrings.count else { throw Failure("invoice_ids 里有无法识别的 id") }
        let invoices = try context.fetch(FetchDescriptor<Invoice>()).filter { ids.contains($0.id) }
        guard invoices.count == ids.count else {
            throw Failure("有 \(ids.count - invoices.count) 张发票不在发票库里，请重新 query_invoices")
        }
        if let record = invoices.first(where: { $0.group != nil })?.group {
            let recorded = invoices.filter { $0.group != nil }
            throw Failure("以下发票已在记录「\(record.title)」（\(record.status.displayName)）中，不能重复导出，要再导一次请传 record_id：\(numbers(recorded))")
        }

        let title = (arguments["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !title.isEmpty else {
            throw Failure("新建报销记录需要 title（如「示例公司-2026年12月报销」）")
        }
        let report = ExportValidator.validate(invoices: invoices, entities: entities)
        try checkBeforeExport(report, arguments)

        try ensureIdle(context: context)
        try context.save()      // 先存现场，保证 rollback 只撤本次变更

        let reason = (arguments["reason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let record = ReimburseGroup(title: title, reason: reason, date: .now)
        context.insert(record)
        let url: URL
        do {
            guard Invoice.reassign(invoices, to: record) else {
                throw Failure("所选发票无法归入报销记录")
            }
            url = try destination.url(suggestedName: ReimbursementPackageExporter.suggestedFilename(record))
            try ReimbursementPackageExporter.export(group: record, to: url)
        } catch {
            context.rollback()
            throw Failure("导出失败，未生成记录，所选发票已退回：\(error.localizedDescription)")
        }
        // 导出成功才落库：记录生而「已导出」，「未导出」态不落库。
        record.markExported()
        do {
            try context.save()
        } catch {
            context.rollback()
            throw Failure("报销包已导出到 \(url.path)，但记录未能保存，所选发票已退回：\(error.localizedDescription)")
        }
        return exportJSON(record, to: url, report)
    }

    /// 导出前的就绪校验：阻断问题一律拒绝；提醒类问题缺省也拒绝，由人确认后带 force=true 越过。
    private static func checkBeforeExport(_ report: ExportValidator.Report, _ arguments: [String: Any]) throws {
        if report.hasBlockingIssues {
            throw Failure("以下问题必须先处理，无法导出：\n\n"
                + ExportValidator.Report(issues: report.blockingIssues).message)
        }
        let reminders = report.issues.filter { !$0.isBlocking }
        if !reminders.isEmpty, arguments["force"] as? Bool != true {
            throw Failure("导出前请先确认以下问题，确认无误后带 force=true 重试：\n\n"
                + ExportValidator.Report(issues: reminders).message)
        }
    }

    /// `output_path` 的两种写法：已有目录（文件名用建议名），或完整文件路径（父目录须已存在）。
    private struct ExportDestination {
        let directory: URL
        let fileName: String?

        /// 补全 .zip 后缀；拒绝覆盖已有文件（界面上这一步由保存面板确认）。
        func url(suggestedName: String) throws -> URL {
            var url = directory.appendingPathComponent(fileName ?? suggestedName)
            if url.pathExtension.lowercased() != "zip" {
                url.appendPathExtension("zip")
            }
            guard !FileManager.default.fileExists(atPath: url.path) else {
                throw Failure("文件已存在，换一个文件名：\(url.path)")
            }
            return url
        }
    }

    private static func exportDestination(_ value: Any?) throws -> ExportDestination {
        guard let raw = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            throw Failure("缺少 output_path：请指定报销包 zip 的保存目录或完整路径")
        }
        let path = (raw as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
            return ExportDestination(directory: URL(fileURLWithPath: path, isDirectory: true), fileName: nil)
        }
        let url = URL(fileURLWithPath: path)
        let parent = url.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: parent.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw Failure("output_path 的目录不存在：\(parent.path)")
        }
        return ExportDestination(directory: parent, fileName: url.lastPathComponent)
    }

    /// 界面有进行中的操作时拒绝写：模态/挂起的 sheet，或内存里尚未完成的「未导出」记录。
    private static func ensureIdle(context: ModelContext) throws {
        let panelUp = NSApp.modalWindow != nil
            || NSApp.windows.contains { $0.isSheet && $0.isVisible }
        let exporting = try context.fetch(FetchDescriptor<ReimburseGroup>()).contains { $0.status == .pending }
        guard !panelUp, !exporting else {
            throw Failure("发票管理里有未完成的操作（面板未关闭或导出未结束），请先处理后再回写")
        }
    }

    // MARK: JSON 造型

    private static func statusCode(of invoice: Invoice) -> String {
        switch invoice.group?.status {
        case .exported: return "exported"
        case .reimbursed: return "reimbursed"
        default: return "unreimbursed"
        }
    }

    private static func invoiceJSON(_ invoice: Invoice, index: [String: ReimburseEntitySnapshot]) -> [String: Any] {
        let entity = EntityTitleMatcher.resolve(invoice.titleSnapshot, in: index)
        return [
            "id": invoice.id.uuidString,
            "invoiceNumber": nullable(invoice.invoiceNumber),
            "invoiceDate": nullable(invoice.invoiceDate.map(day)),
            "amount": nullable(invoice.amount.map { String(format: "%.2f", $0) }),
            "buyerName": nullable(invoice.buyerName),
            "buyerCode": nullable(invoice.buyerCode),
            "sellerName": nullable(invoice.sellerName),
            "itemName": nullable(invoice.itemName),
            "status": statusCode(of: invoice),
            "entity": entity.map { ["id": $0.id.uuidString, "name": $0.name] } ?? NSNull(),
            "record": invoice.group.map {
                ["id": $0.id.uuidString, "title": $0.title, "status": $0.status.rawValue]
            } ?? NSNull(),
            "originalFileName": invoice.originalFileName,
            "pdfPath": InvoiceFileStore.url(forStoredName: invoice.storedFileName).path
        ]
    }

    private static func recordJSON(_ record: ReimburseGroup) -> [String: Any] {
        [
            "id": record.id.uuidString,
            "title": record.title,
            "reason": record.reason,
            "status": record.status.rawValue,
            "date": day(record.date),
            "invoiceCount": record.invoices.count,
            "totalAmount": String(format: "%.2f", record.totalAmount)
        ]
    }

    /// 导出结果：记录信息 + zip 路径。仍存在的提醒如实带回，便于智能体转告用户。
    private static func exportJSON(_ record: ReimburseGroup, to url: URL, _ report: ExportValidator.Report) -> [String: Any] {
        var payload = recordJSON(record)
        payload["zipPath"] = url.path
        payload["warnings"] = ExportValidator.Report(issues: report.issues.filter { !$0.isBlocking }).message
        return payload
    }

    private static func numbers(_ invoices: [Invoice]) -> String {
        invoices.map { $0.invoiceNumber ?? $0.originalFileName }.joined(separator: "、")
    }

    private static func entityIndex(_ context: ModelContext) throws -> [String: ReimburseEntitySnapshot] {
        EntityTitleMatcher.index(try context.fetch(FetchDescriptor<ReimburseEntity>()).map(\.snapshot))
    }

    private static func uuid(_ value: Any?) -> UUID? {
        (value as? String).flatMap(UUID.init(uuidString:))
    }

    private static func int(_ arguments: [String: Any], name: String, default fallback: Int) -> Int {
        (arguments[name] as? NSNumber)?.intValue ?? fallback
    }

    private static func nullable<T>(_ value: T?) -> Any {
        value.map { $0 } ?? NSNull()
    }

    private static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}
