# Magpie iOS

一个面向 iOS 的 Magpie 网关与控制台实现，包含本地前台网关、Provider 路由、协议转换、Web 控制台和 Share Extension。

## iOS 15 全功能构建

`project-full.yml` 是全功能工程，最低部署目标为 **iOS / iPadOS 15.0**。它包含固定版本的上游 Go 核心、原版 Web 控制台、本机及远程实例、插件、资源库和 Share Extension。`project.yml` 是独立的轻量工程，不能代替全功能 IPA。

推送 `compat/ios15-full` 后运行 GitHub Actions 的 **iOS Full unsigned (pinned Go core)** 工作流。成功后下载 `magpie-full-unsigned-*`，内含 `MagpieFull-unsigned.ipa`、校验和及构建清单。验包会同时检查宿主 App 和分享扩展的 `MinimumOSVersion` 及 arm64 设备 Mach-O。**未签名 IPA 需要本地签名才能安装。**

### 旧系统行为

- iOS 15 使用系统导航和原生分享、抽屉与全屏回退，不移除原有入口。新系统继续使用对应的 SwiftUI 组件和玻璃效果。
- 保留上游已有的系统限制：iOS 15/16 的远程实例只能隔离保留会话 Cookie 到 App 重启；iOS 26 的持续处理 API 在旧系统走原有的后台策略，并非永久后台服务。CoreML 不可用时继续使用核心已有的 CPU 推理。
- CI 在可用时运行 iOS 15 模拟器测试；没有该运行时会把 `legacy15` 标记为 `untested`。部署版本检查不是运行验证。必须有 iOS 15 模拟器方能通过时，可在 macOS 上使用 `REQUIRE_IOS15_RUNTIME=1 bash ci/test-ios.sh`（先生成含模拟器核心的 Full 工程）。

构建环境、测试和签名详见 [全功能构建说明](ci/full/SIGNING.md)。
