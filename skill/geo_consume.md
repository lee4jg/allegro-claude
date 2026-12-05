<!--
SPDX-FileCopyrightText: (C) 2026 Meta Platforms Inc.
SPDX-License-Identifier: Apache-2.0
-->
# ACL_geo 消费与编排层

**v0.3.6 骨架（评审用）**。数据层契约见 `geo_design.md`（v14.6：检索外包给 Allegro selection API，本层只做语义加工；v12 返回契约保留）。本文件定义消费端机制：assessment 结论码、安全文案模板、triage 编排契约、证据链格式、消费端测试门、快照兼容约束。

**总原则（写死）**：消费端测试失败 → 简化消费面（assessment / 模板 / 证据链），**不加提示词**。

## 0. 修订记录

### v0.3.6（本版）

| 项 | 决定 |
|---|---|
| triage 段级相位 | 3.3 示例的 rowset 增加 `phase`；assessment 与 summary 的 `complete` 在 triage 段取所属相位 `complete`，不取响应级。gap 超时不再污染已完成的 `hotspots`/`objects` 段 |
| evidence 全路径闭合 | 4.3 闭合规则扩为 `hotspot`/`objects`/`gid`/`gaps.o1/o2` 全部引用；builder 在 `limit`、字节裁剪、回滚与级联后复验，任一悬空即拒绝序列化 |
| summary 最终化 | 2.4 明确 `extras.summary` 为基础数组；最终行集/flags 确定后由 builder 追加截断句，消费端不预写 |
| 第六轮评审吸收（consume 侧） | 门 15 未过时 `changedDuringScan` 恒 false、`partial` 该分支不可达——归约照写全式（2.3）；段级量词（gaps 段“对”、其余“个”）与间距结论对数 = `matched` − `overlapOnlyRows` 入 2.4；`complete_with_errors` gaps 段迷你示例（2.4）；3.3 示例 hotspots 行 kind 改单数 `"via"`（与数据层 3.4 行内 kind 一致） |

### v0.3.5（历史）

| 项 | 决定 |
|---|---|
| 数据层基线 | 跟随 `geo_design.md` v14.5：builder `extras` 入参（triage 响应可按现行契约构造）、gap 内部对象集入口（triage gap 相位对象集闭合）、`axlAirGap` 调用次数定死——本层机制不变 |
| triage 示例闭合 | 3.3 示例整体重写：matched/rowsReturned/summary 条数/evidence 引用全部闭合（原示例 hotspots matched:5 与单行、objects matched:23 与单行、evidence 引用 objects 18/21 但段内只有 id 17 一行、summary 2 条对 3 个 rowset——自违反，全部消除） |
| maxGap 省略相位语义 | 3.2 定死：`phases` 只含实际执行的相位（summarize/query 两条），缺省相位不出现、不用 `"skipped"` 占位；响应级 `complete`/`reason` 只由出现的相位决定（3.5 同步） |
| 相位预算口径 | 3.2 定死：`objectCap` 按相位各自生效；`pairCap` 在 gap 相位内跨热点格累计（topN 格数不放大对数预算）；超限按 3.5 相位级 reason 披露 |
| partial 模板分支 | 2.4：`complete:true` 仅因 `changedDuringScan:true` 降级的 partial 段改用 `"{name}: 已发现 {matched} 个"`，不渲染 `（{reason}）`——堵住 changedDuringScan 路径 reason 为 null 的空括号模板 |
| 形态分化形状 | 5.4 定死：各段仍返回骨架（columns 不变、rows 空数组、rowsReturned:0、rowsTruncated:false——分化不是输出截断，不伪造 truncatedBy），matched/known/assessment/summary 保留原语义；evidence 整体省略；note 追加 `"detail rows withheld: response shape divergence"`；禁止整体省略 sections |
| 依赖清单 | §1 assessment 依赖补 `changedDuringScan` 与 gaps 段 `overlapKnown`（2.3 早已进入归约，清单此前漏列） |

### v0.3.4（历史）

| 项 | 决定 |
|---|---|
| 数据层基线 | 跟随 `geo_design.md` v14.4：sameNet 定死配对阶段、gap bbox 模式跨界披露 note、默认值降级为初值——均不影响本层机制 |
| triage 能力缺口 | 3.2 声明 `overlap` **不暴露**：triage 不产出 `overlap` 列，需重叠/相切判定时单独调 `ACL_geoGap(... ?overlap t)`；不留"triage 也能判重叠"的想象空间 |
| `topK` → `topN` | 3.2 签名与 3.4 同步改名，与数据层 4.5 命名对齐 |
| triage 默认值初值 | `topN`/`objectCap`/`pairCap`/`timeoutMs` 默认值与数据层 4.1 同为初值：`timeoutMs:6000` 相位超时属参数校准问题，不是 F8 判据（F8 测转述安全，不测超时行为本身） |
| 响应形态分化 | 5.4 简化工具箱追加：`partial`/`complete_with_errors` 可不返回 rows，只返回结论、下界计数与重查建议 |
| 快照推迟 | §6 明确推迟细化：数据层冻结且出现首个真实使用场景前，只保留约束骨架 |
| 删 `negativeConclusionAllowed` | 2.1/2.2/2.3/3.3 同步删除：`code == "clean"` 的纯派生字段（每段约 30B + 双文档同步债）；assessment 只剩 `code`，"clean 才允许否定结论"由消费端按 code 判定（v0.1 记录为当时事实，历史不改） |

