import Foundation

/// 左栏选中项的统一类型：工作区入口（发票库/看板/淘宝对账）、报销主体或某个报销批次。
/// 主体是第一层工作对象（票面税号自动归集），批次是一次报销的存档记录。
enum SidebarSelection: Hashable {
    case library
    case dashboard
    case taobao
    case entity(UUID)
    case group(UUID)
}
