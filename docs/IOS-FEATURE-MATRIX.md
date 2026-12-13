# iOS 功能与运行边界

## 当前移植方案

固定上游版本见项目根目录 `UPSTREAM_SHA`。iOS App 将 Magpie 原版 Go 服务编译为静态核心随 App 在前台运行；原版嵌入式 Web UI 通过本机 HTTP 服务提供。SwiftUI 使用简洁系统背景、轻边框和三标签导航；插件入口为原生工作表，WKWebView 复用原版页面。手机端导航保留上游页面与操作并优化触控尺寸；iPad 保留原版侧栏。远程连接模式打开用户自己的 Magpie Web UI，不向远程页面注入原生权限桥。

本地模式运行的是原版 Web 服务和 API，不是 mock。只有 GitHub Actions 中的 iOS 设备构建、安装和端到端检查通过后，才把该部分标记为已验收。

## 功能映射

| Magpie 功能域 | iOS 本地实例 | 远程 Magpie 实例 |
|---|---|---|
| Providers、API Key、自定义端点、模型目录 | 复用上游页面和 Go 后端 | 完整使用远端功能 |
| 订阅账号、余额、用量、模型级能力 | 复用上游支持的流程；依赖 iOS 可用的授权方式 | 由远端 Magpie 及主机上已有的 CLI/账号提供 |
| OpenAI Chat/Responses、Anthropic、Gemini、Ollama 等网关 | 默认仅监听 127.0.0.1；用户可选一个当前可用的私有 IPv4 地址和端口启用局域网代理。跨设备请求须使用 Magpie 自行生成的网关 API 密钥；不使用 Web 管理密钥。仅前台保证可用 | 远端服务器持续提供 |
| 模型路由、Fallback、Routing Groups、Usage | 复用原版服务 | 完整使用远端功能 |
| Library、MCP、Skills、Rules、Memory、Artifacts、备份与同步 | 使用上游 Web/API；受本机沙盒路径及运行时限制 | 由远端主机提供完整上下文 |
| Agent 配置、历史会话、终端恢复 | 仅能访问 App 自身容器或用户通过 Files 明确选择/导入的文件；不能读取其他 iOS App 私有数据 | 可访问远端主机上 Magpie 被授权访问的 Agent 配置和会话 |
| CLI、TUI、托盘、系统登录启动、外部进程 | 不适用或需 iOS 原生替代 | 保留在远端主机 |
| Magpie 插件 | 本机内置 Go 插件继续使用原版管理 API；可通过原生 Files 导入受限单文件 gateway middleware，由原版 moejs runtime 执行。原生 iOS API 拒绝 Bun 依赖的安装、更新和自动更新；OpenCode/pi、异步钩子、插件工具和页面服务需远程执行 | 兼容服务器运行上游支持的插件宿主及 Bun；插件管理、登录与执行均发生在远程主机，客户端不会把远程执行透明转接成本机 |
| 长时间后台代理、预热、定时整理 | iOS 可能挂起 App；本地服务不保证锁屏或退出后持续运行 | 远端主机可持续运行 |

## 安全与分发

- 本机网关 API 密钥仅由 Magpie 的网关密钥存储管理，原生设置面板仅在用户主动点按时读取显示；密钥不放入普通端点配置、URL、错误提示或日志。局域网启用时自动打开 Magpie 自有 HTTPS CA，客户端应安装 CA 并核对 SHA-256 指纹。Web 管理密钥不复用为网关 API 密钥。局域网监听仅绑定当前设备实际持有的私有 IPv4，关闭后回退到回环地址。
- 远程管理优先 HTTPS 或可信 VPN；不关闭 TLS 校验，不把公网明文 HTTP 当作安全连接。
- 内置浏览器从首页实例菜单打开，普通网页在系统提供的 Safari 界面中浏览。需要当前默认浏览器已有的会话时，可选择用系统浏览器打开。受支持的本机 OpenAI 和 Google 授权使用 iOS 系统授权会话尝试复用 Safari 登录，供应商和系统决定是否需要重新登录。
- 普通 iPhone 需要 Apple 证书与匹配的 provisioning profile。当前 GitHub Actions 只输出未签名 IPA；p12 和 profile 不上传到公开仓库。手动触发构建时，可设置 `bundle_id` 与 profile 中授权的 App ID 一致。未签名 IPA 不能直接安装。
- 上游采用 MIT 许可；发行包应保留上游 `LICENSE` 与 `THIRD_PARTY_NOTICES`。

## 验收状态

- AppIcon：使用 Magpie 上游 `site/public/img/icon-256.png` 素材生成 1024px iOS 单尺寸图标，不额外绘制遮罩圆角，由系统图标算法适配。
- 既有功能基线：上游 Go 核心已通过真机与模拟器编译；上一版插件/中文 UI IPA 的模拟器回归已通过。当前 2.0.2 手机界面、后台有限执行、局域网监听与密钥回归尚待本轮 Actions 验收。
- 真机安装、局域网客户端真实请求/权限弹窗、后台锁屏后持续服务、各订阅登录流程：待设备实测；iOS 后台持续保活不作保证。