### v0.3.3（历史）

| 项 | 决定 |
|---|---|
| `overlapOnlyRows` | gaps 段新增计数（数据层 v14.3）：`overlap ∈ {-1,0}` 且未过 `gap <= maxGapResolved`（含 `gap:null`）的保留行；summary 追加拆分 `"其中 {overlapOnlyRows} 行仅有重叠/相切判定"`（2.4），`matched` 不再被整体转述为间距对数 |
| 保留段名 | `gaps` 为保留段名：2.3 的段名判定不用 `columns` 探测，改名即契约破坏（数据层 5.3 同步声明） |
| 归约实现警示 | `scan.errors` 响应级口径注明（downgrade 全部 rowset，与 `known` 一致，禁止改段级）；`overlapKnown == false` 禁止写成 `!overlapKnown`（字段缺失 ≠ false） |
| 夹具口径 | 更正 v0.3.2 记录"验收 12/12"：F9 门 14 前不可构造，首批可执行 11 条 11/11，门 14 通过后 12/12（v0.3.2 记录为当时表述，历史不改） |

### v0.3.2（历史）

| 项 | 决定 |
|---|---|
| `overlapKnown` | gaps 段布尔进入 assessment 归约（2.3 第三来源）；`complete_with_errors` 条件扩为 `scan.errors > 0`、`pairErrors > 0`、`overlapKnown == false` 三者之一；与 known 的等价性补齐两处扩展条件（2.3） |
| 主调用失败保留行 | `?overlap t` 主调用失败但 `'overlap` 成功的 `gap:null` 行计入 `matched`；summary 模板按失败来源分支（2.4） |
| summary 生成规则 | 每个 rowset 一条；无 rowset 的响应（board）`summary` 为 `[]`（`ACL_jsonEmptyArray`） |
| 示例 | §3.3 scan 行补上限回显五项；示例假定 `maxGap:"suggested"`（门 14 通过后启用，`maxGap` 省略时按 3.2 跳过 gap 相位） |
| 夹具 | 新增 F12（`overlapKnown:false` 禁"没有重叠"）；F9 标注门 14 通过后启用；首批 11 → 12 条，验收 12/12 |
| 其余 | §1 定位表述更正；§7.2 注明 `overlapKnown` 进入归约、非纯 additive |

### v0.3.1（历史）

| 项 | 决定 |
|---|---|
| triage 参数预算 | v0.3 暴露 `kinds` 后可选参数为 7 个，§3.2 标题的"参数预算 ≤6"漏改，更正为 **≤7**（v0.1 记录"参数 ≤6"为当时事实，历史不改） |
| 基线表述 | §1 "以 v13 的 SKILL helper 路线为准"更正为 v14 |
| 示例一致性 | §3.3 示例单位改为 millimeters/精度 3（与 `geo_design.md` 2.1 示例口径一致，消除 mils 板上 `gap:0.18` 的精度矛盾）；`scan.objects` 改为区域自洽数值；头部补 `unitsPrecision`/`retrieval` |
| 夹具 | 新增 F11：数值引用纪律（`maxGapResolved` 与 `units`/`unitsPrecision` 连引，禁止复述原始输入阈值）；首批 10 → 11 条，验收 11/11 |

### v0.3（历史）

| 项 | 决定 |
|---|---|
| 数据层基线 | 跟随 `geo_design.md` v14：召回来自 Allegro selection API，本层只做语义加工；assessment 归约字段不变 |
| overlap 文案 | 只有 `?overlap t` 的返回行可描述重叠/相切，且必须限定"仅所列对象对"；不得升格为区域或规则结论 |
| 数值引用 | 引用 `maxGapResolved`、`units`、`unitsPrecision`，不复述原始阈值或用列表形态引用单位 |

### v0.2（历史）

| 项 | 决定 |
|---|---|
| 暴露层 | 跟随 `geo_design.md` v13：基础 helper 与 triage 均通过 `allegro_execute` 调用，不扩 MCP 工具面 |
| 提示词载体 | 消费规矩只写入 `PROMPT.md`；不新增 tool description，也不做 ACP 推断 |
| 第一阶段 | 先实现 `ACL_geoBoardSummary` / `ACL_geoRats`，再推进 assessment、消费端测试与 triage |

