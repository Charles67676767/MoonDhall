# 功能与验证对应表

验证基线为 Dhall 固定提交 `56b0997a4800bfc815ea221529a6bb2bfd6723dc`，工具链为 `moonc 1.0.0-rc3+59b6157b9`。以下命令在仓库根目录执行。输入大小、递归深度和计算步数上限见 [兼容性说明](compatibility.md)。

| 功能 | 实现入口 | 验证依据 |
| --- | --- | --- |
| 解析、类型检查、求值、规范化 | `lexer.mbt`、`parser.mbt`、`typecheck.mbt`、`evaluate.mbt` | 固定快照的 parser、type-inference、normalization、alpha-normalization 用例；四后端库测试 |
| JSON 与错误诊断 | `to_json`、`json_expr`、`diagnostic`、CLI | 类型错误、语法错误、源码位置、大整数与 Unicode 回归；配置示例对照预期 JSON |
| Bytes、Date/Time/TimeZone、toMap、with、记录补全 | `temporal.mbt`、`records.mbt` 及语言核心 | 官方用例；组合配置对照显式预期值，并检查规范化和 CBOR 往返后的 JSON 与哈希 |
| 本地、环境变量、HTTP(S) 及各导入模式 | `imports.mbt`、`scripts/moondhall.mjs` | 官方导入路由；真实 CLI 的 Code、Text、Bytes、Location、相对路径、HTTPS 证书与环境变量测试 |
| 请求头、跨域、回退、哈希与缓存 | 同上 | 同源请求头继承、跨域允许与拒绝、跨域不继承敏感头、缺失回退、解析/类型/编码错误拒绝回退、内容更新及删除、语义缓存离线命中和完整性校验 |
| CBOR、未解析导入表示、语义哈希 | `binary.mbt`、`import_binary.mbt`、`hash.mbt` | 固定 parser 预期 CBOR、binary-decode、semantic-hash 用例；格式化和解码输出的重新解析比较 |
| 应用启动与多环境配置复用 | 公共库、CLI、`examples/services`、`examples/imports`、`examples/deploy`、`examples/polymorphic` | 可运行示例与 CLI 预期输出检查 |
| 浏览器 Wasm 嵌入 | `examples/browser` | 实际 Wasm 构建产物在 JS 宿主加载，检查类型、JSON 精度、Unicode、错误诊断；网页提供同一加载模块 |
| 四后端与发布 | GitHub Actions、Mooncakes | 检查、构建、测试、示例和审计；实际打包后的许可证与声明检查 |

## 测试层次

- `moon test --target all --deny-warn`：每个后端 45 组库测试。Double 往返覆盖边界值及固定种子生成的 256 个位模式。
- `python scripts/check_cli.py`：109 项真实 CLI 检查。每次调用启动独立进程；HTTPS 使用临时证书及显式信任，并另测不受信任证书被拒绝。
- `python scripts/conformance.py --audit --http-fixtures --report .local/upstream-audit.json`：1,525 项固定官方用例，包含通过本机 HTTP 和 HTTPS 复现的导入服务路由。
- `python scripts/check_roundtrip.py`：读取固定官方成功目录中的 2,010 份 A/B 源码，逐份比较“解析后编码”和“格式化后重新解析编码”、“CBOR 解码成文本后重新解析编码”，共 4,020 项附加往返检查。未解析导入仍以语法表示参与检查。
- `python scripts/check_distribution.py`：检查实际生成的发布 ZIP，确认完整版权声明、许可证原文及网页链接均保留。

官方预期结果用于验证语言语义。附加往返检查用于验证各接口组合后保持值和语法结构；它们是从同一固定语料派生的检查，不计入官方用例数量。所有检查均由 CI 执行，失败会使 CI 失败，审计报告作为运行产物保存。

## 0.1.7 的修正

- CI 安装并核对 RC3 的具体版本。发布包保留该版本标准库的完整 NOTICE。
- 对本地与 HTTPS 的超限导入报告错误，避免误用 `?` 的备用配置。HTTP 204 的空正文按模式处理，Text 与 Bytes 得到空值，Code 报解析错误。404 和离线缺失仍可回退。
- 逐一验证开发、测试、生产配置的 JSON 文件内容，并验证参数类型错误时不会生成文件。

## 0.1.6 的修正

- 格式化 `let`、断言和作为参数的 `List` 类型时保留必要括号，确保格式化及 CBOR 解码输出可重新解析。
- 已成功读取但不是有效 UTF-8 的 Code/Text 导入报告错误，不执行缺失导入回退。相同原始数据通过 Bytes 模式仍可读取。
- 缺少 CLI 引擎构建产物时明确提示构建命令。

类型的文本显示可能增加括号，类型和表达式的含义保持一致。完整兼容以固定快照为目标；有限测试结果与文档中的资源上限共同说明当前验证范围。
