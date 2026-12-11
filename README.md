# L-Sweep

<img src="Resources/AppIcon.svg" width="120" align="right" alt="L-Sweep 图标">

L-Sweep 在一个界面里浏览和清理本机 15 种 AI coding agent 的历史会话：Codex、Kimi、Claude Code、DSH、MCode、MiMo Code、OpenCode、Pi、WorkBuddy、Grok、Cursor、Qoder、Hermes、OpenClaw、ZCode。

扫描不会修改会话内容。个别 WAL 模式数据库在只读连接读不到时，会以读写方式临时打开（可能生成 `-shm` 共享内存文件），但不会写入会话数据。只有你在界面里明确选择并确认删除时才会动数据。

## 功能

- 汇总 15 种 AI coding agent 的历史会话，统一浏览、搜索、筛选和排序。
- 按工具、项目目录、时间等条件筛选，支持批量选择。
- 删除前自动备份：文件/目录移入废纸篓，共享数据库先整库备份再删除记录。
- 扫描只读；库文件损坏或被占用时，界面会明确提示哪些工具的会话没有显示。

## 截图

![L-Sweep 会话列表与详情](docs/screenshots/main.png)

## 构建与运行

```bash
./build-app.sh           # 构建 + 组装 L-Sweep.app + ad-hoc 签名
./build-app.sh source    # 生成 GPL 源码包
make build               # swift build（debug）
make test                # swift test（CLT 机器已自动附加 Testing 插件参数）
```

要求 macOS 13+，Swift 5.9+，无第三方依赖。

## 删除行为（动手前请读完）

**能恢复：文件/目录和整库备份都移入废纸篓；数据库里的记录本身是删除，但删除前的整库备份也在废纸篓里，清空之前可以整库还原。**

按会话存储方式分三类：

- **文件型会话**（Codex、Kimi、Claude Code、DSH、Pi，以及 MCode 的文件部分）：把该会话自己的文件或目录移入废纸篓。Claude Code 的会话连同旁边的 sidecar 目录一起移走；其他工具的会话互不影响。
- **混合型（WorkBuddy）**：对话正文是 `~/.workbuddy/projects/<项目>/<会话>.jsonl`，连同同名目录移入废纸篓；标题、目录等元数据在 `~/.workbuddy/workbuddy.db` 里，按共享库流程先整库备份，再删 `sessions` / `session_usage` / `session_turn_interruptions` 三张表里的记录。
- **双库混合型（ZCode）**：对话正文在 cli 库 `~/.zcode/cli/db/db.sqlite`，桌面端的任务列表另有一份索引库 `~/.zcode/v2/tasks-index.sqlite`（含标题和可搜索正文），两边的库删除前各做一份整库备份。删除流程：两个库都备份进废纸篓 → 会话的日志文件（`~/.zcode/cli/` 下的 `exec/<会话>`、`rollout/model-io-<会话>.jsonl`、`artifacts/<会话>`）移入废纸篓 → 删 cli 库记录（子代理会话随父会话一起删）→ 删索引库里的对应行。cli 侧已删、只剩索引残留的会话也会列出来，删除时只清索引行。`~/.zcode/v2/checkpoints/` 按哈希命名、无法归属到会话，不动。
- **共享数据库会话**（OpenCode v1/v2、MiMo Code，以及 MCode 的数据库部分）：多个会话共用一个 SQLite 库，无法按文件移走。删除流程是：
  1. 先把**整个数据库**备份一份，移入废纸篓（文件名形如 `OpenCode-backup-<UUID>.db`）；
  2. 再用事务（`BEGIN IMMEDIATE`）只删除选中的会话记录；
  3. 最后 `VACUUM` + `wal_checkpoint(TRUNCATE)` 把磁盘空间真正还给系统（WAL 模式下 `VACUUM` 重建的页先进 WAL，不截断的话主文件不会变小）。

## 恢复方式

- 误删会话：打开废纸篓，把对应文件/目录放回原路径即可。
- 数据库会话删错了：先退出对应的 agent，再从废纸篓把 `*-backup-*.db` 拷回来，替换原库文件（OpenCode：`~/.local/share/opencode/`；WorkBuddy：`~/.workbuddy/workbuddy.db`；ZCode：`ZCode-backup-*.db` 替换 `~/.zcode/cli/db/db.sqlite`，`ZCodeIndex-backup-*.db` 替换 `~/.zcode/v2/tasks-index.sqlite`；MiMo Code / MCode 见各自数据目录）。备份是删除前的完整库（连 WAL 一起拷），恢复后该库里的所有会话都回到删除前状态。
- 注意：每批数据库删除都会留一份整库备份；反复删同一个库，废纸篓里就会积累多份，体积可能达到几个 G。确认无误后清空废纸篓才会释放。

## 已知边界

- 删除正在运行中的 agent 的会话时，事务可能拿不到锁而失败，界面会报失败、数据保持不变；但事前备份可能已先进废纸篓，看到多余的 `*-backup-*.db` 属于正常现象。
- `VACUUM` 失败（例如库仍被占用）会被静默跳过：记录已删除，只是磁盘空间暂未释放，下次删除成功时会一并回收。
- 数据库会话恢复依赖整库替换，不能只恢复单个会话。
- OpenCode / MiMo Code 的库是 WAL 模式。agent 没在运行时 SQLite 会删掉共享内存文件（`-shm`），此时只读连接读不到任何内容；程序会自动退回读写打开，让 SQLite 重建共享内存索引——这不会改动库内容，但会在 agent 的数据目录里留下 `-shm` / `-wal` 文件。
- 库文件存在却读不了（损坏或被长时间占用）时，界面会明确提示哪几个工具的会话没显示，不会静默少一半列表。
- ZCode 的命令行入口目前随桌面 app 一起分发，不在 PATH 里（位于 `/Applications/ZCode.app/Contents/Resources/glm/zcode.cjs`，自带 shebang、可直接执行）。界面里复制的恢复命令 `zcode --resume <会话 ID>` 要先把 zcode.cjs 软链进 PATH（如 `ln -sf <上面的路径> ~/bin/zcode`）才能直接运行。

## 结构

- `Sources/SweepCore`：扫描、解析、删除的全部逻辑，可单测。只读扫描与删除分离，`SessionScanner` 本身不做任何删除。
  - `SessionScanner`：各工具的扫描、标题提取、删除。
  - `SessionQuery`：筛选、排序、批量选择的纯逻辑。
  - `LineReader`：按块流式切行——标题和目录都在文件头部，拿到就停，不必整份读进内存。
  - `SQLiteDatabase`：SQLite 封装，含只读回退、backup、wal_checkpoint。
  - `WorkBuddyStore`：WorkBuddy 的 jsonl + 元数据库扫描、标题回退、软删除识别。
  - `ZCodeStore`：ZCode 的 cli 库 + 桌面端索引库扫描、残留索引识别、日志文件归集。
- `Sources/LSweep`：SwiftUI 界面（`SessionStore` 驱动列表与删除确认）。
- `Tests/SweepCoreTests`：在临时目录造假 home，覆盖各工具的扫描、删除范围（含 sidecar）、数据库删除与备份、WAL 无共享内存时的回退、字段匹配的容错。

## 许可证

[GNU General Public License v3.0](LICENSE)，版权 © 2026 Thunder。对外分发二进制时需同时提供对应源码。