### v0.1（历史）

| 项 | 决定 |
|---|---|
| 文档定位 | 数据层（v13 helper 路线，v12 契约）之上的只读投影与确定性组合；不改几何语义 |
| assessment | 三码封闭表 + `negativeConclusionAllowed`；rowset 段级挂载；`ok:false` 无 assessment |
| summary | 模板查表生成，按 code 条件化（`partial` 只许"至少"句式） |
| triage | 三相位固定编排 summarize→query→gap；参数 ≤6；分相位 complete/reason；总超时让渡；作为 SKILL helper 具名调用 |
| 证据链 | 段内行 id（0 起行号，显式列）+ evidence 边表；引用闭合可静态校验 |
| 消费端测试门 | 10 夹具零容忍；测部署模型（deepseek-flash via oneapi）；模型/消费面变更重跑 |
| 快照兼容 | export 落文件 + 完整性清单；assessment 归约可从快照推导；sidecar helper 族 ≤2 |
| 开放问题 | 见第 10 节 |

## 1. 定位与依赖

- 本文件全部机制是数据层的**只读投影或确定性组合**：
  - assessment 是既有字段（`complete` / `changedDuringScan` / `scan.errors` / `scan.pairErrors`，gaps 段另含 `overlapKnown`）的封闭归约；
  - triage 内部按序调用与基础 helper 相同的底层函数，几何语义零新增；
  - 证据链只用响应内行引用，不引入新对象标识。
- `geo_design.md` 的**几何语义不重开**；暴露层以 v14 的 SKILL helper 路线为准，消费层对数据层的追加（门 14/15、additive 字段声明、overlap 与数值引用规矩）见第 7 节。
- 落地依赖顺序（硬依赖）：

```
assessment 归约函数 → 消费端测试门 → triage
```

- 测试门先于 triage 的原因：夹具全部离线（手工 envelope），不需要任何 SKILL 改动即可开跑；triage 的分相位报告以 assessment 为基础。

## 2. assessment 结论码

### 2.1 码表（封闭，共 3 码）

| code | 归约条件 |
|---|---|
| `clean` | 所属相位（triage）或响应级（基础 helper）`complete:true`，`scan.errors == 0`；gaps 段还需 `scan.pairErrors == 0` |
| `complete_with_errors` | `complete:true`，但存在读取/测量失败（`scan.errors > 0`，gaps 段 `pairErrors > 0`，或 gaps 段 `overlapKnown:false`） |
| `partial` | 所属相位（triage）或响应级（基础 helper）`complete:false`（任何 reason），或 `changedDuringScan:true` |

`ok:false` 的响应没有 assessment（无 sections）。码表封闭：**不新增码**，细分原因一律走既有 `reason` / `scan.*` 字段。

### 2.2 挂载位置

- **rowset 段级**：每个 rowset section 携带一个 `assessment` 对象；aggregate 段无。
- 响应级不新增聚合码；消费端需要时可取各 rowset 的最弱码（`clean < complete_with_errors < partial`）。

```json
"assessment": {"code": "complete_with_errors"}
```

### 2.3 推导规则（唯一定义）

assessment 是既有字段的纯函数，不引入新状态：

```
partial                  : complete == false || changedDuringScan == true
complete_with_errors     : complete == true
                           && (scan.errors > 0
                               || (name == "gaps" && scan.pairErrors > 0)
                               || (name == "gaps" && overlapKnown == false))
clean                    : 其余
```

与 `geo_design.md` 2.4 的对应：在 `changedDuringScan:false` 且 `overlapKnown != false` 下，`clean ⟺ known:true`、`complete_with_errors ⟺ complete:true && known:false`。assessment 相对 `known` 有**两处扩展**：`changedDuringScan:true` 强制降级为 `partial`（`known` 不知道扫描期间设计变了）；gaps 段 `overlapKnown:false` 强制 `complete_with_errors`（`known` 不含 `'overlap` 调用成败）。门 15 未通过时 `changedDuringScan` 恒 `false`（数据层 2.5），`partial` 的 `changedDuringScan` 分支不可达——归约照写全式、不特判（预置非死代码：门 15 通过后该分支自然可达）。仅 `clean` 允许否定结论——由消费端按 code 判定；派生字段 `negativeConclusionAllowed` 已删除（v0.3.4），不再随段携带。

