# MoonDhall

用 MoonBit 实现的 Dhall 配置语言：在生成 JSON 前检查类型，用函数和类型参数复用配置，用导入拆分文件，并用语义哈希固定依赖。

当前版本为 **0.1.8**。语言核心、类型检查、规范化、CBOR 和 SHA-256 均由 MoonBit 实现；文件和 HTTP 命令行由 Node.js 适配器提供。已通过固定 Dhall 规范快照的全部 1,525 项官方审计用例。准确范围见 [兼容性说明](docs/compatibility.md)。

```dhall
let Port = Natural
let service = \(name : Text) -> \(port : Port) ->
  { host = "127.0.0.1", name = name, port = port }
in { api = service "api" 8080, admin = service "admin" 9090 }
```

## 安装与运行

需要 MoonBit 工具链（`moonc >= 1.0.0-rc3`）和 Node.js 20 或以上。CI 固定使用 `moonc 1.0.0-rc3+59b6157b9`，库只依赖 MoonBit 标准库。native 后端另需 C 工具链。

Linux / macOS 可安装与 CI 一致的工具链后核对版本：

```sh
curl -fsSL https://cli.moonbitlang.com/install/unix.sh | bash -s -- '1.0.0-rc3+59b6157b9'
export PATH="$HOME/.moon/bin:$PATH"
moon version --all
```

```sh
git clone https://github.com/Charles67676767/MoonDhall.git
cd MoonDhall
moon build --target js --deny-warn

node scripts/moondhall.mjs json examples/services/config.dhall
node scripts/moondhall.mjs json examples/imports/main.dhall -o config.json
node scripts/moondhall.mjs check examples/polymorphic/config.dhall
node scripts/moondhall.mjs normalize --expression 'let T = Natural in \(x : T) -> x + 0'
node scripts/moondhall.mjs hash --expression '{ port = 8080 }'
```

`json`、`check`、`normalize`、`format`、`hash`、`encode`、`decode` 接受文件、`-`（标准输入）或 `--expression`。`-o FILE` 指定输出。文本使用 UTF-8；`encode` 写原始 CBOR，`decode` 读原始 CBOR。错误写入标准错误并以非零状态退出，语法和类型错误包含文件、行列及源码片段。

```sh
node scripts/moondhall.mjs encode examples/services/config.dhall -o config.dhallb
node scripts/moondhall.mjs decode config.dhallb
node scripts/moondhall.mjs --help
```

`format` 保留源文件的导入，重新输出语法；求值命令先解析依赖。`hash` 输出 64 位十六进制摘要，在导入后写成 `sha256:<摘要>`。HTTP(S) 支持相对链式导入、语义完整性校验和磁盘语义缓存。未固定哈希的远程导入每次运行重新请求；旧版按 URL 保存的原始响应文件会被忽略。只有匹配声明 SHA-256 的规范化 CBOR 可以跨进程复用。默认缓存目录为 XDG 缓存目录下的 `dhall`（通常为 `~/.cache/dhall`）；`--cache-dir DIR` 指定语义缓存目录，`--offline` 禁止网络访问，`--no-cache` 禁用缓存读写。离线时未命中语义缓存的导入视为不可用，可触发 `?` 回退。CLI 支持行内及按来源配置的请求头、同源重定向和跨域检查。

便携的单表达式入口也保留：

```sh
moon run cmd/main -- json 'let port = 8080 in { port = port }'
moon run cmd/main -- check '[1, 2, 3]'
moon run examples/services
```

## 能力与示例

- Bool、任意精度 Natural / Integer、Double、Text、列表、记录、Optional 和联合类型。
- 一等类型、类型别名、Type / Kind / Sort、依赖函数与类型参数，支持遮蔽变量及 `x@1`。
- 文本插值、多行文本、字段投影、点分字段、记录偏好／递归合并、列表拼接。
- 常用 Natural、Integer、Double、Text、List 内建函数，包括 fold / build。
- 支持 Bytes、日期时间类型、记录补全、with 更新、toMap 和类型投影。
- Alpha / beta 规范化、等价性判断、断言、核心 CBOR 编解码和语义 SHA-256。
- 本地、环境变量及 HTTP(S) 导入；导入链、循环检测、缺失回退、哈希校验与缓存。

| 使用场景 | 示例 | 运行 |
| --- | --- | --- |
| 复用多服务配置，检查端口和字段类型 | [services](examples/services/config.dhall) | `node scripts/moondhall.mjs json examples/services/config.dhall` |
| 跨文件共享默认值，选择环境并导入文本 | [imports](examples/imports/main.dhall) | `node scripts/moondhall.mjs json examples/imports/main.dhall` |
| 带类型参数的配置复用，再做折叠和索引 | [polymorphic](examples/polymorphic/config.dhall) | `node scripts/moondhall.mjs json examples/polymorphic/config.dhall` |
| 为开发、测试、生产环境生成独立配置 | [deploy](examples/deploy/service.dhall) | `node scripts/moondhall.mjs json examples/deploy/prod.dhall` |

imports 和 polymorphic 附有预期 JSON，集成测试逐项核对。deploy 的三个入口复用同一个带类型的函数。下面的命令在当前目录生成三份配置文件。

```sh
for env in dev test prod; do
  node scripts/moondhall.mjs json "examples/deploy/$env.dhall" -o "$env.json" || exit 1
done
```

生产环境的预期输出为 `{"debug":false,"environment":"prod","host":"prod.example.org","replicas":4}`。如果副本数被误写为文本，类型检查会失败，CLI 不会写入输出文件。

