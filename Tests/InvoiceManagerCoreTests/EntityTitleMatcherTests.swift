import XCTest
@testable import InvoiceManagerCore

/// 抬头归集纯值逻辑的单测：规范化、索引、归属、混合判定、待建档聚合。
final class EntityTitleMatcherTests: XCTestCase {

    private func entity(_ name: String, _ code: String?) -> ReimburseEntitySnapshot {
        ReimburseEntitySnapshot(id: UUID(), name: name, taxCode: code)
    }

    private func title(_ code: String?, _ name: String? = nil) -> EntityTitleSnapshot {
        EntityTitleSnapshot(taxCode: code, buyerName: name)
    }

    // MARK: - normalize

    func testNormalize_trimsUppercasesAndDropsEmpty() {
        XCTAssertEqual(EntityTitleMatcher.normalize(" 91xxxxxxx xxxxxxx05 \n"),
                       "91XXXXXXXXXXXXXX05")
        XCTAssertEqual(EntityTitleMatcher.normalize("abc"), "ABC")
        XCTAssertNil(EntityTitleMatcher.normalize(nil))
        XCTAssertNil(EntityTitleMatcher.normalize("   "))
        XCTAssertNil(EntityTitleMatcher.normalize(""))
    }

    // MARK: - index / resolve

    func testResolve_matchesByNormalizedCode() {
        let index = EntityTitleMatcher.index([
            entity("示例科技", "91XXXXXXXXXXXXXX05"),
            entity("示例大学", "12XXXXXXXXXXXXXX06")
        ])
        // 票面小写、带空格也应命中（建档录入与票面写法差异归一）。
        XCTAssertEqual(
            EntityTitleMatcher.resolve(title("91xx xxxx xxxxxxxx05"), in: index)?.name,
            "示例科技"
        )
        XCTAssertNil(EntityTitleMatcher.resolve(title("11111111111111111X"), in: index))
    }

    func testResolve_neverFallsBackToName() {
        // 回归（双主体 bug 修正方向）：名称命中会掩盖税号识别失败与开错抬头，
        // 因此无论票面有无税号、名称是否全等，一律不做名称兜底。
        let index = EntityTitleMatcher.index([
            entity("示例科技有限责任公司", "91XXXXXXXXXXXXXX07")
        ])
        // 无税号 + 名称全等 → 仍进待建档（识别失败应走「补齐空字段」修复）。
        XCTAssertNil(EntityTitleMatcher.resolve(
            title(nil, "示例科技有限责任公司"), in: index
        ))
        // 有税号未命中 + 名称全等 → 仍进待建档（可能开错抬头）。
        XCTAssertNil(EntityTitleMatcher.resolve(
            title("11111111111111111X", "示例科技有限责任公司"), in: index
        ))
    }

    func testIndex_skipsEntityWithoutTaxCode() {
        let index = EntityTitleMatcher.index([
            entity("个人", nil),
            entity("公司A", "CODE1")
        ])
        XCTAssertEqual(index.count, 1)
        XCTAssertNil(EntityTitleMatcher.resolve(title(nil), in: index))
    }

    // MARK: - distinctKeys（混合抬头判定）

    func testDistinctKeys_countsNilAsOneKey() {
        XCTAssertEqual(EntityTitleMatcher.distinctKeys([title("A"), title("a")]).count, 1)
        XCTAssertEqual(EntityTitleMatcher.distinctKeys([title("A"), title(nil)]).count, 2)
        XCTAssertEqual(EntityTitleMatcher.distinctKeys([]).count, 0)
        // 空串与 nil 同为「无税号」键。
        XCTAssertEqual(EntityTitleMatcher.distinctKeys([title("  "), title(nil)]).count, 1)
    }

    // MARK: - unmatchedGroups（待建档聚合）

    func testUnmatchedGroups_aggregatesCountsAndFallsBackNames() {
        let index = EntityTitleMatcher.index([entity("已建档主体", "KNOWN1")])
        let groups = EntityTitleMatcher.unmatchedGroups([
            title("KNOWN1", "已建档主体"),        // 命中，跳过
            title("new1", "苏州某公司"),           // 未命中
            title("NEW1 ", "苏州某公司"),          // 同抬头（规范化后）
            title(nil, "张三"),                    // 无税号单独一组
            title("new2")                          // 未命中、无名称 → 展示名回落税号
        ], index: index)

        XCTAssertEqual(groups.count, 3)
        // 按张数降序：new1 组 2 张在前。
        XCTAssertEqual(groups[0].key, "NEW1")
        XCTAssertEqual(groups[0].count, 2)
        XCTAssertEqual(groups[0].displayName, "苏州某公司")
        XCTAssertEqual(groups[1].count, 1)
        // 无名称抬头展示名回落到规范化税号。
        XCTAssertEqual(groups.first { $0.key == "NEW2" }?.displayName, "NEW2")
        // 无税号组展示名回落到票面名称。
        XCTAssertEqual(groups.first { $0.key == nil }?.displayName, "张三")
    }

    func testUnmatchedGroups_allMatched_returnsEmpty() {
        let index = EntityTitleMatcher.index([entity("A", "CODEA")])
        let groups = EntityTitleMatcher.unmatchedGroups([title("codea"), title(" CODEA ")],
                                                        index: index)
        XCTAssertTrue(groups.isEmpty)
    }
}