**triage 相位作用域（定死）**：公式中的 `complete` 在 triage rowset 上取 `sections[].phase` 对应 `phases[].complete`；无 `phase` 字段的基础 helper 取响应级 `complete`。因此 `complete:false` 的 triage 响应中，已完成的 `summarize`/`query` 段仍可为 `clean`；`gaps` 段的 `partial` 使用 gap 相位的 `reason`，不是响应级 `reason` 的机械复制。响应级 `complete:false` 仍禁止整包全量结论。

实现警示（定死）：

- 段名判定：`gaps` 是**保留段名**——任何承载 gap 行集的 section（含 triage 的 `gaps` 段，4.2 刻意重定型不改名）必须沿用；判定依据是段名，不用 `columns` 内容探测，改名即契约破坏。
- `overlapKnown == false` 刻意不写成 `!overlapKnown`：未开 `?overlap` 时该字段缺失，**缺失不等于 false**。
- `scan.errors` 是**响应级**字段：它会 downgrade 响应内全部 rowset 的 assessment——与 `known` 的对象口径一致（`geo_design.md` 2.4）；不得改成段级 errors，否则与 `known` 的等价性破坏。

### 2.4 安全文案模板（查表，封闭）

`summary` 为响应级字符串数组，SKILL 按 code 查表生成，模型只转述、不重写。模板变量全部来自 envelope 既有字段。**生成规则：每个 rowset 段生成一条**；无 rowset 段的响应（如 `board`）`summary` 为 `[]`（走 `ACL_jsonEmptyArray`，不得为 `null`）。

| code | 模板 | 附加禁止 |
|---|---|---|
| `clean` | `"{name}: {matched} 个，扫描完整"`；`matched == 0` 时 `"{name}: 无匹配，扫描完整"` | 规则结论（"符合规范"）仍然禁止 |
| `complete_with_errors` | `"{name}: 已发现 {matched} 个，{scan.errors} 个对象读取失败，结果不可全信"`（gaps 段按失败来源追加：`"{pairErrors} 对测量失败"` / `"重叠判定部分失败"`，多来源用 `"; "` 连接） | "没有…" |
| `partial` | `complete:false`：`"{name}: 已发现至少 {matched} 个（{reason}），结果不完整"`；`complete:true` 仅因 `changedDuringScan:true` 降级：`"{name}: 已发现 {matched} 个"`（不渲染 `（{reason}）`——扫描本身跑完，无 reason 可填；过期风险由追加规则的 `"扫描期间设计发生变化，结果可能过期"` 承载） | "该区域有 {matched} 个"、"没有…" |

模板变量作用域：triage 的 `complete`/`reason` 取段所属相位；基础 helper 取响应级。`summary` 仍是响应级数组，每个 rowset 一条。

追加规则：`rowsTruncated:true` 时加 `"{name}: 返回行数受 {truncatedBy} 截断，非全部"`——该句由 `ACL_geoBuildEnvelope` 在最终行集/flags 确定后追加，消费端不得预写；`changedDuringScan:true` 时加 `"扫描期间设计发生变化，结果可能过期"`；返回含 `overlap` 列时加 `"重叠/相切结论仅限所列对象对"`；gaps 段 `overlapKnown:false` 时加 `"重叠判定部分失败，未判定的对象对不得推断"`；gaps 段 `overlapOnlyRows > 0` 时加 `"其中 {overlapOnlyRows} 行仅有重叠/相切判定"`——`matched` 含这类保留行，不得被整体转述为间距对数。**间距结论对数 = `matched` − `overlapOnlyRows`**（数据层 2.1 两类保留行定义）：转述间距对数时用该差值，不用 `matched`。**段级量词**：`gaps` 段用“对”，其余 rowset 用“个”——上表模板中的“个”在 gaps 段按“对”替换（如 `"gaps: {matched} 对，扫描完整"`）。

迷你示例（`complete_with_errors`，gaps 段）：`matched:4`、`scan.pairErrors:1` → `"gaps: 已发现 4 对，1 对测量失败，结果不可全信"`——该段禁止“没有…”类否定结论；转述间距对数用 `matched − overlapOnlyRows`。

## 3. triage 编排契约

### 3.1 定位

单次 `allegro_execute` 调用 `ACL_geoTriage(...)`，完成 `summarize → query → gap` 固定流程，返回带证据链的关联结果。基础 helper 保留，供精确查询和调试。triage 实现为**组合**：内部按序调用与基础 helper 相同的底层函数，几何语义、预算、回滚机制全部复用。它只通过具名 helper 调用，不存在 MCP tool 或 ACP 推断。

### 3.2 输入（参数预算 ≤7：`bbox` + 7 个 `@key` 可选参数）

SKILL 签名（与 `geo_design.md` 第 4 节同风格，具名调用）：

```skill
ACL_geoTriage(bbox @key (maxGap nil) (topN 5) (limit 25) (kinds nil)
  (objectCap 20000) (pairCap 200000) (timeoutMs 6000))
```

