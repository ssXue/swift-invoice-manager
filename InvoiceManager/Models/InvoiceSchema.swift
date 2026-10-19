import Foundation
import SwiftData

/// Schema 版本管理与迁移。
///
/// 背景：此前 `InvoiceManagerApp` 用默认 `ModelContainer`（无版本化 schema、无迁移计划、
/// store 文件名是全局 `default.store`）。给模型加字段（如 `ReimburseGroup.statusValue`）
/// 时，SwiftData 静默 lightweight migration 偶发失败 → 回退为用空 schema 重建 store，
/// 导致历史数据被清空（8-7 事故，丢失 19 条发票记录）。
///
/// 这里通过 `VersionedSchema` + `SchemaMigrationPlan` 把迁移显式化：
/// - 迁移失败会抛错暴露出来，而不是偷偷清库；
/// - store 落在 app 专属子目录，避免与系统进程（iCloud Mail 等）争用 `default.store`。
///
/// 设计取舍：V2 直接复用现有 `Invoice` / `ReimburseGroup` 两个 `@Model` 类，
/// 避免改动大量 `@Query` / 业务代码。仅 V1（旧 schema 快照）单独声明一份。

// MARK: - V1（历史 schema 快照：ReimburseGroup 还没有 statusValue）

/// 仅供迁移参照的旧版 schema。
/// 对应 7-29 及更早的 store：`ZREIMBURSEGROUP` 表无 `ZSTATUSVALUE` 列。
enum InvoiceSchemaV1: VersionedSchema {
    static var versionIdentifier = Schema.Version(1, 0, 0)
    static var models: [any PersistentModel.Type] { [ReimburseGroupV1.self, InvoiceV1.self] }

    @Model
    final class ReimburseGroupV1 {
        @Attribute(.unique) var id: UUID
        var title: String
        var reason: String
        var date: Date
        var createdAt: Date
        // 注意：V1 没有状态字段
        @Relationship(deleteRule: .cascade, inverse: \InvoiceV1.group)
        var invoices: [InvoiceV1] = []

        init(title: String, reason: String, date: Date = .now, createdAt: Date = .now) {
            self.id = UUID(); self.title = title; self.reason = reason
            self.date = date; self.createdAt = createdAt
        }
    }

    @Model
    final class InvoiceV1 {
        @Attribute(.unique) var id: UUID
        var invoiceNumber: String?
        var invoiceDate: Date?
        var amount: Double?
        var buyerName: String?
        var sellerName: String?
        var itemName: String?
        var buyerCode: String?
        var originalFileName: String
        var storedFileName: String
        var createdAt: Date
        var group: ReimburseGroupV1?

        init(originalFileName: String, storedFileName: String, createdAt: Date = .now) {
            self.id = UUID()
            self.originalFileName = originalFileName
            self.storedFileName = storedFileName
            self.createdAt = createdAt
        }
    }
}

// MARK: - V2（当前 schema：ReimburseGroup 增加 statusValue）

enum InvoiceSchemaV2: VersionedSchema {
    static var versionIdentifier = Schema.Version(2, 0, 0)
    /// 复用现有 `@Model` 类（ReimburseGroup / Invoice），保持业务代码零改动。
    static var models: [any PersistentModel.Type] { [ReimburseGroup.self, Invoice.self] }
}

// MARK: - V3（新增 ReimburseEntity：报销主体清单）

enum InvoiceSchemaV3: VersionedSchema {
    static var versionIdentifier = Schema.Version(3, 0, 0)
    /// 新增 `ReimburseEntity`（派生归属的主体清单）。纯新表、无存量数据、
    /// 与现有两表无关系变更，lightweight stage 即可；模型声明无历史包袱。
    static var models: [any PersistentModel.Type] {
        [ReimburseGroup.self, Invoice.self, ReimburseEntity.self]
    }
}

// MARK: - 迁移计划

/// 当前生效的 schema 版本与迁移路径。
/// 新增字段时：新建下一个版本 + 追加一个 migration stage，不要直接改已有版本。
///
/// 禁忌（10-8 启动崩溃教训）：MigrationStage.custom 要求前后版本的模型不同——
/// 纯数据修正（不动的 schema 只清理存量记录）做成 custom stage 会在
/// NSCustomMigrationStage 初始化时抛 ObjC 异常 "The current model reference
/// and the next model reference cannot be equal"，Swift 的 do/catch 接不住，
/// 应用直接 abort。数据口径修正一律走启动清理幂等兜底
/// （见 InvoiceWorkspaceView.purgePendingGroupsIfNeeded）。
enum InvoiceMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] {
        [InvoiceSchemaV1.self, InvoiceSchemaV2.self, InvoiceSchemaV3.self]
    }

    static var stages: [MigrationStage] {
        [migrateV1toV2, migrateV2toV3]
    }

    /// V1 → V2：为旧分组补上状态字段（默认 pending）。
    /// 用 custom stage 显式赋默认值，避免依赖 lightweight migration 对「无默认值新列」的推断失败。
    static let migrateV1toV2 = MigrationStage.custom(
        fromVersion: InvoiceSchemaV1.self,
        toVersion: InvoiceSchemaV2.self,
        willMigrate: { context in
            // 迁移前：V1 分组无状态概念，无需预处理。
            // 保留 fetch 以便迁移失败时日志可见对象数量。
            let groups = try context.fetch(FetchDescriptor<InvoiceSchemaV1.ReimburseGroupV1>())
            _ = groups
        },
        didMigrate: { context in
            // 迁移后：所有 V2 分组强制设为「未导出」。
            // （对空字符串或无法识别的旧值都覆盖为合法 rawValue，保证状态机一致性。）
            let groups = try context.fetch(FetchDescriptor<ReimburseGroup>())
            let valid = Set(ReimburseStatus.allCases.map { $0.rawValue })
            for g in groups where !valid.contains(g.statusValue) {
                g.statusValue = ReimburseStatus.pending.rawValue
            }
            try context.save()
        }
    )

    /// V2 → V3：新增 ReimburseEntity 表（报销主体清单）。
    /// 纯加表、无存量数据、不动现有表结构，lightweight 迁移即可。
    static let migrateV2toV3 = MigrationStage.lightweight(
        fromVersion: InvoiceSchemaV2.self,
        toVersion: InvoiceSchemaV3.self
    )
}
