# AI Server iOS Client

一个使用 SwiftUI 构建的 AI Server 原生 iOS 客户端。首个版本提供多来源新闻流，默认通过
`https://api.wanghengai.xin` 连接阿里云 HTTPS 入口，再经 FRP 私有通道访问 AI Server。

## 当前功能

- X、微博、抖音、B站、知乎、Truth、RSS、老中、YouTube、快讯频道
- 针对社交动态、B站、RSS 的原生信息流布局
- 图片网格、视频入口、评分、标签和新闻详情
- 下拉刷新、滚动分页、频道缓存与选择恢复
- 原文、系统分享、市场、人物和日报入口
- 服务器地址配置与真实连接检测
- 网络失败、空数据和重试状态

## 开始使用

1. 从 App Store 安装并首次启动完整版本的 Xcode，完成许可证与组件安装。
2. 打开 `AIServerClient.xcodeproj`。
3. 选择已配对的 iPhone 或已安装的 iPhone 模拟器并运行。

项目最低支持 iOS 17。

客户端仅接受 HTTPS 服务器地址，并使用系统默认的 App Transport Security 策略。

## iOS 本机开发与合入

本机就是黑苹果开发主机，主工作区为 `/Users/wang/Desktop/ai-server-ios`；其他电脑通过 `ssh hackintosh` 连接。不在 MacBook 旧副本构建 iOS。

从本机 `local-main` 切出独立任务工作区。提交审查完成后，在 `~/.codex/worktrees/ios-local-main/ai-server-ios` 运行 `bash ci/local-integrate.sh <完整提交 SHA>`。入口先验证准确的合并树，完成静态检查与无签名 iOS 构建后推进 `local-main`，构建日志保存在 `.artifacts/local-integration`。禁止运行测试以及调用 GitHub Actions。

详细约定见 `AGENTS.md`。

## iPhone 直装发布

焦点会在打开 App 或回到前台时自动检查更新，停留在前台时每分钟再检查一次。发现新版本时，底部导航上方会出现更新提示。点「更新」后由 iOS 确认并安装。日常交付使用 Ad Hoc 直装，无需提交 TestFlight。

本机合入与个人直装是独立步骤。直装使用黑苹果上的归档、签名和发布流程。旧队列会调用 GitHub Actions 签名，禁止调用。

发布前核验主 App 和两个通知扩展的 Ad Hoc 签名、登记设备、推送权限和二进制 UUID，并从公网回读安装包。更新频道切换后继续从公网回读版本号和构建号。手机安装是独立的验收步骤。

发布成功后，直装频道保留正式 IPA。本机在私有的 `~/.local/share/focus-direct-install/receipts/` 中保存 `release.json` 和压缩崩溃符号 `dSYMs.zip`。公网回读和本机记录落盘后，发布器回收本次交接归档和 IPA 副本。每个阶段结束清理临时文件并输出临时目录占用和磁盘可用空间变化。失败时在私有 `diagnostics/` 中保存归档或签名日志的末尾，并保留可续跑的交接记录。异常退出后遗留超过 24 小时的临时目录会在下次发布流程启动时检查，确认闲置后回收。

同一台 iPhone 已验证 Ad Hoc 构建 17 可直接覆盖到构建 18，原有本地设置文件保留。

本机配置在 `~/.local/share/focus-direct-install/release-config.json`，由发布主机保管，文件权限为 `0600`。配置包括 HTTPS 公网入口 `public_origin`、静态资源目录 `public_img_root`、固定的随机目录名 `channel`、设备登记编号数组 `device_udids` 和签名团队 `team_id`。新增设备时在数组里保留原设备，继续使用同一个 `channel`。签名工作流会登记名单中尚未登记的设备，发布器要求主 App 和两个通知扩展的设备名单都与配置一致。直装发布会把该页面地址写入已签名 App 的 `FocusDirectInstallURL`。