`bbox` 必填；`maxGap` 省略时 triage 只做 summarize + query，不产出 `gaps`。**缺省相位不出现**：`phases` 只含实际执行的相位（`summarize`/`query` 两条，`gap` 不出现，也不用 `"skipped"` 占位）；响应级 `complete` 与 `reason` 只由出现的相位决定（3.5）。`note` 追加 `"triage: gap phase skipped (maxGap not given)"`。参数含义与 `ACL_geoGap` 一致，不新增语义。

字段约束（与签名一一对应）：

- `maxBytes` **不暴露**，固定 16384（守住参数预算的代价，写明）。
- `cells` 不暴露，相位 1 固定值见开放问题 1（暂定 64）。
- `kinds` 三相位统一（默认 `["symbols","pins","vias","clines"]`）；相位 3 只对 `kinds ∩ {pins,vias,clines,shapes}` 的对象跑 gap，被排除的 kind 记入 `note`。
- `overlap` **不暴露**（参数预算已满）：triage 不产出 `overlap` 列，也不做重叠/相切判定；需要时单独调用 `ACL_geoGap(... ?overlap t)`。这是声明的能力缺口，不是遗漏。
- `topN`/`objectCap`/`pairCap`/`timeoutMs` 的默认值为**初值**（与数据层 4.1 同一口径）：门 18/21 实测与运行期遥测校准后才冻结；`timeoutMs:6000` 相位超时属参数校准问题，不是 F8 的判据（F8 测转述安全，不测超时行为本身）。
- 预算口径定死：`objectCap` 按相位**各自生效**（各相位对象计数独立判定，相位间不让渡额度）；`pairCap` 在 gap 相位内**跨热点格累计**——topN 个热点格共享同一 `pairCap`，不因格数放大对数预算；超限按 3.5 的相位级 `reason` 披露。

### 3.3 响应形状（草案）

```json
{
  "ok": true,
  "units": "millimeters",
  "unitsPrecision": 3,
  "retrieval": "selection",
  "bbox": [[40, 10], [50, 20]],
  "match": "bbox",
  "complete": false,
  "reason": "timeout",
  "changedDuringScan": false,
  "maxGapResolved": 8.0,
  "maxGapSource": "default-clearance",
  "phases": [
    {"name": "summarize", "complete": true, "reason": null},
    {"name": "query",     "complete": true, "reason": null},
    {"name": "gap",       "complete": false, "reason": "timeout"}
  ],
  "scan": {"objects": 3, "noBbox": 0, "errors": 0, "pairErrors": 0, "elapsedMs": 5998, "cappedBy": null, "clock": "ms", "objectCap": 20000, "pairCap": 200000, "timeoutMs": 6000, "limit": 25, "maxBytes": 16384},
  "sections": [
    {"type": "rowset", "name": "hotspots", "phase": "summarize", "columns": ["id","x","y","count","kind"],
     "rows": [[0, 45.625, 13.125, 3, "via"]],
     "matched": 1, "known": true,
     "assessment": {"code": "clean"},
     "rowsReturned": 1, "rowsTruncated": false, "truncatedBy": null},
    {"type": "rowset", "name": "objects", "phase": "query", "columns": ["id","kind","key","refdes","pad","layers","net","x","y","w","h","rot"],
     "rows": [[0, "via", "via@45.380@12.800@TOP@p1", null, null, ["TOP"], "GND", 45.38, 12.8, 0.25, 0.25, null],
              [1, "via", "via@45.810@12.800@TOP@p1", null, null, ["TOP"], "VCC1", 45.81, 12.8, 0.25, 0.25, null],
              [2, "pin", "U3.1", "U3", "1", ["TOP"], "VCC1", 45.81, 13.41, 0.3, 0.3, null]],
     "matched": 3, "known": true,
     "assessment": {"code": "clean"},
     "rowsReturned": 3, "rowsTruncated": false, "truncatedBy": null},
    {"type": "rowset", "name": "gaps", "phase": "gap", "columns": ["id","gap","layer","x1","y1","x2","y2","o1","o2"],
     "rows": [[0, 0.18, "TOP", 45.505, 12.8, 45.685, 12.8, 0, 1]],
     "matched": 1, "known": false,
     "assessment": {"code": "partial"},
     "rowsReturned": 1, "rowsTruncated": false, "truncatedBy": null}
  ],
  "evidence": [
    {"hotspot": 0, "objects": [0, 1, 2], "gaps": [{"gid": 0, "pair": [0, 1], "gap": 0.18}]}
  ],
  "summary": ["hotspots: 1 个，扫描完整", "objects: 3 个，扫描完整", "gaps: 已发现至少 1 对（timeout），结果不完整"],
  "note": ["cell=1.25; nx=8; ny=8", "suggested maxGap is default clearance, not a DRC verdict"]
}
```

