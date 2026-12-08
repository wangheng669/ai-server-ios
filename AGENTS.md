不要任何兼容逻辑

# iOS 开发位置

- 本机就是黑苹果开发主机；其他电脑通过 `ssh hackintosh` 连接。
- 主工作区为 `/Users/wang/Desktop/ai-server-ios`；有未提交改动时使用独立任务工作区，不覆盖、重置或清理他人工作。
- 从本机 `local-main` 建立任务工作区和分支。固定集成工作区为 `/Users/wang/.codex/worktrees/ios-local-main/ai-server-ios`。
- 开发、验收和合入均在黑苹果执行。禁止调用 GitHub Actions。日常集成不推送 `local-main`，也不创建远端 PR。

# 禁止运行测试

- 不运行任何测试，包括 XCTest、UI 测试、脚本回归及 `xcodebuild test`、`test-without-building`、`build-for-testing`。不新增测试目标、测试计划或 scheme 测试动作。
- 验收使用静态检查与无签名 `xcodebuild build`。`ruby ci/check-no-tests.rb` 只读取工程配置和构建入口，不执行测试、构建或模拟器操作。
- 保留编译、签名和 archive/export 能力，不主动代替用户在设备上安装。
- 不为排查测试克隆删除模拟器或修改机器安全设置。

# 本机合入与验收

- 审查任务提交后，在集成工作区运行 `bash ci/local-integrate.sh <完整提交 SHA>`。入口在独立工作区检查合并树并执行无签名构建，成功后推进本机 `local-main`。
- 合入后核对任务提交、合并树和本机构建证据。验收目录 `.artifacts` 保存摘要和必要的原始记录。
- 个人直装发布须使用本机归档、签名和发布流程。旧直装队列会调用 GitHub Actions，禁止使用。发布范围限于现有个人直装渠道，保留发布锁、签名与公网回读要求。
- 生产后端部署、数据库迁移仍按各自的授权范围执行。纯文档变更不单独发安装包。

# 后端与安全边界

- AI Server 在本机 macOS 原生运行，主仓库为 `/Users/wang/Desktop/ai_server`，程序与持久数据位于 `/Users/wang/.local/share/ai-server`。
- 修改后端前读取其 `AGENTS.md` 并按要求建立独立任务工作区；不提交本机凭据。
