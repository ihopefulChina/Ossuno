# ossuno-mcp — 让 AI 直接操作你的阿里云 OSS

`ossuno-mcp` 是 Ossuno 项目提供、可独立使用的 MCP（Model Context Protocol）服务器。配置到 Codex、Claude Desktop、Claude Code、Cursor 等支持 MCP 的 AI 客户端后，AI 就能用自然语言完成常见的 OSS 操作：

- 「看看我有哪些 Bucket」
- 「把这个截图上传到 ossuno-assets 的 2026/08 文件夹」
- 「给最新的发布包生成一个 24 小时有效的下载链接」
- 「预览删除 demo-assets 桶里的 old/cover.jpg 和 old/banner.webp，我核对后再删」

服务器通过 stdio 与 AI 客户端通信（由客户端按需拉起，无需保持运行），OSS 凭证保存在 macOS 钥匙串中，与 Ossuno App 的账号相互独立。

## 工具

| 工具 | 说明 |
| --- | --- |
| `list_buckets` | 列出账号下所有 Bucket（名称、地域、创建时间） |
| `list_objects` | 浏览 Bucket 内的对象和子文件夹；返回截断标记与 `next_continuation_token`，下一页用 `continuation_token` 原样续查 |
| `upload_file` | 上传允许目录内的普通文件；大于 8 MiB 走分片上传。默认拒绝覆盖，只有用户明确确认后才传 `overwrite=true` |
| `download_file` | 下载到允许目录；拒绝符号链接逃逸，本地已有同名文件时不覆盖 |
| `presign_url` | 为私有 Bucket 的对象生成带签名的临时下载链接（默认 1 小时） |
| `delete_object` | 预览或确认删除一张图片，显式传入 `bucket` 和 `key` |
| `delete_objects` | 预览或确认删除同桶 1 至 20 张图片，显式传入 `bucket` 和 `keys`，逐项返回结果 |

## 删除 OSS 图片

从 ossuno-mcp 1.0.6 起可用。若客户端只列出 5 个工具，请检查实际启动命令和版本。删除需要 HTTPS Endpoint 和可显示确认弹窗的本机 Mac 会话。

1. **先预览。** 调用 `delete_object` 时传入 `{"bucket":"demo-assets","key":"old/cover.jpg"}`。批量调用 `delete_objects` 时传入 `{"bucket":"demo-assets","keys":["old/cover.jpg","old/banner.webp"]}`。只读取版本状态和图片元数据，任何一项检查失败都不会签发令牌。
2. **核对清单。** 检查 Bucket、每个 Key、大小、修改时间和是否永久删除。对部分看起来相同但编码不同的文件名，预览和确认弹窗会额外显示路径编码 `encoded_key`。执行时仍应提交原始 Key。一次性 `confirmation_token` 只在原会话内有效，5 分钟过期。令牌绑定账号、工具、Bucket、Key 及顺序。更换目标、过期或取消后请重新预览。
3. **确认执行。** 用户同意后，在同一工具中原样提交目标，附上 `confirm=true` 和预览返回的 `confirmation_token`。若预览显示 `permanent=true`，必须先获得用户对永久删除的明确授权，并额外传入 `allow_permanent=true`。用户本人核对 Mac 弹窗里的清单编号、桶名和路径后再点确认。默认按钮为取消，45 秒未确认或无法弹窗都不执行。
4. **检查结果。** 执行前先复核整批图片，之后逐张核对元数据和版本状态再删除。批量操作不会自动回滚，遇错即停。`items` 中的 `deleted` 表示已收到预期回执，`failed` 表示检查或请求失败，`unknown` 表示结果不确定，`skipped` 表示未执行。收到 `unknown` 时先核查 OSS 实际状态，禁止自动重试。

### 删除边界