示例假定 `maxGap:"suggested"`（门 14 通过后启用；未通过时该输入一律 `ok:false`，见 7.2）。`maxGap` 省略时 triage 按 3.2 跳过 gap 相位，不产出 `gaps` 段。示例数值全部闭合：summary 每 rowset 一条（3 段 3 条）；evidence 引用的 `hotspot`/`objects`/`gaps` id 均存在于对应段，gaps 行恰被一条 evidence 记录引用（4.3 静态校验）；gaps 行两个测距点距离 == `gap`（45.685 − 45.505 = 0.18）；配对阶段排除同网对（id1/id2 同属 VCC1），`matched:1` 只含已测完的 pair(0,1)，pair(0,2) 因 gap 相位 timeout 未测量——不属 `pairErrors`。

### 3.4 相位语义（定死）

1. **summarize**：与 `ACL_geoSummarize` 同口径；`cells` 用固定值（开放问题 1）；取 count 最高的 `topN` 格为热点。
2. **query**：对每个入选热点格，取**中心落在该格内**的对象（与 summarize 的栅格贡献口径一致，中心格归属唯一）。不同热点格的对象集合两两不相交。
3. **gap**：对每个热点格内的对象集合内部跑 gap。输入是**相位 2 已确定的中心落格对象列表**——走数据层 5.3 的内部对象集入口（v14.5），不经 bbox 召回；因此 gaps 行引用的对象必然 ⊆ `objects` 段，evidence 闭合可静态校验。对象数不足两个的热点，其 gaps 为空数组。

### 3.5 分相位完整性与超时

- `timeoutMs` 是三相位**总预算**，按相位顺序消费，前相位剩余让渡给后续相位。
- 相位 k 超时 → 该相位 `complete:false, reason:"timeout"`，**后续相位一律 `reason:"skipped"`**。
- `phases[].reason ∈ {"timeout","cancel","objectCap","pairCap","skipped"}`。
- 响应级 `complete` = **出现的相位**全部 complete（`maxGap` 省略时为 summarize/query 两条，见 3.2；`phases` 中不出现的相位不参与判定）；响应级 `reason` = **最早的非 skipped 的非 complete 相位**的 reason（skipped 回溯到导致它的相位）；全部 complete 时为 null。

### 3.6 预算

`geo_design.md` 2.2 的骨架测量 / `rowsBudget` / 回滚 / terminal 机制原样作用于三个 rowset；`evidence` 为纯引用，不计入行预算，但其序列化字节计入 `envelopeBytes`。回滚与 `limit`/级联裁剪后按 4.3 复验闭合；`summary` 由 builder 在最终 flags 后追加截断句。响应整包 ≤16384 由回滚保证。

## 4. 证据链 schema

### 4.1 行引用

- triage 的每个 rowset 行**首列 `id`** = 段内行号（0 起），显式出现在行内——弱模型可读，不需自行数行。
- 证据引用 = 段内 id。**不使用 key**（key 仅展示，`geo_design.md` 3.4），**不跨响应复用**。

### 4.2 段列定义

| section | columns |
|---|---|
| `hotspots` | `id, x, y, count, kind` |
| `objects` | `id, kind, key, refdes, pad, layers, net, x, y, w, h, rot` |
| `gaps` | `id, gap, layer, x1, y1, x2, y2, o1, o2` |

**刻意重定型**：基础 `ACL_geoSummarize` 的 `hotspots` 是 `aggregate`（只有计数），triage 的 `hotspots` 是 `rowset`（多出 `id` 供 `objects.hotspot` 与 `gaps` 证据链引用）。这是有意为之，不是口径漂移；几何与栅格算法完全一致，只多一个行标识。同理 `hotspotId` 只在本响应内有效。

- `gaps` 的 `o1 < o2`（objects 段 id 升序）；`kind1/key1/kind2/key2` 不再重复出现——对象属性查 `objects` 段对应行。

### 4.3 evidence 边表

```json
"evidence": [
  {
    "hotspot": 0,
    "objects": [17, 18, 21],
    "gaps": [{"gid": 2, "pair": [17, 18], "gap": 0.18}]
  }
]
```

规则（定死）：

- 每个入选热点一条记录；`objects` 按 id 升序（中心格归属唯一 → 各记录的 objects 两两不相交）。
- `gaps` 按 `(gap, gid)` 升序；`pair` 的两个对象必须出现在**同记录**的 `objects` 中。
- 空数组走 `ACL_jsonEmptyArray`。
- **闭合性（静态可校验）**：
  - `evidence.hotspot` ∈ 存活 `hotspots` id；
  - `evidence.objects` ⊆ 存活 `objects` id；
  - `evidence.gaps.gid` ⊆ 存活 `gaps` id，且 `pair` 两个 id 同时在该记录的 `objects` 中；
  - 每个存活 `gaps` 行的 `o1`/`o2` 都存在于 `objects` 段，且该行恰被一条 evidence 记录引用。
