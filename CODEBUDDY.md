# CODEBUDDY.md — allegro-claude

## 项目定位

把 Claude / Codex / ACP agent 接进运行中的 Cadence Allegro PCB Editor。agent 通过 MCP 工具在 live session 里执行 SKILL、读写文件；本仓库是 shipped skill + 测试 + 文档缓存构建器，不是普通 web/app 项目。

## 架构

| 路径 | 角色 |
|---|---|
| `skill/allegro_claude.il` | 核心 SKILL harness（~235 个 `procedure`）：driver 启动、会话、MCP 工具派发（`ACL_runTool`）、参数容错、ACP 路由、prompt 组装、progress helpers |
| `skill/allegro_mcp.py` | MCP stdio server，5 个工具：`allegro_execute` / `allegro_read_file` / `allegro_write_file` / `allegro_edit_file` / `allegro_multi_edit_file`。基于文件 IPC（`<tool_use_id>.out` + `.req` sidecar） |
| `skill/PROMPT.md` | agent 的 system prompt：工具用法、模式、安全规则、文档导航。改 agent 行为先改这里 |
| `skill/LESSONS.md` | SKILL/Allegro 的实测坑（属性名、`path` vs `cline`、`errset`、`ipcSleep` 秒、selection API 等）。写 SKILL 前先查 |
| `skill/*.form` | SKILL 表单（UI） |
| `skill/allegro_claude_tests.il` | 回归套件：flat sequence，加载即运行，`ACL_check` / `ACL_checkTrue` 计数 PASS/FAIL |
| `skill/test_allegro_mcp.py` | MCP server 单测 |
| `cache_builder/` | 从 Cadence 安装构建 Allegro 文档缓存（1.5MB，数小时，可续跑） |
| `test/` | Allegro 内测试触发脚本；`examples/pi/` 是 ACP agent 接线示例 |

关键数据流：agent tool_use → SKILL `ACL_execBlock` → 结果写 `.out` → MCP server 轮询返回。`claude`/`codex` 带 toolUseId；codex/ACP 可能按 `(name, arguments)` 匹配 `.req`。

## 命令与环境

- 测试：`test/run.sh` 需要先启动 `test/acl-testd.sh` daemon（5 分钟硬超时）；输出写入 `test/test.out`。`ipcSleep` 单位是秒，测试里单次不超过 1 秒。
- 文档缓存：README 里的 `python3 -m cache_builder.build_doc_cache --install-root ... --out ...`。缓存不入库；组织内放 `ALLEGRO_SITE`。
- 本机 Cadence：`/mnt/new_disk/SPB24.10`。SKILL 函数参考：`share/pcb/examples/skill/DOC/FUNCS/<name>.txt`（859 个）；部分新函数（如 `axlGeoIsBoxOverlap`、`axlGeoGetBBox`）在 `DOC/QIR/NEW/`。HTML 文档在 `doc/`，见 `PROMPT.md` 的 Reference Documentation 章节。
- 外部依赖：agent 在沙箱里，内置 `Bash`/`Write` 可能不落到真实文件系统；写文件优先用 `$MCP_write_file` / `$MCP_edit_file` / `$MCP_multi_edit_file`。

## 约定

- **查文档优先**：用任何 `axl*` / SKILL 函数前先读签名和返回值，不要猜。用 `obj->?` 发现属性。
- **board state 不跨轮缓存**：坐标、net 名、对象数、dbid 都可能被用户改动，用时重新查。
- **破坏性操作先确认**：auto 模式下用 `axlUIConfirm`；多步编辑包事务；不确定时先查询。
- **>50 个板对象的循环**：用 `ACL_progress*` helpers（Begin/Tick/Cancelled/End），read-only sweep 传 `?readOnly t`。`PROMPT.md` 有完整 pattern。
- **每个 `->xxx` 属性访问用 `errset` 兜底**；可选属性失败留 null，结构性失败才计错。
- **序列化**：`ACL_jsonVal` 没有 symbol 分支；空数组必须用 `ACL_jsonEmptyArray` 哨兵（`nil` 会变成 `null`）。
- **测试放 `skill/allegro_claude_tests.il`**；发现 bug 就补回归。新 behavior 先有测试再改实现。
- **文档/设计先行**：本项目的复杂功能（如 geo 层）先在 `skill/geo_design.md` / `geo_consume.md` 定死契约再实现；修订记录放 `geo_design_history.md`（只增不改）。

## 边界

- 不要让 agent 直接执行未经审查的破坏性 shell / SKILL。
- 不要让 `ACL_*` helper 出现在给用户的示例脚本里（只在 `allegro_execute` 中可用）。
- 不要生成/提交文档缓存或 Cadence 授权内容。
- geo 层输出契约禁止泄漏 dbid，单位与数值一起引用；`match:"bbox"` 不构成重叠/侵入结论。

## 当前状态（2026-12-04）

- 已实现：`allegro_claude.il` / `allegro_mcp.py` / PROMPT / LESSONS / 测试套件 / 5 个 MCP 工具。
- **未实现**：`ACL_geo*` 空间层。设计文档为 `geo_design.md` v14.6（检索外包给 Allegro selection API——`axlSetFindFilter` + `axlAddSelectBox`/`axlAddSelectAll`——本层只做语义加工；v12 返回契约保留）+ `geo_consume.md` v0.3.6（assessment/文案/triage/证据链），但 `allegro_claude.il` 中**没有** `ACL_geo*` procedure，`allegro_mcp.py` 的 TOOLS 仍只有 5 项。设计中的验证门 1–21 尚未跑；默认值是初值不是冻结值。
- 暴露层走 **SKILL helper**（6 个：`ACL_geoBoardSummary` / `ACL_geoRats` / `ACL_geoQueryBox` / `ACL_geoSummarize` / `ACL_geoNet` / `ACL_geoGap`），agent 经既有 `allegro_execute` 调用；**不改 MCP 工具面**（测试 57 断言 `allegro_mcp.py` 零改动）。
- 设计文档与历史文件目前未跟踪；`skill/allegro_claude.il` 有未提交改动。动手前先看 `git status`。
- 已知架构决策：selection API 有全局副作用（find filter / 选集），每次调用前保存、结束或出错时在 `unwindProtect` 中恢复；`axlAirGap` 用 `'enhanced` 一次拿 gap + 两个测距点 + 层名（每对至多 2 次调用，含可选 `'overlap`）；`axlDBGetDesignUnits()` 返回 `(units-string accuracy)` 二元列表，取 `car`/`cadr`；`axlMKSStr2UU` 返回字符串，需再经 `axlMKS2UU` 得数值，且结果按 DB 精度舍入（须回显 `maxGapResolved`）；本层不自建网格/空间索引，不做 bbox 最近点近似。

## 接手新任务时

1. 读 `PROMPT.md` 对应章节 + `LESSONS.md` + 相关源码/测试，再动手。
2. geo 相关任务先读 `geo_design.md` 现行契约和 `geo_consume.md` 消费契约；历史只在需要解释为何这么定时查 `geo_design_history.md`。
3. 改动后跑 `test/run.sh`（daemon 需已在运行），必要时更新 `README.md`。