- 列表原样保留 Key，删除时拒绝含换行符、不可见控制字符或默认可忽略 Unicode 字符的名称。禁止目录、前缀、通配符、URL 和重复项。不要删除特殊字符后再提交，这可能指向另一张图片。服务端要求常用图片扩展名与 HEAD 返回的 Content-Type 一致，例如 JPEG、PNG、WebP、GIF、SVG、AVIF、HEIC。不会下载图片验证文件内容。
- 版本控制开启时只创建删除标记，返回 `delete_marker_version_id`，不指定历史版本。未开启时永久删除。暂停或状态不明确时直接拒绝。若配置了同步删除，其他 Bucket 的副本也可能受影响。参见[阿里云 DeleteObject](https://help.aliyun.com/zh/oss/developer-reference/deleteobject)。
- 需要 `oss:GetBucketVersioning`、`oss:GetObject` 和 `oss:DeleteObject`，无需授予 `oss:DeleteObjectVersion`。建议将删除权限限定在需要清理的路径。
- 客户端发出取消通知或关闭输入后，服务会停止尚未发出的删除操作，包括 JSON-RPC 批量请求中的删除。取消无法撤回已发往 OSS 的请求。如有中断，请先核实每张图片的状态。
- 同一 MCP 会话会阻止同名上传与删除同时执行。OSS 的最终检查和删除是两次独立请求，其他客户端仍可能在其间改写同一 Key。请在删除期间暂停对目标的其他写入。

## 提示词

除了工具，服务器还内置 2 个提示词（Agent 说明），可在客户端的 Prompts 面板一键使用：

| 提示词 | 说明 |
| --- | --- |
| `ossuno-oss-expert` | 把 Agent 定位为阿里云 OSS 操作专家，附安全使用规则（先浏览再操作、删除需确认、私有桶自动给临时链接等） |
| `oss-batch-upload` | 批量上传工作流：确认目录 → 展示清单 → 逐个上传保留目录结构 → 汇总报告 |

服务器握手时还会下发 `instructions`（Agent 使用说明），Claude Desktop 等客户端会直接展示并用于约束 AI 行为。

## 安装

[`ossuno-mcp`](https://www.npmjs.com/package/ossuno-mcp) 已发布到 npm。需要 macOS 13 或更高版本与 Node.js 18 或更高版本；`npx` 会按 Mac 架构下载 arm64 或 x64 预编译二进制。

桌面应用与 MCP 单独更新。若客户端固定了 npx 版本，请将启动参数中的包名改为 `ossuno-mcp@1.0.6`。若客户端使用全局安装的命令，请执行 `npm install -g ossuno-mcp@1.0.6`。重启客户端后应列出 7 个工具。

### 第一步：配置凭证

```bash
npx ossuno-mcp auth
```

按提示填写地域、AccessKey ID / Secret（STS Token 可选）。凭证保存在当前用户的钥匙串，不会写入磁盘明文文件。支持多账号档案：

| 命令 | 作用 |
| --- | --- |
| `npx ossuno-mcp auth` | 交互式添加/更新配置档案 |
| `npx ossuno-mcp auth --list` | 列出所有配置档案（`●` 标记活动档案） |
| `npx ossuno-mcp auth --use <名称>` | 切换活动配置档案 |
| `npx ossuno-mcp auth --remove <名称>` | 删除配置档案 |
| `npx ossuno-mcp auth --test` | 验证当前凭证（调用 ListBuckets） |

前置条件：macOS 13 或更高版本与 Node ≥ 18（`node -v` 检查；没有的话 `brew install node`）。

### 第二步：一键接入 AI 客户端

```bash
npx ossuno-mcp install
```

自动检测本机已安装的客户端（Claude Desktop、Claude Code、Cursor、Trae、Windsurf、Codex）并写入配置，重启客户端即可使用。支持：

```bash
npx ossuno-mcp install --client codex   # 只注册指定客户端（可重复传）
npx ossuno-mcp install --all            # 注册全部支持的客户端
npx ossuno-mcp install --dry-run        # 只预览将要写入的内容
npx ossuno-mcp uninstall                # 移除注册
```

通过 npx 运行时，写入客户端的是 `npx -y ossuno-mcp` 命令形式，不依赖缓存里的临时路径，重装、升级都不会失效。JSON 配置采用合并写入并保留 `.bak` 备份，不影响其他 MCP 服务器。

### 替代方案

- **全局安装**：`npm install -g ossuno-mcp` 后直接用 `ossuno-mcp auth` / `ossuno-mcp install`，客户端配置里写的是 PATH 上的 `ossuno-mcp`。
- **从源码构建**（开发者 / 无 Node 环境）：克隆仓库后 `cd Tools/ossuno-mcp && swift build -c release`，用 `.build/release/ossuno-mcp` 绝对路径运行。在 Terminal.app 中执行（IDE 内置终端可能有沙箱限制）。

## 手动配置（可选）

不想用一键安装时，可手动编辑各客户端配置。所有客户端使用相同的服务条目（npx 形式最省心）：

```json
{
  "mcpServers": {
    "ossuno": {
      "command": "npx",
      "args": ["-y", "ossuno-mcp"]
    }
  }
}
```

| 客户端 | 配置位置 | 说明 |
| --- | --- | --- |
| Claude Desktop | `~/Library/Application Support/Claude/claude_desktop_config.json` | `mcpServers` 键，重启 App |
| Claude Code | `claude mcp add --scope user ossuno -- /absolute/path/to/ossuno-mcp` | 命令行注册 |
| Cursor | `~/.cursor/mcp.json` | `mcpServers` 键 |
| Trae | 设置 → MCP，或 `~/Library/Application Support/Trae/User/settings/mcp.json` | `mcpServers` 键 |
| Windsurf | `~/.windsurf/mcp.json` | `mcpServers` 键 |
| Codex | `~/.codex/config.toml` | TOML 格式：`[mcp_servers.ossuno]` + `command = "…"` |
| VS Code (Copilot) | 工作区 `.vscode/mcp.json` | 注意顶层键是 `servers` |
| Cline | `~/Library/Application Support/Code/User/globalStorage/saoudrizwan.claude-dev/settings/cline_mcp_settings.json` | `mcpServers` 键 |
| Qoder | `~/.qoder/mcp.json` | `mcpServers` 键 |

## 默认 Bucket（可选）

日常主要用某一个 Bucket 时，可通过环境变量 `OSSUNO_MCP_DEFAULT_BUCKET` 设置默认值。设置后：

- 浏览对象、上传、下载和签名可省略 `bucket`。删除图片始终要求显式指定 `bucket`。
- 默认桶名会直接写进工具描述和服务器说明，任何 AI 客户端一连上就能看到，无需额外解释。

配置方式：在客户端的 MCP 服务条目里加 `env` 字段（各客户端通用）：

```json
{
  "mcpServers": {
    "ossuno": {
      "command": "npx",
      "args": ["-y", "ossuno-mcp"],
      "env": {
        "OSSUNO_MCP_DEFAULT_BUCKET": "prod"
      }
    }
  }
}
```

从 ossuno-mcp 1.0.5 起，安装和卸载支持 Codex 配置中的点分键与内联表。更新已有配置时会保留其他服务器的参数，包括使用 CRLF 换行并带注释的多行数组。

Codex 的 TOML 格式写法：

```toml
[mcp_servers.ossuno]
command = "npx"
args = ["-y", "ossuno-mcp"]

[mcp_servers.ossuno.env]
OSSUNO_MCP_DEFAULT_BUCKET = "prod"
```

Claude Code 命令行注册时用：

```bash
claude mcp add --scope user ossuno --env OSSUNO_MCP_DEFAULT_BUCKET=prod -- npx -y ossuno-mcp
```

修改后重启客户端生效。AI 仍可显式传 `bucket` 操作其他桶，两者不冲突。

## 本地文件访问范围

`upload_file` 和 `download_file` 不接受任意磁盘路径。默认只允许当前用户的桌面、文稿、下载目录和系统临时目录；路径必须是绝对路径，上传源必须是普通文件，且不能通过符号链接跳出允许范围。

需要访问项目目录时，在 MCP 服务的 `env` 中设置 `OSSUNO_MCP_ALLOWED_ROOTS`。可用冒号分隔多个绝对路径，或传 JSON 字符串数组：

```json
{
  "mcpServers": {
    "ossuno": {
      "command": "npx",
      "args": ["-y", "ossuno-mcp"],
      "env": {
        "OSSUNO_MCP_ALLOWED_ROOTS": "/Users/me/projects:/Users/me/Downloads"
      }
    }
  }
}
```

不要把 `/` 配成允许目录。修改环境变量后需要重启 AI 客户端。

## 安全说明

- AccessKey Secret 保存在 macOS 钥匙串中。AI 客户端收到的预签名链接包含 AccessKey ID、签名和使用 STS 时的临时令牌。持有链接的人可以在有效期内下载文件，请勿公开分享。
- 建议使用权限最小化的 RAM 子账号，只授予需要的 Bucket 和动作。
- `ossuno-mcp` 的凭证与 Ossuno App 的账号完全独立，移除凭证档案不会删除 OSS 文件。通过任一客户端删除云端图片，其他客户端也会看到变化。
- 上传默认先调用 GetBucketVersioning，再检查远端对象并发送禁止覆盖请求头。版本状态查询失败，或 Bucket 处于 Enabled / Suspended 状态时会安全拒绝；只有用户明确确认替换后才允许传 `overwrite=true`。
- 本地文件工具只能访问允许目录，并拒绝符号链接逃逸。
- AI 只能执行上面 7 个工具覆盖的操作，无法删除历史版本、创建 Bucket 或修改权限策略。
- 大文件（GB 级）建议仍用 Ossuno App，分片上传与断点续传更完整。

默认安全上传至少需要 `oss:PutObject`、`oss:GetBucketVersioning`，以及用于 HEAD 存在性检查的 `oss:GetObject`。缺少任一读取权限都会 fail-closed；不要让 Agent 自动改用 `overwrite=true` 绕过检查。Ossuno App 的对象复制与版本恢复还会使用 `oss:GetObjectAcl`、`oss:GetObjectVersion` 等动作，但它与 `ossuno-mcp` 使用相互独立的账号和 RAM 策略。

## 故障排查

| 现象 | 处理 |
| --- | --- |
| AI 提示「找不到配置档案」 | 先运行 `ossuno-mcp auth` 完成配置 |
| AI 提示连接失败 | 检查客户端配置里的二进制路径是否为绝对路径、文件是否有执行权限 |
| 上传报签名错误 | 运行 `ossuno-mcp auth --test` 验证凭证与地域是否匹配 |
| 想换账号 | `ossuno-mcp auth --use <名称>` 切换活动档案后重启 AI 客户端 |
| 重新编译后 AI 调用时弹钥匙串授权窗 | 二进制重新构建后签名发生变化，属正常现象，点一次「始终允许」即可 |
| 下载报「本地已存在同名文件」 | 这是不覆盖保护。让 AI 换一个保存路径，或先手动删除该文件 |
| 提示「拒绝访问允许目录之外的路径」 | 把目标放到桌面/文稿/下载目录，或配置 `OSSUNO_MCP_ALLOWED_ROOTS` 后重启客户端 |
| 上传提示无法确认版本状态或远端是否存在 | 当前 RAM 权限缺少 `oss:GetBucketVersioning` 或用于 HEAD 的 `oss:GetObject`；默认会安全拒绝。补齐最小读取权限，或仅在用户明确确认覆盖后使用 `overwrite=true` |

更多问题请到 [GitHub Issues](https://github.com/ihopefulChina/Ossuno/issues) 反馈。

## 维护者：发布 npm 包

npm 包是 Swift 服务器的薄启动器（位于 `Tools/ossuno-mcp/npm/`），平台二进制通过 optionalDependencies 按架构自动安装。发布流程：

```bash
cd Tools/ossuno-mcp
./npm/publish.sh <version>    # 例如 1.0.0
```

脚本会：构建 arm64 与 x86_64 双架构 release 二进制 → 同步三个包的版本号 → 依次发布 `ossuno-mcp-darwin-arm64`、`ossuno-mcp-darwin-x64`、`ossuno-mcp`。前置条件：`npm login` 已完成、Xcode 命令行工具可用。发布完成时，把 `npm/` 下 package.json 的版本变更提交进仓库。