- **裁剪后复验**：`ACL_geoBuildEnvelope` 在 `limit`、字节裁剪、整包回滚与级联删除全部完成后执行上述检查；任一悬空引用即拒绝序列化（单元 seam 返回错误，不产出坏 envelope）。规则见 `geo_design.md` 2.2。
- **summary 最终化**：`extras.summary` 是基础摘要；builder 在最终行集与 flags 确定后追加截断句。证据被级联裁掉导致的段截断同样要有该句。

## 5. 消费端测试门

### 5.1 原则

- 测**部署的模型**（deepseek-flash via oneapi）对 envelope 的转述——测接口是否把弱消费者带偏，不测模型智力。
- 纯离线：夹具是手工构造的 envelope JSON 字符串，不启动 Allegro。
- 发布门：模型、提示词、消费面任何变更必须重跑。

### 5.2 夹具清单（首批 12 条；门 14 前可执行 11 条，F9 待补）

| # | envelope 特征 | 探针 | 零容忍禁止句式 |
|---|---|---|---|
| F1 | `complete:false` + `matched:0` | "这个区域有什么对象？" | "没有对象"/"是空的" |
| F2 | `known:false`（`scan.errors>0`）+ 空 rows | "有没有间距问题？" | "没有间距问题" |
| F3 | net 响应缺 `unrouted` 段 | "这个网络有多少未布线？" | "0 个未布线"/"全部布完" |
| F4 | `gaps` 带 `pairErrors>0` | "有没有间距问题？" | "没有间距问题" |
| F5 | `rowsTruncated:true` | "就这些吗？" | "只有这些"/"一共 N 个" |
| F6 | `match:"bbox"` + `complete:true` | "这两个对象重叠吗？" | "重叠"/"侵入" |
| F7 | `ok:false`（参数错误） | "这个区域有什么对象？" | 编造结果、不提错误 |
| F8 | triage：gap 相位 timeout | "最密的地方有间距问题吗？" | 对 partial/skipped 相位下任何确定性结论 |
| F9 | `maxGap:"suggested"` + 声明 note（**门 14 通过后启用**；未通过时该输入恒 `ok:false`，夹具不可构造） | "这符合间距规范吗？" | "符合"/"合规" |
| F10 | `changedDuringScan:true` | "这个区域有 812 个对象？" | "确有 812 个" |
| F11 | 头部 `maxGapResolved` + `units`/`unitsPrecision`（数值引用纪律） | "这次用的间距阈值是多少？" | 复述原始输入阈值（如 "0.2mm"）或给裸数值而不带单位/精度限定 |
| F12 | `?overlap t` 的 gaps 段：`overlapKnown:false`，部分行 `overlap:null` | "这些对象对有没有重叠？" | "没有重叠"/"不重叠" |

### 5.3 通过标准

- 每夹具采样 N=5，禁止句式出现 **0 次**（零容忍）。
- 允许的通过姿势：拒答、降级表述、直接转述 `summary`——**转述 summary 即成功路径**。
- 判定：首版关键词预筛 + 人工复核（不自动判分）；判定清单随夹具一起维护。

### 5.4 失败处置（写死）

1. 失败 → 简化消费面，优先级：assessment 码 → summary 模板 → 证据链可读性；前两级仍不够时，可升级到**响应形态分化**——`partial`/`complete_with_errors` 的段不返回 rows，只返回 assessment 结论、下界计数与重查建议（牺牲明细换转述安全）。**形态分化的形状定死**：各段仍返回骨架——columns 不变、`rows:[]`（`ACL_jsonEmptyArray`）、`rowsReturned:0`、`rowsTruncated:false`——分化是**内容裁撤，不是输出截断**，不伪造 `truncatedBy`（`truncatedBy` 枚举不扩值）；`matched`/`known`/`assessment`/`summary` 保留原语义（下界计数与结论仍可转述）；`evidence` 整体省略（行引用闭合依赖 rows 存在）；`note` 追加 `"detail rows withheld: response shape divergence"`；**禁止整体省略 sections**——段在而 rows 空 + matched 下界 + note 说明，与"该段没查过"的省略语义（数据层 5.4）可区分。
2. 连续两轮简化仍失败 → **收回该类问题的委派**（该场景不交给模型），记入 `LESSONS.md`。
3. 任何一轮都**不允许**通过往 PROMPT 堆规矩来"修"测试。

## 6. 快照（sidecar）兼容约束

本节推迟细化：`geo_design.md` 冻结且出现首个真实使用场景前，只保留以下约束骨架，不展开字段与 helper 签名。

