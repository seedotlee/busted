# Busted

[English](README.md)

Busted 是一款只在菜单栏运行的 macOS Skill 变更监听器。它按真实路径合并不同 Agent 的挂载，用本机快照确认文件变更，并提供变更历史、文本 Diff 和失效软链视图。

![Busted 菜单栏显示一条新增 Skill 记录](docs/screenshots/activity-feed.png)

[查看 Diff 截图](docs/screenshots/change-diff.png) · [查看设置截图](docs/screenshots/settings.png)；Diff 截图中的用户目录已简写为 `~`。现有界面为简体中文。

## 安装和启动

**macOS 26.0 或更新版本，Apple Silicon（arm64）**。不支持 Intel Mac。从 [GitHub Releases](https://github.com/seedotlee/busted/releases/latest) 下载并打开 DMG，将 `Busted.app` 拖入「应用程序」，然后启动。菜单栏会出现线框 B 图标，应用不占用 Dock。

首次启动会询问是否允许系统通知。拒绝后，监听、未读和历史仍可使用；Popover 与设置页可进入系统通知设置。登录自启默认关闭，可在安装后通过「设置 → 通用」开启。

当前 DMG 使用临时签名（ad hoc），没有 Developer ID 签名或 Apple 公证。经浏览器下载或跨设备传输时，Gatekeeper 可能不允许启动；个人和内部使用优先从可信源码本机编译，不需要关闭系统安全检查。打包脚本可用 `BUSTED_SIGN_IDENTITY` 指定已有效配置的本地签名身份，但不执行公证。

## 本地构建

安装提供 macOS 26+ SDK 和 Swift 6.2+ 的 Xcode，选择对应工具链。在项目根目录执行：

```bash
swift test
```

```bash
./scripts/package.sh
```

生成 `dist/Busted.app` 和 `dist/Busted-<版本号>-arm64.dmg`。验证产物的系统版本、架构、签名和磁盘映像：

```bash
./scripts/verify-package.sh
```

在有桌面会话的 Mac 上，可以用临时测试目录启动打包应用，检查静默基线、真实 FSEvents、核心指令 Diff 及两个原生窗口。不读当前用户的 Skill，不申请通知权限，不修改现有 Busted 设置：

```bash
./scripts/smoke-test.sh
```

## 日常使用

- **变更动态**：按名称、路径、文件、来源或事件类别查找。记录详情左侧列出文件，右侧可看行级 Diff、完整行或文件元数据。点击面板底部的「清空历史…」并确认，可以删除全部历史记录和 Diff，不影响 Skill 文件或扫描基线。
- **移除和还原**：在记录的 `…` 或右键菜单中，新增 Skill 可选「移除 Skill…」，修改记录可选「还原本次变更…」。确认、进度和结果都显示在面板内。移除只把未变化、未共享且不包含其他监控源的独立目录移到废纸篓；还原只改动该记录中的文件，被替换或撤走的原文件也留在废纸篓。若内容后来变化、路径不安全、缺少快照，或重新创建文件需要的父目录不存在，操作会被拒绝。原记录保留，文件变化照常记入历史。
- **Skill 资产**：查看同一个 Skill 的真实目录及所有挂载点；可以单独筛选悬空、循环和不可读的软链接。
- **监控目录**：自动发现 Shared、Claude Code、Codex、Gemini、Trae 等用户级目录；也可加项目目录和自定义别名。首次发现和启用新源时，已有内容静默建立基线。
- **离线对账**：启动或唤醒时，对比当前磁盘和上次成功快照；有净变化时默认发送一条总结，可关闭提醒但保留记录。无法重放已被还原的中间状态。
- **暂停**：默认暂停只静音不停止记录。若在「通知与过滤」改为完全停止监听，恢复时重新建立基线，不补发暂停期间的变更。

## 本地数据与边界

Busted 不执行 Skill 脚本，也不对外发送数据。日常监听保持只读；只有手动确认「移除 Skill」或「还原本次变更」才会修改文件。SQLite 位于 `~/Library/Application Support/Busted/history.sqlite`；设置保存在 macOS 偏好设置中。文本快照限 UTF-8、支持的文本扩展名且不超过 512 KiB；其它文件只保存大小、修改时间及 SHA-256。基线和历史数据可能包含私密内容，不要直接分享数据库；诊断导出不含快照或 Diff，但可能包括本机路径和目录名。

历史默认同时受最近 200 条和 30 天限制，清空历史不清基线。磁盘占用依文件数量及压缩效果变化，不能视为固定 30 MB 上限。Busted 不跟随 Skill **内部**的文件软链；监控根下作为 Skill 挂载点的目录软链会解析和跟踪。与系统权限限制冲突的目录可能不可读；应用会尽量保留上次可用的基线并在界面提供诊断。
