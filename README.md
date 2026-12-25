# InvoiceManager · 发票管理（macOS 原生）

一个 macOS 原生 SwiftUI 应用，用于整理电子发票：导入 PDF、自动识别字段、按报销项目管理、导出 Excel 详单与报销包。全程纯本地，无网络通信。

## 功能

- **导入识别**：导入多个 PDF 电子发票，自动提取关键字段（发票号码、开票日期、金额、购销方、商品分类、统一社会信用代码）
- **监控文件夹**：指定一个文件夹（可递归子目录），启动时自动同步 + 手动一键同步，未入库的 PDF 自动进「未报销」；内容相同（大小+SHA256）或发票号已在库的自动跳过
- **主体归集**：多报销主体场景下，维护「购方抬头」清单（名称 + 税号）；发票按票面购方税号**实时派生**归属到主体（不存储关系，手改税号即时跟随）。未命中的抬头进「待建档」队列，导入时提示、可一键建档
- **直接导出**：主体视图「未报销」档（或发票库）圈选发票 → 「导出报销包」一步完成；导出成功自动生成「已导出」记录（Excel + PDF zip 交财务），取消导出不产生任何库变更。导出前校验抬头一致性与建档状态（软告警，可越过）。记录只有「已导出 → 已报销」两个状态——不存在「未导出」态的记录；记录内容锁定，修正/补报 = 删除记录（票退回未报销）后重新圈选导出
- **发票库优先**：集中导入后，从动态总览、最近导入和未报销视图批量处理发票
- **淘宝对账**：导入淘宝导出的订单 Excel，与发票库自动核对每笔订单的发票是否到位（规则见下），可导出缺票清单
- **导出记录**：一次报销的存档（标题/事由/状态/发票清单），按状态分段查看，支持重新导出与已报销标记
- **数据看板**：环形图分析——按卖方 / 商品分类 / 月份 / 项目 的金额占比
- **结果修正**：识别结果可手动编辑并持久化
- **PDF 预览**：选中发票查看原文（PDFKit）
- **Excel 详单导出**：单个项目导出为 xlsx
- **报销包导出**：单个项目导出为「Excel + 全部 PDF」zip 包
- **搜索**：按标题、事由、发票号、购销方筛选
- **MCP 入口**：智能体（如 ZCode）可读取发票库和原件 PDF 路径、导出报销包、回写报销状态（见下文「MCP 入口」）

## 支持的发票类型

| 类型 | 识别字段 |
|---|---|
| 中国增值税普通发票 | 发票号码、开票日期、价税合计金额、购买方、销售方、商品名 |
| 中国铁路电子客票 | 发票号码、开票日期、票价、购买方、统一社会信用代码 |

识别基于 PDF 文本层 + 正则，无需联网。

## 淘宝对账口径

订单 × 发票的匹配是启发式的，规则（`TaobaoMatcher`）：

1. **金额优先**：发票价税合计 == 订单实付（±0.01），另尝试「实付 − 运费」变体；
2. **日期单向约束**：开票日期不得早于下单日期，不设上界（电子发票可能任意晚开）；
3. **店名次之**：发票销售方是公司全称，与店铺昵称无硬关联，仅用于同金额多候选消歧、以及合开匹配时圈定店铺；
4. **合开**：多笔订单开一张发票，只在同一店铺内做金额子集和，绝不跨店铺。

配对结果（发票号、合开组合）在界面里全部亮出，供人工复核；订单清单持久化为 JSON（`taobao-orders.json`），不进 SwiftData。

## 数据存储

- 结构化数据：SwiftData 本地数据库
- PDF 原件：复制进 App 容器（`Application Support/InvoiceManager/invoices/`），原件丢失不影响已导入数据

## MCP 入口

软件负责理票，智能体负责报销：以 stdio MCP 服务器的形式暴露 5 个工具，命令是 `InvoiceManager mcp`。

| 工具 | 作用 |
|---|---|
| `list_entities` | 报销主体清单（名称、税号、张数、未报销数）和待建档数 |
| `query_invoices` | 查发票：识别字段、报销状态、归属主体、所属记录，以及原件 PDF 的绝对路径 |
| `list_records` | 查报销记录 |
| `record_reimbursement` | 回写报销结果：新建记录（默认记为已提交），或按记录 id 转为已报销；已在记录中的发票一律拒收，防止重复报销 |
| `export_package` | 导出报销包（Excel 详单 + 全部 PDF 的 zip，与界面「导出报销包」同一套代码）：传一组未报销发票新建记录并导出，或按记录 id 重新导出；提醒类问题需 `force=true` 越过，导出失败不留记录 |

在 ZCode 里注册（`~/.zcode/cli/config.json` 的 `mcp.servers` 下）：

```json
"invoicemanager": {
  "command": "/Applications/InvoiceManager.app/Contents/MacOS/InvoiceManager",
  "args": ["mcp"]
}
```

只有实际调用工具时才会连到「发票管理」主进程（没开则后台拉起）；数据库始终只由主进程打开。

## 下载与首次使用

1. 在 GitHub 的 Releases 页面下载最新的 `InvoiceManager.zip`，解压得到 `InvoiceManager.app`。
2. 首次打开：在 Finder 里**右键 → 打开**，在弹窗中再点「打开」（应用未经 Apple 公证，直接双击会被 macOS 拦截；只需这一次）。
3. 导入发票：把 PDF 电子发票拖进窗口，或在设置里指定一个「监控文件夹」让应用自动同步。
4. 在发票库圈选发票，点「导出报销包」即可生成 Excel 详单 + PDF 压缩包。
5. 系统要求：macOS 14.0 及以上。

## 构建 & 运行

### 用 Xcode（推荐）
在 Xcode 中打开 `InvoiceManager.xcodeproj`，▶️ 运行。

### 命令行
```bash
xcodebuild -project InvoiceManager.xcodeproj -scheme InvoiceManager \
           -configuration Debug -destination 'platform=macOS' build
```

## 测试

```bash
swift test          # SPM 核心逻辑单测（字段识别、数据聚合、对账），无需任何发票样本
xcodebuild test -project InvoiceManager.xcodeproj -scheme InvoiceManager \
  -destination 'platform=macOS'  # App 工作流与安全回归测试
```

字段识别测试使用虚构的发票文本片段，不依赖真实 PDF。`TestSamples/` 仅供本地自备样本做手工验证，已在 `.gitignore` 中排除，请勿提交真实发票。

## 目录结构

```
├── Package.swift                     # SPM：核心逻辑（App 工程直接引用 Sources/InvoiceManagerCore，不复制）
├── Sources/InvoiceManagerCore/       # 纯逻辑：PDF 提取 + 正则解析 + 数据聚合
├── Tests/InvoiceManagerCoreTests/    # Core 单元测试
├── InvoiceManager.xcodeproj/         # macOS GUI app 工程
└── InvoiceManager/
    ├── InvoiceManagerApp.swift       # @main，SwiftData 容器
    ├── Models/                       # ReimburseGroup / Invoice / ReimburseEntity（SwiftData）
    ├── Services/                     # 导入、导出（Excel/报销包）、文件存储、监控文件夹
    └── Views/                        # 三栏 UI + 数据看板 + PDF 预览 + 主体管理
```

## 许可证

MIT，见 `LICENSE`。