浏览器编辑器可通过 [WebAssembly 示例](examples/browser/index.html) 嵌入核心库。构建后从仓库根目录启动静态服务器：

```sh
moon build --target wasm-gc --release --deny-warn
python -m http.server 8000 --bind 127.0.0.1
```

用支持 Wasm GC 和 JS String Builtins 的浏览器访问 [配置预览](http://127.0.0.1:8000/examples/browser/)。[加载模块](examples/browser/embed.mjs)提供 `loadPreview()`；初始化后，传入 Dhall 文本即可获得类型与 JSON 文本，或定位到源码的错误。示例处理不依赖外部导入的表达式；需要导入时由宿主应用提供 I/O。CI 直接加载构建产物，检查类型、精确数字、Unicode 和错误诊断。

## 作为库使用

在已有的 MoonBit 项目中安装库：

```sh
moon add Charles67676767/MoonDhall@0.1.8
```

在项目根目录下新建 `cmd/readme` 目录，将以下内容保存为 `cmd/readme/moon.pkg`。

```text
import {
  "Charles67676767/MoonDhall" @dhall,
}

pkgtype(kind: "executable")
```

将以下完整程序保存为 `cmd/readme/main.mbt`。四次调用依次打印配置 JSON、语义哈希、推导出的函数类型和规范化结果。

```mbt
///|
fn main raise {
  let json = @dhall.to_json("let Port = Natural in { port = 8080 : Port }")
  let inferred = @dhall.check("\\(a : Type) -> \\(x : a) -> x")
  let normal_form = @dhall.normalize("let x = 1 in x + 2")
  let digest = @dhall.semantic_hash("{ port = 8080 }")

  println(json)
  println(digest)
  println(inferred.display())
  println(@dhall.format_expr(normal_form))
}
```

在项目根目录运行以下命令。

```sh
moon run cmd/readme --deny-warn
```

预期输出为以下四行。

```text
{"port":8080}
ac6dcbedfd98d28cba5fc86a70c2dffe0c3eb04e7992d4ae28514b0c858c7c9e
(forall (_ : Type) -> (_ -> _@1))
3
```

| API | 行为 |
| --- | --- |
| `parse` / `format` / `format_expr` | 语法树与 Dhall 文本 |
| `type_of` / `check` / `Type.display` | 类型检查与显示 |
| `normalize` / `normalize_expr` / `equivalent` | 检查闭合表达式后规范化或比较 |
| `to_json` / `json_expr` | 检查并输出 JSON，整数保留十进制精度 |
| `resolve(source, origin, sources)` | 使用宿主提供的 ImportSource 解析依赖，缺少资源时返回 MissingImport 请求 |
| `encode` / `encode_expr` / `decode` | 支持范围内的 Dhall CBOR |
| `semantic_hash` / `sha256` | 语义哈希与字节摘要 |
| `diagnostic` | Unicode 行列、源码和错误信息 |

库本身不访问网络或文件系统。宿主负责规范化资源位置、读取资源和 HTTP 策略，参见 [架构](docs/architecture.md)。低层 `alpha_normalize`、`beta_normalize` 面向规范测试和开放项处理，后者不负责类型检查。

## 测试与标准对照

完整测试还需 Python 3.10+、Git 和 OpenSSL（支持 `req -addext`）。先执行下方的构建命令，再运行集成测试。浏览器示例另需按上文构建 release 产物，并用 Node.js 24 执行 `node scripts/check_browser.mjs`。

```sh
moon check --target all --deny-warn
moon build --target all --deny-warn
moon test --target all --deny-warn
python scripts/check_cli.py
python scripts/conformance.py
python scripts/check_roundtrip.py
python scripts/check_distribution.py
moon info
moon fmt --check
```

四个后端为 JS、native、wasm、wasm-gc。官方规范固定到 [56b0997](https://github.com/dhall-lang/dhall-lang/tree/56b0997a4800bfc815ea221529a6bb2bfd6723dc)。一致性脚本首次运行会下载该版本，需要 git 和网络。默认检查 [冻结回归清单](tests/conformance-profile.json)；完整审计使用：

```sh
python scripts/conformance.py --audit --http-fixtures --report .local/upstream-audit.json
```

审计记录每个用例的结果。规范化用例对照上游预期正常形式，导入用例则按上游说明比较两边的 beta 规范化结果。导入审计实现了上游测试文档列出的服务路由。指定 --http-fixtures 时，审计通过本地 HTTP 和 HTTPS 发送请求，需要 OpenSSL 生成临时测试证书。CLI 集成测试另外验证 Node.js 适配层。[审计快照](docs/upstream-audit.json) 记录完整范围，回归清单的通过率不代表完整标准兼容。

GitHub Actions 覆盖检查、构建、四后端测试、示例、CLI、固定回归清单和完整审计，实际状态见 [Actions](https://github.com/Charles67676767/MoonDhall/actions)。

严格核验的功能对应关系与附加往返检查见 [验收验证说明](docs/verification.md)。

## 来源与许可证

Apache-2.0，Copyright 2026 Charles67676767。按 Dhall 规范独立实现，未调用其他 Dhall 解释器。来源、版本及许可证见 [SOURCES.md](SOURCES.md)。MoonDhall 与上游 Dhall 项目无隶属关系。

发布生成的 JS、Wasm 或原生程序时，请同时分发仓库中的完整 `LICENSE`、`NOTICE` 和 `licenses/` 目录，后者保留 MoonBit 标准库及其第三方来源的版权与许可声明。浏览器示例提供两份文件的访问链接。
