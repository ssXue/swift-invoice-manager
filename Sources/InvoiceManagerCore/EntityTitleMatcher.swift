import Foundation

/// 抬头归集的纯值逻辑：发票票面的购方抬头 → 报销主体。
/// 派生归属模型：发票不存储主体关系，归属由「票面税号 ↔ 主体清单」实时匹配得出。
/// 不依赖 SwiftData（快照结构解耦），Core / Services 双副本保持一致，便于单测。

/// 一张发票的购方抬头快照。
public struct EntityTitleSnapshot: Equatable {
    public let taxCode: String?
    public let buyerName: String?

    public init(taxCode: String?, buyerName: String?) {
        self.taxCode = taxCode
        self.buyerName = buyerName
    }
}

/// 一个已建档报销主体的匹配快照。
public struct ReimburseEntitySnapshot: Equatable {
    public let id: UUID
    public let name: String
    public let taxCode: String?

    public init(id: UUID, name: String, taxCode: String?) {
        self.id = id
        self.name = name
        self.taxCode = taxCode
    }
}

/// 未建档抬头的一个聚合分组（待建档队列的一行）。
public struct UnmatchedTitleGroup: Identifiable, Equatable {
    /// 规范化税号；票面无税号为 nil，单独成组。
    public let key: String?
    /// 该组首个非空购方名称（展示用，可能为 nil）。
    public let buyerName: String?
    /// 该抬头下的发票张数。
    public let count: Int

    public var id: String { key ?? "（无税号）" }

    /// 队列展示名：优先票面购方名称，回落到税号，再回落到占位文案。
    public var displayName: String {
        if let name = buyerName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty {
            return name
        }
        if let key { return key }
        return "无购方信息"
    }

    public init(key: String?, buyerName: String?, count: Int) {
        self.key = key
        self.buyerName = buyerName
        self.count = count
    }
}

public enum EntityTitleMatcher {

    /// 税号规范化：去全部空白 + 大写。nil / 空白 → nil。
    /// （统一社会信用代码含字母，票面与建档录入的大小写、空格差异都归一到同一写法。）
    public static func normalize(_ taxCode: String?) -> String? {
        guard let code = taxCode?.components(separatedBy: .whitespacesAndNewlines)
            .joined().uppercased() else { return nil }
        return code.isEmpty ? nil : code
    }

    /// trim 后非空名称；空 → nil。建档 UI 的同名查重用。
    public static func trimmedName(_ name: String?) -> String? {
        guard let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// 主体索引：规范化税号 → 主体。同码多条时后者覆盖（税号查重在建档 UI 层拦截）。
    /// 无税号的主体（个人）不进索引、不参与自动匹配。
    public static func index(_ entities: [ReimburseEntitySnapshot]) -> [String: ReimburseEntitySnapshot] {
        var map: [String: ReimburseEntitySnapshot] = [:]
        for entity in entities {
            if let key = normalize(entity.taxCode) {
                map[key] = entity
            }
        }
        return map
    }

    /// 单张发票的归属判定：无税号或未命中 → nil（未归属，进待建档队列）。
    /// 刻意不做名称兜底：名称命中会掩盖税号识别失败与开错抬头两类问题，
    /// 两者都应留在待建档由人工处理（识别失败走「补齐空字段」修复）。
    public static func resolve(_ title: EntityTitleSnapshot,
                               in index: [String: ReimburseEntitySnapshot]) -> ReimburseEntitySnapshot? {
        guard let key = normalize(title.taxCode) else { return nil }
        return index[key]
    }

    /// 一批抬头里出现的不同抬头键集合（无税号计作一个键）。
    /// 键数 ≥ 2 即混合抬头 —— 导出告警的判定依据。
    public static func distinctKeys(_ titles: [EntityTitleSnapshot]) -> Set<String?> {
        Set(titles.map { normalize($0.taxCode) })
    }

    /// 未建档抬头聚合：命中的跳过，其余按规范化税号（无税号单独一组）聚合计数。
    /// 按张数降序、同数按名称排序，供待建档队列展示。
    public static func unmatchedGroups(_ titles: [EntityTitleSnapshot],
                                       index: [String: ReimburseEntitySnapshot]) -> [UnmatchedTitleGroup] {
        var counts: [String?: Int] = [:]
        var names: [String?: String] = [:]
        for title in titles where resolve(title, in: index) == nil {
            let key = normalize(title.taxCode)
            counts[key, default: 0] += 1
            let trimmed = title.buyerName?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let trimmed, !trimmed.isEmpty, names[key] == nil {
                names[key] = trimmed
            }
        }
        return counts
            .map { UnmatchedTitleGroup(key: $0.key, buyerName: names[$0.key], count: $0.value) }
            .sorted {
                if $0.count != $1.count { return $0.count > $1.count }
                return $0.displayName < $1.displayName
            }
    }
}