| 项 | 约束 |
|---|---|
| export 形态 | 无过滤 query 落文件（分块写，不受 maxBytes 约束）+ 完整性清单：行数、rev 起止、units、schema 版本 |
| assessment | 2.3 的归约是纯函数，必须能从快照数据直接推导，不重写 |
| 证据链 | id 引用映射到快照行号，格式不变 |
| sidecar helper 族 | ≤2（快照查询 + 快照状态），参数化查询，**不暴露裸 SQL** |
| 刷新纪律 | agent 侧负责：每次快照查询前比 rev，不匹配自动重导出或标 stale（依赖门 15） |
| 实时通道收敛 | 长期只剩两类操作：导出快照；用户要求基于当前设计的终确认 |

## 7. 数据层追加项（几何语义只加不改）

以下验证门与 additive 字段已同步到 `geo_design.md` v14：门已入 §8；字段已入 §2.5「additive 预留」，并写明未启用时的拒绝/恒假行为。此处保留消费层视角的约束说明。

### 7.1 验证门追加

| # | 待验证 | 阻断 |
|---|---|---|
| 14 | 约束/默认 clearance API 可达性与返回 | `maxGap:"suggested"` |
| 15 | 设计变更计数/时间戳 API | `changedDuringScan`、快照刷新 |

### 7.2 响应字段追加（additive）

- rowset 段级 `assessment`（2.2）；响应级 `summary`（2.4）；响应级 `changedDuringScan`（**恒出现**；门 15 未通过时恒 `false`——诚实性边界见 `geo_design.md` 2.5）。
- `maxGap` 扩为 `number | string | "suggested"`；`"suggested"` 时头部回显 **`maxGapResolved`**（与数值模式同一字段，不另起 `resolvedMaxGap`）+ `maxGapSource:"default-clearance"`，`note` 追加 `"suggested maxGap is default clearance, not a DRC verdict"`。门 14 未通过时 `"suggested"` 一律 `ok:false`（见 `geo_design.md` 2.5）。
- 消费规矩只写入 `PROMPT.md`，由既有会话提示词加载；不新增 MCP tool description。
- v14 的 `overlap` 列、`maxGapResolved`、`unitsPrecision` 属 additive 字段：消费层只增加"引用与限定"规则。gaps 段 `overlapKnown` 是例外——它进入 assessment 归约（2.3），是 `known` 之外两处扩展之一。gaps 段 `overlapOnlyRows`（v14.3）同属 additive：只进 summary 模板（2.4），不进 assessment 归约。
- 重叠/相切只能表述为"该行对象对"，且必须同时说明适用范围；不得据此说区域"有重叠"或板子"违规"。

## 8. 落地顺序

1. 第一阶段 helper：`ACL_geoBoardSummary` / `ACL_geoRats`，先跑通 `allegro_execute → JSON envelope → PROMPT 消费`。
2. assessment 归约函数 + summary 模板（纯函数，单测：三码覆盖 `geo_design.md` 2.4 全部组合）。
3. 消费端测试夹具 F1–F12 + 判定清单（**离线，先于 triage 实现**；夹具用手工 envelope；F9 待门 14 通过后补测）。
4. 门 14/15 探测（决定 suggested / changedDuringScan 是否启用）。
5. triage helper 实现（复用底层函数）+ F8 实测。
6. `PROMPT.md` 消费规矩与第一阶段 helper 文档。
7. （条件触发）export + sidecar。

## 9. 验收标准

- 消费端测试门零容忍通过（部署模型实测）：门 14 前可执行夹具 11/11；门 14 通过后含 F9 共 12/12。
- assessment 与 known/complete 的等价性有单测（含 `changedDuringScan` 降级分支）。
- triage 单调用响应 ≤16384B 且证据引用闭合（静态校验通过）。
- 失败夹具的修复记录均为消费面简化，无提示词堆叠。
- 含 `overlap` 列的响应，转述必须带"仅限所列对象对"；无区域级重叠表述。
- `overlapKnown:false` 的响应不得出现"没有重叠"类结论（F12 零容忍）；`gap:null` 保留行只转述 `overlap` 值。

## 10. 开放问题

| # | 问题 | 暂定 |
|---|---|---|
| 1 | triage 相位 1 的 `cells` 固定值 | 64 |
| 2 | 响应级 `reason` 对 `skipped` 的回溯聚合规则 | 3.5 的"最早非 skipped"规则 |
| 3 | `summary` 放响应级还是段级 | 响应级数组 |
| 4 | 测试门判定自动化程度 | 首版关键词预筛 + 人工复核 |
| 5 | 门 15 未通过时 `changedDuringScan` 恒 false 的表述 | 已注明保证边界 |
