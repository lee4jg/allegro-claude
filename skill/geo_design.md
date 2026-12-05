<!--
SPDX-FileCopyrightText: (C) 2026 Meta Platforms Inc.
SPDX-License-Identifier: Apache-2.0
-->
# ACL_geo -- 空间查询与几何摘要层

**v14.7（v14.6 架构 + §8.1 探针报告回填）**。保留 v12 的返回契约与 v13 的 SKILL helper 暴露层，把**空间检索**从本层移交给 Allegro selection API；本层只做语义加工。间距改用 `axlAirGap` 原生模式，新增受限于对象对的 overlap 判定。v14.6 定死 triage 段级相位完整性与证据链在全部行裁剪路径上的闭合规则。v14.7 回填 §8 全部 21 门的探测实证（8.1）。

## 0. 修订记录

全部修订记录见 `geo_design_history.md`（只增不改）。本文件只保留现行契约。

## 1. 目标与边界

目标：把空间问题变成确定性查询与聚合，模型只读结构化结果，不推断坐标。

**职责切分（本版核心）**：

- **空间检索归 Allegro**：bbox 相交召回由 `axlSetFindFilter` + `axlAddSelectBox`（窗口）或 `axlAddSelectAll`（全板）完成。本层不自建索引、不分桶、不猜候选。
- **本层只做语义加工**：kind 分类、layer 归一/展开、net 归属、单位换算与精度处理、`complete`/`known` 可信度传播、有界输出与稳定排序。
- **不重复实现**：网格检索、bbox 相交判定、最近点计算都交给 Allegro；本层保留的几何代码只用于聚合（中心格归属、长度累加）。

不做：截图 / 渲染 / 视觉模型；DRC 或规则合规判定；跨对象对推广的几何结论。

只读边界（含唯一例外）：

- 不开事务；不开启/推进进度上下文，不调用 `ACL_progressBegin/Tick/End`；仅读取 `ACL_progressCancelled()` 作为可选取消信号（见第 6 节）。
- **例外（必读）**：检索用到的 find filter 与选集是 Allegro 全局状态。每次调用前保存二者，结束或出错时在 `unwindProtect` 中恢复；未恢复即视为实现缺陷（门 19 + 测试 59）。除此之外不得产生任何设计修改。

## 2. 返回契约

所有 `ACL_geo*` helper 返回一个 JSON 对象字符串，由 `ACL_jsonObj` / `ACL_jsonVal` 序列化。

```json
{
  "ok": true,
  "units": "mils",
  "unitsPrecision": 0,
  "retrieval": "selection",
  "bbox": [[0, 0], [100, 50]],
  "match": "bbox",
  "complete": true,
  "reason": null,
  "changedDuringScan": false,
  "scan": {"objects": 18342, "noBbox": 12, "errors": 0, "elapsedMs": 210, "cappedBy": null, "clock": "ms", "objectCap": 20000, "pairCap": null, "timeoutMs": 2000, "limit": 25, "maxBytes": 8192},
  "sections": [
    {
      "type": "rowset",
      "name": "objects",
      "columns": ["kind", "key", "refdes", "pad", "layers", "net", "x", "y", "w", "h", "rot"],
      "rows": [["symbol", "U1", "U1", null, [], null, 12.5, 30.0, 5.0, 4.0, 90]],
      "matched": 812,
      "known": true,
      "rowsReturned": 1,
      "rowsTruncated": false,
      "truncatedBy": null
    },
    {
      "type": "aggregate",
      "name": "counts_by_kind",
      "columns": ["kind", "count"],
      "rows": [["symbol", 812]],
      "rowsReturned": 1,
      "rowsTruncated": false,
      "truncatedBy": null
    }
  ],
  "note": []
}
```

失败：

```json
{"ok": false, "error": "bbox: expected 4 numbers or [[x1,y1],[x2,y2]]"}
```

### 2.1 字段语义（唯一定义）

| 字段 | 语义 |
|---|---|
| `ok` | 查询是否成功。失败时不返回 `sections` |
| `units` | `car(axlDBGetDesignUnits())`，如 `"millimeters"`；**不是**二元列表。所有数值都是 DB 单位 |
| `unitsPrecision` | `cadr(axlDBGetDesignUnits())`，如 `3`；DB 坐标小数位精度。key 坐标按它格式化（见 3.4） |
| `retrieval` | 召回机制标记，按函数取值（封闭枚举）：`query`/`summarize`/`gap` → `"selection"`（Allegro selection API 召回）；`board` → `"design"`（设计对象树枚举；`rats_summary` 段内部另用 rat API——标记描述**主体机制**，不承诺逐段同源）；`rats` → `"rat-api"`；`net` → `"net-api"`（引脚/布线枚举）。非 `"selection"` 表示响应**不是** bbox 相交召回的结果 |
| `match` | 召回口径标记。`"bbox"` 仅表示"bbox 相交召回（由 Allegro 判定）"，**不构成重叠/侵入结论**；逐对重叠只能用 `gap ?overlap t` 断言。取值：`query`/`summarize`/`gap`(bbox 模式) → `"bbox"`；`gap`(refdes 模式)、`net`、`board`、`rats` → **null**（这四种形态不做 bbox 召回，写 `"bbox"` 会误导） |
| `complete` | 召回与聚合是否跑完，且未触发 `objectCap` / `pairCap` / `timeoutMs` / cancel |
| `reason` | `complete:false` 的原因，取值与优先级见 2.3 |
| `scan.objects` | 召回命中并检查过的对象数（Allegro 返回后经 kind/layer/net 过滤）。按函数定口径：`board` = 组件 + 网络 + rat 段的检查总数；`rats` = rat 段数；`net` = 引脚 + cline/path 段（+ 可选 rat 条目）；`gap` = 参与配对的**输入对象数**（bbox 召回或 refdes 枚举、kind/layer/net 过滤后），`objectCap` 对该数判定，逐对象窗口查询产生的候选并集**不**计入。`board` 口径随 rats 可用性变化——不可用时 rat 段不计入（5.5，`note` 已披露），不承诺口径可从响应反拆 |
| `objectCap` / `timeoutMs` 超限 | `query`/`summarize`/`board`/`rats` → **partial**：`complete:false`、`reason` 置位、已有部分照常返回；`gap`/`net` → `ok:false`（截断集合上算间距或长度会给出错误结论）。`board`/`rats` 另加 `note:"board counts are partial"` / `"rats counts are partial"` |
| `scan.noBbox` | 因缺少可用 bbox 被跳过的对象数；不产出行 |
| `scan.outsideCenter` | 仅 `summarize`：bbox 相交但**中心在 bbox 外**的对象数；不计入任何 section（见 5.2） |
| `scan.errors` | 因结构性失败（对象本身读不出来）被跳过的对象数；可选属性失败不算。**单位恒为对象**，gap 的对级失败见 `scan.pairErrors` |
| `scan.pairErrors` | 仅 `gap`：**主调用**（`'enhanced`/默认模式）的单对失败数，不含 `'overlap` 调用（其失败见 `sections[].overlapKnown` 与 note）；置 `gaps.known:false`，不影响 `scan.errors` 与其他段 |
| `scan.elapsedMs` | 墙钟耗时；时钟为秒级时按 `1000` 取整并置 `clock:"s"` |
| `scan.cappedBy` | `null` / `"objects"`（`objectCap` 触发）/ `"pairs"`（`pairCap` 触发，仅 gap） |
| `scan.pairs` | 仅 `gap`：实际测量的对象对数（同网对在配对阶段即被排除，见 5.3 步骤 2），受 `pairCap` 约束 |
| `scan.objectCap` / `scan.pairCap` / `scan.timeoutMs` / `scan.limit` / `scan.maxBytes` | 生效上限回显（`limit` 为各 rowset 统一值）。**不适用的项取 `null`**：`pairCap` 仅 `gap`，其余 helper 为 `null`；`limit` 在 `board`/`summarize`（无 limit 参数）为 `null`——不得填 0 或默认值，`null` 表示该 helper 无此参数，重查判断不依据它。与第 7 节重查指引配套：上限在响应中可核对 |
| `sections[].type` | `"rowset"`（对象清单）或 `"aggregate"`（聚合） |
| `sections[].matched` | 仅 `rowset`。已扫描范围内的匹配计数，具体口径按函数定死（见 2.4 末尾的表）；`known:false` 时是下界 |
| `sections[].known` | 仅 `rowset`。**所属相位** `complete && scan.errors == 0`；`gap` 额外要求 `scan.pairErrors == 0`（见 2.4）。无 `phase` 字段的基础 helper 取响应级 `complete` |
| `sections[].phase` | 仅 triage 的 rowset：`"summarize"` / `"query"` / `"gap"`，指明本段由哪个执行相位产出。基础 helper 无此字段。`sections[].known` 与 assessment 公式中的 `complete` 在 triage 取该相位值，响应级 `complete` 仍表示全部已执行相位完成 |
| `sections[].overlapKnown` | 仅 `?overlap t` 的 `gaps` 段：全部 `'overlap` 调用成功为 `true`，任一失败为 `false`；未开 `?overlap` 时无此字段。**不翻转 `known`**（主调用可信度），经消费层 assessment / summary 披露 |
| `sections[].overlapOnlyRows` | 仅 `?overlap t` 的 `gaps` 段：无条件保留行中不满足 `gap <= maxGapResolved` 的行数，恰为两类（5.3 步骤 4/5）：① `gap > maxGapResolved` 的正值行；② `gap:null` 主调用失败、`'overlap` 成功的保留行。这些行因重叠/相切判定而保留，**不构成间距结论**；**间距结论对数 = `matched` − `overlapOnlyRows`**（消费层模板按此拆分转述，consume 2.4）。计数在过滤后的全集上统计，**不受 `limit` 裁剪影响**——被裁掉的重叠/相切行仍计入 |
| `sections[].rowsReturned` | 该段实际返回行数 |
| `sections[].rowsTruncated` | 该段是否输出不全 |
| `sections[].truncatedBy` | `"limit"` / `"bytes"` / null。`aggregate` 段只可能取 `"bytes"` |
| `bbox` | 头部回显的归一化查询范围：`query`/`summarize`/`gap`(bbox 模式) 回显归一化后的输入 bbox；`gap`(refdes 模式) 与 `net` 为 null；`board` 回显**当前设计 bbox**；`rats` 为 null |
| `maxGapResolved` | 仅 `gap`：单位解析并舍入后的实际阈值，数值与 DB 单位；调用方应引用它而不是原始输入 |
| `scan.clock` | 计时精度标记：`"ms"`（默认）或 `"s"`（时钟仅秒级时；`elapsedMs` 按 1000 取整、`timeoutMs` 取整到秒） |
| `note` | **字符串数组**，每个元素一条独立说明（单位、`cell`/`nx`/`ny`、`per-layer incidence`、`rat query unavailable`、`maxGap rounded to DB precision`、`overlap applies to listed pairs only`、`rotated symbols: N; bbox may overcount`、`length_by_layer truncated; sum is not total length`、`pairs may straddle bbox by up to maxGap` 等）；无说明时为 `[]`。消费方用"是否包含某条"判断，不依赖整体拼接 |

### 2.2 limit / maxBytes

- `limit`：**只限制返回行数，不停止扫描**。默认 25，硬上限 100。只作用于 `rowset`，且对**每个 rowset 各自生效**（如 `net` 的 `pins` 与 `unrouted` 各限 `limit` 行）。
- `maxBytes`：**整个响应**序列化后的字节上限。默认 8192，**minimum 1024**，硬上限 16384。minimum 依据（compact 空骨架实测）：query 约 411B、gap 约 410B、net 两段约 518B、net 三段约 705B、summarize 约 815B——512 会使 `rowsBudget` 为负。`board`/`rats` 的骨架未实测（结构至多 3 段、无 bbox 头），按上表估计不高于 net 三段；门 16/17 的产出项含该骨架实测（§8），通过后回填，在此之前不以其作为 minimum 依据。`scan` 的上限回显字段计入骨架（五项约 +60B）。
- 段预算算法（两阶段，闭合）：

  1. envelope 构造收敛为**单一函数** `ACL_geoBuildEnvelope(op, meta, sectionSpecs, scan, note, maxBytes, @key (extras nil))`：`meta` 显式携带头部字段（`units`、`unitsPrecision`、`retrieval`、`bbox`、`match`、`complete`、`reason`、`maxGapResolved`（仅 `gap`）、`changedDuringScan`），`scan`/`note` 同为显式入参——函数**不读任何全局**，是纯单元 seam。输入 section 骨架与元数据，输出最终 JSON 字符串，内部完成预算分配、填充、整包校验、引用闭合与回滚（含 terminal 分支）。`sectionSpecs` 每项可带可选 `truncateNote`（string）、可选 `assessment`（对象；消费层段级结论码，consume 2.2）与可选 `phase`（triage 段级相位）；函数因 `maxBytes` 裁剪该段时，把该 `truncateNote` 追加到**本地 note 副本**，输入 `note` 不变。`extras` 是响应级附加字段的**有序键值表**（triage 的 `phases`/`evidence`/`summary`，consume 3.3）：键序即序列化序，位置在 `sections` 之后、`note` 之前，**全量计入 `envelopeBytes`**（含其序列化字节）。

  **全部行裁剪统一在 builder 最终化阶段处理**，包括 `limit` 截断、`rowsBudget` 字节裁剪、整包回滚，以及由引用闭合触发的级联删除。裁剪规则：

  - 先裁各段行；`rowsTruncated:true` 的 `truncatedBy` 取实际先触发的 `"limit"` / `"bytes"`。
  - `hotspots` 行被裁 → 删除 `hotspot` 等于该 id 的 evidence 记录，并删除该记录引用的 `gaps` 行与仅属于该热点的 `objects` 行。
  - `objects` 行被裁 → 从 evidence 的 `objects` 删除该 id；删除 `pair` 含该 id 的 evidence `gaps` 项，并删除被删除 `gid` 对应的 `gaps` 行。
  - `gaps` 行被裁 → 从 evidence 的 `gaps` 删除该 `gid` 项。
  - 级联可能继续删除行，重复至不动点；被级联删除行的段同样置 `rowsTruncated:true`，`truncatedBy` 继承最初触发裁剪的值（同一段既有 `limit` 又有 `bytes` 时取 `"limit"`）。
  - 闭合复验（consume 4.3）：`evidence.hotspot` ⊆ 存活 `hotspots` id；`evidence.objects` 与 `gaps.o1/o2` ⊆ 存活 `objects` id；`evidence.gaps.gid` ⊆ 存活 `gaps` id；每个存活 `gaps` 行恰被一条 evidence 记录引用。不满足即拒绝序列化。

  `phases` 不受行裁剪影响。`extras.summary` 视为**基础摘要数组**：builder 在最终行集与 flags 确定后，为每个 `rowsTruncated:true` 的 rowset 追加 `"{name}: 返回行数受 {truncatedBy} 截断，非全部"`；调用方不得预先追加同类句子。这样 `summary` 与最终输出一致，且不依赖调用方预知裁剪结果。输入 `note` 仍不被修改。这是 2.2 全部逻辑的唯一实现点，也是测试 43 的单元 seam。
  2. 构造含全部 section 骨架（name/columns、空 rows）、`extras`（如有）与 `scan`/`note` 等 envelope 固定字段的最小响应，序列化测得 `envelopeBytes`。
  3. `rowsBudget = max(0, floor((maxBytes - envelopeBytes) / sectionCount))`。`envelopeBytes >= maxBytes` 时为 0（此时必然走第 4 步回滚到骨架或 terminal 分支）。每段在此预算内逐行填充，放不下的行丢弃并置 `rowsTruncated:true`、`truncatedBy:"bytes"`。
  4. **硬保证在最后**：填行会增大 `rowsReturned` 等字段，预算内填充后整包仍可能超限。整包序列化若 > `maxBytes`，按段轮流回滚最后一行再重序列化，直到 <= `maxBytes`；被回滚的段置同样 flags。**回滚到全部段 0 行仍超限**（envelope 本身超过 `maxBytes`）→ terminal 分支：`ok:false`，`error:"response envelope exceeds maxBytes"`，不返回 `sections`。

  预算只是分配指导；**"<=" 由第 4 步保证**，除法取整不可能"恰好用完"。测试 5 / 40 断言最终整包 <= `maxBytes`。
- `rowset` 先按 `limit` 取行，再按 `rowsBudget` 裁；`truncatedBy` 取实际先触发的一方。
- `limit` **不产生** `reason`，也不影响 `complete` / `known`。

### 2.3 reason 优先级

`reason` 只表示扫描停止原因，取值 `"timeout"` / `"cancel"` / `"objectCap"` / `"pairCap"`。同时触发时按固定优先级取一个：

```
timeout > cancel > objectCap > pairCap
```

`scan.cappedBy` 与之对应（`"objects"` / `"pairs"`），用于区分是哪一类上限先到。**`gap` 与 `net` 的 `objectCap` 触发时直接 `ok:false`**，所以 `"objects"` 出现在 `query` / `summarize` / `board` / `rats`（后两者为 partial）。`cancel` 指检测到用户 Esc（仅在已有 `ACL_progressActive` 时可能为真，见第 6 节）。输出截断的原因不进 `reason`，只看各 section 的 `truncatedBy`。

### 2.4 三者关系（唯一口径）

- 扫描跑完且 `scan.errors == 0`（`gap` 的 `gaps` 段还需 `scan.pairErrors == 0`）→ `complete:true`、`rowset.known:true`、`matched` 精确。triage 的 `complete` 指该段所属相位（`sections[].phase`）完成；基础 helper 取响应级 `complete`。
- 扫描被打断 → `complete:false`、`known:false`、`matched` 为下界、`reason` 非空。
- 扫描跑完但 `scan.errors > 0` → `complete:true`、**`known:false`**：有对象结构性失败，`matched` 与"没有匹配"的结论都不可信。
- 行被 `limit`/`maxBytes` 裁剪 → `complete` 不变，`rowsTruncated:true`。
- `matched:0` + `known:true` 才能表述"该区域确实没有"。
- `matched:0` + `known:false` 只能表述"已确认的部分没有"。

`known` 的定义：`known = complete && scan.errors == 0`；`gap` 的 `gaps` 段额外要求 `scan.pairErrors == 0`——全部 `axlAirGap` 调用失败时得到 `matched:0` + `known:false`，模型不能据此说"没有间距问题"。`scan.pairErrors` 只把 `gaps` 段打为不可信，不影响其他 rowset 的 `known`。`'overlap` 调用的失败不翻转 `known`，由 `sections[].overlapKnown` 单独承载（2.1）。

**triage 段级相位例外（唯一定义）**：triage 每个 rowset 携带 `phase`。公式中的 `complete` 在该段取 `phases` 中同名相位的 `complete`，不是响应级 `complete`。因此 gap 相位超时只使 `gaps` 段 `known:false`，已完成的 `summarize`/`query` 段（`hotspots`/`objects`）仍 `known:true`；响应级 `complete:false` 仍禁止对整包下全量结论。无 `phase` 字段的基础 helper 继续取响应级 `complete`。

`matched` 口径按函数定死：

| section | matched 含义 |
|---|---|
| `query` 的 `objects` | selection 召回后通过 kinds/layers/nets 过滤的对象数 |
| `gap` 的 `gaps` | **结果对数**：默认 `gap <= maxGapResolved`；`?overlap t` 时为该过滤结果**并上** `overlap ∈ {-1,0}` 的无条件保留行（`gap:null` 与 `gap > maxGapResolved` 两类，计入 `overlapOnlyRows`，见 2.1 与 5.3 步骤 4；候选对数在 `scan.pairs`，两者不同）。`matched` 在**先于 `limit` 裁剪**的全集上计数——被 `limit` 裁掉的行（含重叠/相切保留行）仍计入 `matched`，不因裁剪缩水；输出不全由 `rowsTruncated:true` + `truncatedBy:"limit"` 披露 |
| `net` 的 `pins` | 该网络引脚总数 |
| `net` 的 `unrouted` | rat 条目数（该段被省略时无此字段，见 5.4） |
| `summarize` 的 4 段 | 无 `matched` 字段（`aggregate` 类型） |
| `board` 的 3 段 | 无 `matched`（`aggregate`）；计数口径见 5.5，`components`/`nets`/`rats_summary.*` 分别定义 |
| `rats` 的 `rat_segments` | 已扫描的 rat 连接段数 |
| `rats` 的 `rats_by_net` | 无 `matched`（`aggregate`）；`segments` 为该网络已扫描连接段数 |

### 2.5 additive 预留字段（未启用前必须拒绝或恒假）

消费层需要以下字段，但它们的启用依赖门 14/15。本版**先定义、后启用**，避免"文档说了、契约拒绝"的空档：

| 字段 | 位置 | 未启用时的行为 |
|---|---|---|
| `assessment` | rowset 段级 | 不出现；消费方按四个原始谓词归约 |
| `summary` | 响应级 | 不出现 |
| `changedDuringScan` | 响应级 | **恒 `false`**（门 15 未过时不得声称做了新鲜度检测） |
| `maxGap:"suggested"` | `gap` 输入 | **一律 `ok:false`**，`error:"maxGap 'suggested' requires constraint API (gate 14)"` |
| `maxGapSource` | 头 | 仅 `"suggested"` 启用后出现，取值 `"default-clearance"`；数值模式不出现 |
| `maxGapResolved` | 头 | 已启用（3.1）：单位解析与舍入后的实际阈值；`"suggested"` 启用后同样复用此字段，**不另起 `resolvedMaxGap`** |

启用条件：

- 门 14 通过 → `maxGap:"suggested"` 可用，同时出现 `maxGapSource`，并强制 `note` 含 `"suggested maxGap is default clearance, not a DRC verdict"`。
- 门 15 通过 → `changedDuringScan` 反映真实变更检测；未通过前不得改为 `true`。
- `assessment` / `summary` 属消费层投影，可在纯函数层实现，不需要新验证门；启用时**不得**改变 `complete`/`known`/`matched` 的原始语义。

## 3. 单位、bbox 与锚点

### 3.1 单位

- 输出一律 DB 单位，`units` 取 `car(axlDBGetDesignUnits())`，`unitsPrecision` 取 `cadr(...)`。二者都来自同一个调用，不硬编码。
- 输入数字视为 DB 单位；字符串先 `axlMKSStr2UU` 转 MKS，再 `axlMKS2UU` 转数值，支持 `"0.2mm"` / `"8mil"`。
- 转换结果会被**舍入到 DB 精度**（`axlMKS2UU` 文档明示按 database precision rounding）。因此：
  - `maxGap` 解析后的值必须回显为 `maxGapResolved`，响应实际用它；
  - 解析值与回显值不等时，`note` 追加 `"maxGap rounded to DB precision"`；
  - 精度过低导致舍入后 `maxGapResolved <= 0`（如 3 位精度库上的极小值）→ `ok:false`，`error:"maxGap resolved to non-positive value"`，不退回 0。**该检查在查询期**：舍入结果依赖 `units`/`unitsPrecision`，须访问设计；入口校验只拒输入本身非正或不可解析（测试 45 与 61 的边界）
- `axlMKSStr2UU` 非法格式或溢出返回 `nil` → 直接 `ok:false`，不再设计额外判定（门 3）。
- 不设任何绝对长度的输入默认值。`maxGap` 必填。

### 3.2 bbox 规范形式

规范形式 `((x1 y1) (x2 y2))`，`x1 <= x2`、`y1 <= y2`，DB 单位。

接受 `((x1 y1)(x2 y2))`、`(x1 y1 x2 y2)`、JSON 数组三种；反序自动纠正；缺项、非数字、非有限值报错。

### 3.3 行内坐标与锚点

| kind | x, y | w, h | rot |
|---|---|---|---|
| symbol | 放置原点 | `->bBox` 宽高 | 逆时针角度，未旋转为 0 |
| pin | 引脚中心 | 焊盘 bbox 宽高 | null |
| via | 过孔中心 | **bbox 宽高**（兼容椭圆/矩形焊盘） | null |
| cline | 路径首端点 | 路径 bbox 宽高 | null |
| text | 文本锚点 | bbox 宽高 | null |
| shape | bbox 左下角 | bbox 宽高 | null |

`symbol->xy` 是原点还是中心、`rot` 的符号方向，均以验证门第 5 项实测为准，不符则改本表。

行内 `layers` 恒为**字符串数组**：单层对象也是 1 元素数组，无层信息的对象是空数组，不使用 null。`net` 是单个字符串或 null。`gap` 的 `layer` 例外，见 5.3。

### 3.4 key 与唯一性

行内不出现 dbid。`key` 只用于展示与同次响应内消歧（重复 key 追加 `#n`），**不参与对象去重，不可作为输入**。行内 `kind` 恒为**单数**（`symbol`/`pin`/`via`/`cline`/`text`/`shape`，与 key 格式一致）；输入 `kinds` 参数是复数（`symbols`/`pins`/…），复数→单数按常规映射，不允许第三种形态。

| kind | key 格式 |
|---|---|
| symbol | `refdes` |
| pin | `refdes.pad` |
| via | `via@<x>@<y>@<layer>@<padstack>` |
| cline | `cline@<net>@<x1>,<y1>-<x2>,<y2>@<layer>@<width>` |
| text | `text@<x>@<y>@<layer>` |
| shape | `shape@<net>@<x1>,<y1>-<x2>,<y2>@<layer>` |

同一响应内若仍出现重复 key（例如完全重合的叠孔、同锚点同层文本），按扫描顺序追加 `#1`、`#2` 消歧。

key 中任一可选字段缺失时用 `?` 占位（如 `via@10@20@TOP@?`），不产生尾随分隔符或空串——这与 5.1 的"可选属性缺失"情形对应。

`cline` 行的 `<width>`：`path`/分支可能多段且宽度不一，取**该对象所有段的最大宽度**（与 key 展示口径一致；key 不参与去重，故不需要逐段 key）。宽度缺失时同样用 `?`。

key 里的坐标按 `unitsPrecision` 格式化（`unitsPrecision = cadr(axlDBGetDesignUnits())`，3 位精度即 `"%.3f"`），仅为展示稳定；不硬编码 3。**去重不依赖 key**。`gap` 的配对去重用扫描序号：`(min(seqA,seqB), max(seqA,seqB))`；`net` 长度去重用内部对象句柄（dbid/对象指针，不输出），与浮点格式无关。

需要精确定位对象时：用行内 `x y w h` 回查小 bbox，或用 `refdes`/`pad` 重新查询；不提供 key 反解接口。

## 4. SKILL helper 接口

所有 helper 定义在 `skill/allegro_claude.il` 的空间查询段，agent 通过 `allegro_execute` 直接调用。每个 helper 返回第 2 节的 JSON envelope 字符串；参数由 helper 自身校验，不经过 MCP 转发。

| helper | 用途 | 所属阶段 |
|---|---|---|
| `ACL_geoBoardSummary()` | 整板范围、组件/网络计数与 rats 概览 | 第一阶段 |
| `ACL_geoRats()` | rats 快照，按网络与连接段返回 | 第一阶段 |
| `ACL_geoQueryBox()` | bbox 内对象明细 | 第二阶段 |
| `ACL_geoSummarize()` | bbox 内聚合与密度热点 | 第二阶段 |
| `ACL_geoNet()` | 单网络引脚、长度与可选 rats | 第二阶段 |
| `ACL_geoGap()` | 指定阈值内的对象对间距 | 第三阶段 |

### 4.1 公共调用约定

- 使用 SKILL 命名参数：`ACL_geoRats(?limit 100)`；JSON 对象只作为**结果**，不作为输入信封。
- 公共 helper 在入口调用 `ACL_geoValidateArgs(op, input)`，校验不通过返回 `ok:false` 的 envelope，不进入查询实现。
- `op` 是内部操作名（`query`/`summarize`/`gap`/`net`/`board`/`rats`），不是 MCP tool 名。
- 不存在无 title 推断或默认工具选择；helper 名本身就是选择。
- 参数规则：`limit`(1-100)、`maxBytes`(1024-16384)、`objectCap`/`pairCap`(>=1)、`timeoutMs`(>=100)、`cells`(4-400)、`topN`(1-50)。`objectCap`/`pairCap` **无硬上限**——`>=1` 即合法，超大值的实际约束由 `timeoutMs` 兜底，不另设数值上限。
- 默认值（`limit`/`maxBytes`/`objectCap`/`pairCap`/`timeoutMs` 等）是**初值**，不是承诺：门 18/21 实测耗时 + 运行期调用遥测（helper、参数、耗时、ok、reason 逐次记录）校准后才冻结；校准前不得宣称默认值已经过验证。
- `maxGap` 必须是正有限数字或可解析单位字符串；`"suggested"` 是预留值，门 14 通过前一律 `ok:false`（见 2.5）。`kinds` 按 helper 校验：query/summarize 允许 `symbols`/`pins`/`vias`/`clines`/`shapes`/`texts`，gap 只允许 `pins`/`vias`/`clines`/`shapes`。
- `sameNet`/`includeRats` 必须是布尔；`bbox`/`refdes`/`layers`/`nets`/`kinds` 必须为字符串数组（bbox 按 3.2 规范化）。
- **`layers` 比较规则**：`nil` 或 `[]` 等价于"不过滤"；非空时按字符串**区分大小写相等**匹配，**与顺序无关**，重复元素去重；元素可为层名或 class 名，class 名先展开成层列表再做并集匹配（门 10）。`nets`/`refdes`/`kinds` 同样与顺序无关、去重；`kinds` 不允许空数组（空数组视为非法，避免"什么都不查"的静默空结果）。
- `gap` 的 bbox 与 refdes **形状**二选一：同时提供或都未提供 → `ok:false`（`error:"gap accepts either bbox or refdes, not both"`）。`refdes` 的存在性**不在这里查**——入口校验不访问设计库，存在性属于查询期（5.3）。

### 4.2 `ACL_geoBoardSummary`

```skill
ACL_geoBoardSummary(@key (maxBytes 8192) (objectCap 20000) (timeoutMs 2000))
```

无空间输入参数；内部取得当前设计 bbox 作为头部 `bbox`，无有效板框返回 `ok:false`。

### 4.3 `ACL_geoRats`

```skill
ACL_geoRats(@key (limit 25) (maxBytes 8192) (objectCap 20000) (timeoutMs 2000))
```

无过滤参数，枚举当前设计全部 rats；`matched` 是已扫描的 rat 连接段数。

### 4.4 `ACL_geoQueryBox`

```skill
ACL_geoQueryBox(bbox @key (kinds nil) (layers nil) (nets nil)
  (limit 25) (maxBytes 8192) (objectCap 20000) (timeoutMs 2000))
```

`bbox` 必填；`kinds` 缺省为 `["symbols","pins","vias","clines"]`；`layers`/`nets` 缺省不过滤。

### 4.5 `ACL_geoSummarize`

```skill
ACL_geoSummarize(bbox cells @key (topN 10) (kinds nil) (layers nil)
  (maxBytes 8192) (objectCap 20000) (timeoutMs 2000))
```

`bbox` 与 `cells` 必填；`kinds` 缺省为 `["symbols","pins","vias","clines"]`。

### 4.6 `ACL_geoNet`

```skill
ACL_geoNet(net @key (includeRats false) (limit 25) (maxBytes 8192)
  (objectCap 5000) (timeoutMs 2000))
```

`net` 必填；`includeRats` 缺省 `false`。

### 4.7 `ACL_geoGap`

```skill
ACL_geoGap(maxGap @key (bbox nil) (refdes nil) (kinds nil) (layers nil) (nets nil)
  (sameNet false) (overlap nil) (limit 25) (maxBytes 8192) (objectCap 20000)
  (pairCap 200000) (timeoutMs 3000))
```

`maxGap` 必填，bbox/refdes 通过命名参数二选一；两者都未提供或同时提供均返回 `ok:false`。`kinds` 缺省为 `["pins","vias","clines","shapes"]`。`overlap` 为 `t` 时改用 `'overlap` 模式并填充 `overlap` 列，该列结论仅对返回行成立。

### 4.8 改动点

| 文件 / 位置 | 改动 |
|---|---|
| `skill/allegro_claude.il`（空间查询段新增） | `ACL_geo*` helper、`ACL_geoValidateArgs(op, input)`、`ACL_geoBuildEnvelope(op, ...)` 及共享内部函数 |
| `skill/allegro_claude.il` | 仅加载新 helper 定义；不改 MCP 分发、预览、推断或工具白名单 |
| `skill/PROMPT.md` | 新增 helper 调用规矩与消费约束 |
| `skill/allegro_claude_tests.il` | 测试矩阵 |
| `skill/allegro_mcp.py` | **不改**；继续只暴露通用 `allegro_execute` 等既有工具 |

## 5. 接口

### 5.1 `ACL_geoQueryBox`

输出 section `objects`（rowset），列为：

```
kind, key, refdes, pad, layers, net, x, y, w, h, rot
```

- `kinds` 默认 `["symbols","pins","vias","clines"]`。
- **召回由 Allegro 完成**：按 `kinds` 映射 find filter，`axlAddSelectBox(bbox)` 取相交对象后，再用 `kind`/`layers`/`nets` 做语义过滤。本层不再自己遍历全板求交。
- `layers` 接受层名或 class 名，统一由 `ACL_geoMatchLayer` 解析（class 展开 API 见验证门第 10 项）。
- 行内 `layers` 是字符串数组（3.3）。
- **无 bbox 的对象**（典型是无锚点 text）直接跳过，`scan.noBbox` 加一，不产出 `w/h:null` 的行。
- **可选属性读不到**（symbol 没有 net、via 没有 padstack 之类）留 null，计入正常返回，不进 `scan.*`；层属性缺失是例外，`layers` 仍为 `[]`，不使用 null（见 3.3）。
- **结构性失败**（对象本身读不出来）跳过并累加 `scan.errors`。
- `note` 数组追加一条 `"rotated symbols: N; bbox may overcount"`；N 为本次召回中 `rot != 0` 的器件数，N=0 不追加。

枚举实现注意（来自 `LESSONS.md` 与 SPB24.10 文档）：

- `axlDBGetDesign()->components` 才有元件，`comps` 恒为空；`->pins` 恒 nil、`->vias` 不存在。
- **pins / vias 必须走 selection API**（`axlSetFindFilter` + `axlAddSelectAll` / `axlAddSelectBox`），不能从 design dbid 直接取列表。
- 已布线的 trace 在 `branch->children` 里 `objType` 是 `"path"`，不是 `"cline"`；行内 `kind`/`key` 一律按 `cline` 口径输出。但 trace 的空间召回同样走 selection，`"CLINES"` find filter 认的是 UI 语义，返回对象再按 `path`/`cline` 归一——这是门 18 的核心验证项。

### 5.2 `ACL_geoSummarize`

输出 4 个 aggregate section，列固定：

| section | columns |
|---|---|
| `counts_by_kind` | `kind`, `count` |
| `counts_by_layer` | `layer`, `count` |
| `grid` | `ix`, `iy`, `count` |
| `hotspots` | `x`, `y`, `count`, `kind` |

口径（定死）：

- `kinds` 默认 `["symbols","pins","vias","clines"]`，与 `query` 一致。
- **召回由 Allegro 完成**：`axlAddSelectBox(bbox)` 取相交对象；栅格只是**聚合结构**，不承担检索职责。
- **中心判定先于一切统计，且只作用于相交召回集**：对候选做中心判定。中心取**对象自身 `bBox` 的中点** `((bx1+bx2)/2, (by1+by2)/2)`，不用行内 `x/y`（symbol 的 `x/y` 是放置原点，不是几何中心）。中心在 bbox 外（闭区间判定 `x1 <= cx <= x2 && y1 <= cy <= y2` 不成立；边界算在内）的候选不计入任何 section，累加 `scan.outsideCenter`。**完全不相交的对象不属于候选集，不匹配也不计 `outsideCenter`**。
- **对象守恒（披露等式）**：`Σ counts_by_kind.count + scan.outsideCenter + scan.noBbox + scan.errors == scan.objects`——`counts_by_kind` 每对象恰计一次（kind 封闭），中心在外 / 无 bbox / 读取失败的对象不进任何 section，由对应计数字段承载。`complete:true` 时精确成立；partial 按已扫描范围成立。测试 35 断言。
- **栅格贡献按对象中心格计，一个对象只计 1 次**。长 cline 只落中心格，不按覆盖格放大。
- `counts_by_layer` 对多层对象**每层各计一次**，因此各层之和可大于（中心在区域内的）对象总数；`note` 数组追加 `"per-layer incidence"`。
- `grid` 只返回非空格（稀疏）；`hotspots` 取 `grid` 中 count 最高的 `topN` 格，`kind` 为该格出现最多的对象类型，输出**单数形式**（与 3.4 行内 kind 一致，如 `via`）。
- **平票规则（保证可重复）**：入选 topN 时格 count 平票按 `(ix, iy)` 升序；`kind` 平票按**单数形态**字典序。
- `hotspots` 的 `x y` 是**格中心**：`x = x1 + (ix + 0.5) * cell`，`y = y1 + (iy + 0.5) * cell`；**clamp 除外**——公式值超出 bbox 时夹回边界（`x = min(x, x2)`、`y = min(y, y2)`），此时 `x == x2`（或 `y == y2`）而不再是格中心。`ix == nx-1` 时公式值可越过 `x2`，如 `w=100, h=10, cells=400` 得 `cell≈1.581`、`nx=64`、`ix=63`，公式值 `≈ x1+100.40 > x2`；y 轴同理（`ny=7`，末行 `y1+10.28 > y2`），两轴独立 clamp。`grid` 的 `ix/iy` 由对象中心直接算出：`ix = floor((cx - x1) / cell)`。中心恰在右/上边界的对象（闭区间内的唯一越界特例）索引夹到 `nx-1`/`ny-1`，仅影响测度为零的边界线，不改变密度分布。
- `cell` 推导（定死，保证返回值就是实际使用的值）：

  ```
  cell = max(sqrt(w*h / cells), w/64, h/64)
  nx = max(1, ceil(w / cell))
  ny = max(1, ceil(h / cell))
  ```

  退化 bbox（`w == 0` 或 `h == 0`）：`cell = max(w, h) / 64`；两者都为 0 时 `cell = 1`，`nx = ny = 1`。**退化维度的热点坐标取边界值**：`w == 0` 时该格 `x = x1`，`h == 0` 时 `y = y1`（格中心公式在零宽维度上会落到区域外）。`cell`、`nx`、`ny` 三者作为一条 `"cell=...; nx=...; ny=..."` 追加到 `note` 数组。
- 4 个 aggregate 段只受 `maxBytes` 的段预算约束（可能 `truncatedBy:"bytes"`），不受 `limit` 约束。
- 只报相对热点，不下密度结论。

### 5.3 `ACL_geoGap`

输出 section `gaps`（rowset）：

```
gap, overlap, kind1, key1, kind2, key2, layer, x1, y1, x2, y2
```

列定义（定死）：

- `gap`、`(x1,y1)/(x2,y2)` 与 `layer` **来自同一次 `axlAirGap` 主调用**：优先 `'enhanced`，一次取回 `airGap` / `location1` / `location2` / `layer1` / `layer2` / `isEtch`。只有在门 1 证明 `'enhanced` 不可用时才退回默认模式（`((x1 y1) (x2 y2) dist)`）——坐标与 `gap` 仍来自该次主调用；此时 `layer` 取**两对象层属性的交集**（层属性在召回时已得，属性访问不是 API 调用）：恰一层取之，多层或无层为 null；`note` 标注 `"gap: default mode"`。`?overlap t` 时的 `'overlap` 调用是**额外的独立调用**，只产出 `overlap` 列，不改变也不回填这三者（见 5.3 步骤 3）。**每对调用次数定死：至多 2 次**——主调用 1 次（`'enhanced` 或默认模式），`?overlap t` 时 `'overlap` 再 1 次；v14.5 的默认模式“取层调用”系把层属性读取误计为 API 调用，本版更正。
- 完全删除"API 不带坐标 → 自己算 bbox 最近点"的分支与逐轴 tie-break 算法：坐标不再是本层产物。若两种模式都不给坐标，坐标列置 null 并在 `note` 标明，绝不退回 bbox 近似。
- `layer`（`'enhanced` 路径）取 `layer1`；单值字符串。**不再遍历共享层、不再多次调用取最小**。`layer1 != layer2` 时取 `layer1`，并在 `note` 追加 `"gap crosses layers: <layer1> -> <layer2>"`。
- `overlap` 列：`-1` 重叠、`0` 相切、`1` 分离；**仅在 `?overlap t` 时填充**，否则为 null。来源是 `'overlap` 模式，不是本层几何判断。
- 段名 `gaps` 为**保留段名**：消费层 assessment 以段名识别本段（consume 2.3）；任何承载 gap 行集的响应（含 triage 的同名段）沿用此名，改名即契约破坏。

### overlap 的产品边界（写死）

- 结论**只对该行对象对成立**，不推广到邻域、区域或全板。
- 每次 `?overlap t` 调用都在 `note` 追加 `"overlap applies to listed pairs only"`。
- `'overlap` 依赖实际几何，且文档承认未填充 shape 按填充处理的近似——因此不得据此形成规则合规结论（如"满足间距规范"）。
- 未开启 `?overlap` 时，`match:"bbox"` 仍不得被解读为重叠或侵入（PROMPT 规矩不变）。
- `?overlap t` 且 `gaps` 段 `overlapKnown:false` 时，`overlap:null` 是**未判定**，不是“没有重叠”；`gap:null` 保留行只转述 `overlap` 值，不得延伸出区域级结论。

输入对象集合：

- `bbox`：窗口检索；`refdes`：指定元件及其引脚。
- `refdes` 中任一元件在设计内不存在 → `ok:false`（与网络不存在的口径一致：命名实体不存在即错误，不返回空段，避免"查无此件"被误读为"无间距问题"），`error` 列出未找到的 refdes。
- `kinds` 默认 `["pins","vias","clines","shapes"]`；不含 `symbols`（元件级间距需用引脚）。
- `maxGap` 必填，按 3.1 解析并舍入，回显 `maxGapResolved`。
- `sameNet` 默认 `false`；`nets` 只过滤参与比较的对象，两者独立。`sameNet` 语义**不随 bbox/refdes 模式变化**——refdes 模式下同网引脚对（如连接器的多个 GND 引脚）在 `sameNet:false` 时同样排除；refdes 模式且 `sameNet:false` 时 `note` 恒追加 `"refdes mode: same-net pins excluded"`（`sameNet:t` 不追加）。
- **不再接受 `keys` 输入**，避免 key 歧义。

算法（检索外包，本层只做配对与语义加工）：

1. **召回**：对集合内每个对象，用其 `bBox` 外扩 `maxGapResolved` 作为窗口，调用 `axlAddSelectBox` 取相交对象（find filter 按 `kinds` 映射）；若门 18 实测该 API 为覆盖语义（多次调用不累积），按**手动累积**实现——每次调用结果并入本地候选集，下一次调用前 `axlClearSelect` 清空，不依赖 API 自带累积。窗口相交即候选，bbox 判定由 Allegro 完成。**输入对象集**（过滤后）在发起逐对象窗口查询**之前**判定 `objectCap`：超限即 `ok:false`，`error:"objectCap exceeded: <N> > <cap>"`（N 为实际输入对象数——`ok:false` 路径无 scan 回显，计数只能在 error 中给出），不在截断集合上算间距；`objectCap` 保护的是步骤 2 起的配对/测量开销，步骤 1 的 bbox 召回是单次 selection 调用、代价归 Allegro；`scan.objects` 记该输入对象数，候选并集不单独计数。bbox 模式下 `note` 恒追加 `"pairs may straddle bbox by up to maxGap"`——窗口按 `maxGapResolved` 外扩，边界附近对象的配对可越过输入 bbox（测试 69）。
2. **配对去重**：候选对按扫描序号 `(min(seqA,seqB), max(seqA,seqB))` 去重、排除自身对；`sameNet:false`（默认）时同网对在此阶段即排除——按对象 net 属性判定，不发起 `axlAirGap` 测量、不消耗 `pairCap`；过滤后的唯一候选对数超 `pairCap` 时停止，置 `reason:"pairCap"`、`scan.cappedBy:"pairs"`，`scan.pairs` 记过滤后实际测量的对数。长对象不再有专用通道——窗口查询对任意跨度对象同样成立。步骤 2 起的全部机制以**输入对象集**为唯一入口：该集合通常由步骤 1 召回产生，也可由调用方**显式提供**（triage 的 gap 相位直接传入相位 2 已确定的对象列表，consume 3.4）——显式提供时跳过步骤 1，`objectCap` 判定与 `scan.objects` 口径不变。该入口只存在于内部函数层；公开 helper（4.7）不暴露。
3. **真实间距**：对每个唯一候选对调用一次 `axlAirGap(item1 item2)`，优先 `'enhanced` 模式一次取回 `gap`、两个测距点与层；`'enhanced` 不可用才退回默认模式（见上）。`?overlap t` 时**额外**调用一次 `'overlap` 模式取 `overlap` 列——每对调用次数按列定义的上限定死（主调用 1 次；`?overlap t` +1，至多 2 次），主调用的 `gap`/坐标/层不因 `?overlap` 改变。`'overlap` 调用失败时该行 `overlap:null`，`note` 追加 `"overlap incomplete: N pair(s)"`（N 为失败对数），并置 `gaps` 段 `overlapKnown:false`（2.1）；**不计入** `scan.pairErrors`（该计数仅指主调用失败）。门 20 若证明 `'overlap` 模式同时返回距离/坐标/层，可简化为单次调用；证明之前以两次为准。
4. **过滤与排序**：保留 `gap <= maxGapResolved`（`?overlap t` 时同时保留 `gap <= 0` 的重叠/相切对）；按 `(gap, seqA, seqB)` 升序取前 `limit` 行。`?overlap t` 时 `overlap ∈ {-1,0}` 的行**不参与该过滤，无条件保留**——不论 `gap` 为 null 还是正值超阈值：`'overlap` 依实际几何，主调用 `gap` 为正的重叠/相切对存在于跨层、弧线、未填充 shape 等情形，不得因 `gap > maxGapResolved` 丢弃（这类行计入 `overlapOnlyRows`，2.1）。排序时保留行（`gap:null` 与 `gap > maxGapResolved` 的重叠/相切行）整体居末，其内按 `(seqA, seqB)` 稳定排序，同样参与 `limit` 竞争；被 `limit` 裁掉的重叠/相切行使 `note` 追加 `"overlap rows cut by limit: N"`（N 为被裁的 `overlap ∈ {-1,0}` 行数），提示调用方提高 `limit` 重查。
5. **失败**：单对主调用（`'enhanced`/默认模式）返回 nil 或报错时累加 `scan.pairErrors`，行去留按 `'overlap` 调用结果决定——`?overlap t` 且 `'overlap` 成功返回 `-1`/`0` 时**保留该行**：`gap`/坐标/`layer` 置 null、`overlap` 列有效、计入 `matched`；`'overlap` 失败、返回 `1` 或未开 `?overlap` 时跳过该行。`pairErrors > 0` 时 `gaps.known = false`，不影响 `scan.errors` 的对象口径；保留的 `gap:null` 行即步骤 4 的无条件保留行（计入 `overlapOnlyRows`）。
6. **副作用**：整个流程包在 find filter / 选集保存-恢复中（第 6 节），异常路径同样恢复。
7. 内部取对象**不复用** `ACL_geoQueryBox` 的 `limit`。
8. 逐对象窗口查询的开销随输入对象数**线性**增长：大集合下默认 `timeoutMs:3000` 可能触发 `ok:false, reason:"timeout"`，属正常限流而非缺陷。调用方应缩小 `bbox`/`kinds` 或提高 `timeoutMs` 后重试；门 18 的单次调用耗时数据用于校准该预期。

### 5.4 `ACL_geoNet`

输出最多 3 段：`pins`(rowset)、`length_by_layer`(aggregate)、`unrouted`(rowset，见下方省略规则)。

```
pins:            refdes, pad, layers, x, y
length_by_layer: layer, length
unrouted:        from_refdes, from_pad, to_refdes, to_pad
```

- 网络不存在 → `ok:false`（不返回空段）。
- `includeRats` 默认 `false`。**`unrouted` 段只在确实执行了 rat 查询时才出现在 `sections` 里**：
  - `includeRats:false` → 省略 `unrouted`，不加 note（调用方主动选择）。
  - `includeRats:true` 但 rat API 不可用 → 同样省略 `unrouted`，`note` 数组加一条 `"rat query unavailable"`。
  - 空段会被模型误读为"0 个未布线"，所以任何"没查"的情况都**不返回该段**，而不是返回空 rows。
- `limit` 对 `pins` 与 `unrouted` **各自生效**，两段的 `rowsReturned` 都 <= `limit`。
- `objectCap` 统计本网络枚举到的 pins、去重后的 cline/path 段（`includeRats:true` 时 rat 条目也计入）；超限 → `ok:false`，`error:"objectCap exceeded for net <name> (<N> > <cap>)"`（N 为实际计数——`ok:false` 路径无 scan 回显），不返回 `sections`。
- 长度口径：**去重后的 cline/path 中心线长度之和**（已布线 trace 的 `objType` 是 `"path"`，与 `"cline"` 一并认），arc 按弧长；按 3.4 的内部对象句柄去重（不按 key）；分支各计。
- 本版 **不做** teardrop / testpoint 排除（无已验证属性），排除项推迟到验证门第 13 项确认后再加。
- `length_by_layer` 之和等于总长度；**层归属按段**——同一对象的跨层段按各段自身层属性分记多层，无层属性的段归 `layer:"?"` 一行；各层（含 `"?"`）之和 == 总长的闭合等式不变。每层各自去重。**该等式仅在 `length_by_layer.rowsTruncated:false` 时成立**。该段 sectionSpec 设 `truncateNote:"length_by_layer truncated; sum is not total length"`；被 `maxBytes` 裁剪时由 `ACL_geoBuildEnvelope` 自动追加，调用方不回写。

### 5.5 `ACL_geoBoardSummary`

第一阶段接口。只读当前设计，返回 2–3 个 aggregate section（rats 不可用时为 2 个）。

| section | columns | 口径 |
|---|---|---|
| `board` | `x1,y1,x2,y2,width,height,components,nets` | 单行；当前设计 bbox 与组件/网络枚举计数 |
| `components_by_side` | `side,count` | `top`/`bottom`/`other` 三行；按已确认放置侧归类，无法判定归 `other`，不重复计数 |
| `rats_summary` | `nets,segments` | 单行；至少包含一个 rat 连接段的网络数、rat 连接段总数 |

约束：

- `components` 包含枚举到的全部组件对象；`top + bottom + other == components` 必须成立。**侧属性读取失败的组件归 `other`，同时计入 `scan.errors`**——保证等式与错误披露同时成立；未放置或无法判定侧同样归 `other`。
- `nets` 是枚举到的网络对象总数，不按是否有引脚筛选。
- `rats_summary.nets` 是**存在 rats 的网络数**，不是“未完成网络数”；`segments` 是 rat 连接段数，不等于逻辑连接缺口数。
- **rats 枚举不可用时省略 `rats_summary` 段**（不返回空行），`note` 追加 `"rats unavailable"`；此时 `ACL_geoBoardSummary` 仍正常返回，门 17 只对 `ACL_geoRats` 硬阻断。该情况下 rat 段未检查、不计入 `scan.objects`——未检查的对象不进任何口径。
- 枚举未完成或存在 `scan.errors > 0` 时，计数只反映可靠扫描部分，`note` 追加 `"board counts are partial"`；前者同时置 `complete:false`。
- 任一结构属性读取失败按对象计入 `scan.errors`，不静默漏计；当前设计无有效 bbox 返回 `ok:false`。
- 不提供封装分布、密度或规则结论；这些留给后续独立摘要。

### 5.6 `ACL_geoRats`

第一阶段接口。返回 rats 快照，**不返回“未布线/已完成”认证**。两个 section：

| section | type | columns |
|---|---|---|
| `rat_segments` | rowset | `net,from_refdes,from_pad,to_refdes,to_pad,layers` |
| `rats_by_net` | aggregate | `net,segments` |

口径：

- 一行 `rat_segments` 对应一个枚举到的 rat 连接段；`matched` 是已扫描的连接段数。
- `rats_by_net.segments` 是该网络已扫描连接段数；行序为 **`segments` 降序，平票按 `net` 字典序升序**，保证可复现。
- `rat_segments` 按 `(net, from_refdes, from_pad, to_refdes, to_pad, layers)` 稳定排序；末位 `layers` 为数组时按**逐元素字典序**比较（短前缀在前）；端点属性缺失留 null，层缺失为 `[]`；六键全等时按**枚举序号**升序（终极 tie-break，全等行序确定）。
- `limit` 只限制 `rat_segments` 返回行数，不限制 `rats_by_net`，也不停止扫描；aggregate 只受字节预算约束。
- `rat_segments.rowsTruncated:true` 时不得把返回列表当成全部 rats；网络计数以 `rats_by_net` 与 `complete` 为准。
- rats 枚举 API 不可用时不返回空的 `rat_segments`，直接 `ok:false`，`error:"rat enumeration unavailable"`。
- 枚举中途触发 `objectCap`/`timeoutMs`/cancel 时为 **partial**：`ok:true`、`complete:false`、`reason` 置位，`note` 追加 `"rats counts are partial"`；已返回的 `rat_segments` 与 `rats_by_net` 在已扫描范围内自洽。
- 存在 rats 不证明网络未完成，没有 rats 也不证明满足全部电气规则；本 helper 不做连通性或 DRC 判定。

## 6. 实现约束

| 项 | 约束 |
|---|---|
| 只读 | 不开事务；不调用 `ACL_progressBegin/Tick/End` |
| 检索 | 空间召回统一走 `axlSetFindFilter` + `axlAddSelectBox` / `axlAddSelectAll`；本层不得自建索引或自己遍历全板求交 |
| 选集副作用 | 调用前保存 find filter 与当前选集，结束时在 `unwindProtect` 中恢复；异常路径同样恢复。未恢复即缺陷（门 19 / 测试 59） |
| 取消 | `ACL_progressCancelled()` 无活动进度时恒 nil（`allegro_claude.il:1094`）。独立调用只把它当附加信号，计时靠自己 |
| 超时 | 每 **64** 个对象检查一次墙钟（固定常量 `ACL_geoTimeCheckEvery`）。时钟分辨率由验证门第 7 项确定；若只有秒级，`timeoutMs` 向上取整到整秒，`scan.clock` 置 `"s"` |
| 属性访问 | 每个 `->xxx` 用 `errset` 兜底：可选属性失败留 null，结构性失败计入 `scan.errors`。**例外**：层相关属性缺失不走 null，按 5.1 统一填 `layers:[]` |
| 错误 | 参数错误 `ok:false`，不抛 SKILL 错误 |
| 缓存 | 无 |
| 序列化 | 只用字符串 / 数字 / `t` / nil；symbol 先转字符串，`ACL_jsonVal` 无 symbol 分支。**空数组必须用 `ACL_jsonEmptyArray` 哨兵**（nil 会被 `ACL_jsonVal` 序列化成 `null`，见 `allegro_claude.il:202`）——`note:[]`、`layers:[]` 都走哨兵 |
| 输出体积 | `rowset` 受 `limit` + 段预算约束；`aggregate` 只受段预算约束（见 2.2） |

## 7. PROMPT.md 接入

- 空间判断只能来自 `ACL_geo*` helper 返回，不许估坐标、不许描述"看起来"。
- agent 通过既有 `allegro_execute` 直接调用 helper；不新增、也不推断 MCP 工具。
- 顺序：需要全局情况时先 `ACL_geoBoardSummary` / `ACL_geoRats`；区域分析用 `ACL_geoSummarize` 定位 → `ACL_geoQueryBox` 拿对象 → `ACL_geoGap` 精确化。
- rats 只表述为“发现存在 rats 的快照”，不得说网络“已布完/未布完”或“符合规范”。
- `summarize` 必须带 `cells`，`gap` 必须带 `maxGap`；两者都没有默认值，缺了直接失败。
- `complete:false` 只能表述"部分结果"：区域类 helper 应收窄 bbox 重查；`board`/`rats` 无 bbox 参数，应重查或明确披露"计数为部分"，不得声称收窄范围。重查时允许提高对应 `objectCap`/`timeoutMs`（上限在响应中回显，可核对）。`objectCap` 触发的 `ok:false`（`gap`/`net`）无 scan 回显，实际计数在 `error` 字符串中（`<N> > <cap>`），重查时据它设定新值。
- `known:false` 时无论原因（超时 / cap / `scan.errors` / `pairErrors`），都不得下"没有"类结论；`scan.errors > 0` 要向用户披露有对象读取失败。
- `gap` 的 `scan.pairErrors > 0` 时必须注明"部分对象对未完成间距测量"，不得表述"无间距问题"。
- `net` 无 `unrouted` 段或 `note` 含 `"rat query unavailable"` 时，不得声称"0 个未布线"，只能表述"未查询"。
- `match:"bbox"` 只表示 bbox 相交召回，不得据此声称重叠或侵入；`match:null` 表示该调用不做 bbox 召回，连"相交"也不能推断。只有 `ACL_geoGap(... ?overlap t)` 返回的 `overlap` 列可以描述该**行内对象对**的重叠/相切，且必须同时说明"仅限所列对象对"。
- `?overlap t` 且 `gaps` 段 `overlapKnown:false` 时：`overlap:null` 是**未判定**，不得说“没有重叠/不重叠”；`gap:null` 保留行只转述 `overlap` 值，不得延伸。
- `maxGapResolved` 与 `units`/`unitsPrecision` 一起引用；不要复述原始输入阈值。
- `hotspots` 是相对密度，不是违规。
- `rowsTruncated:true` 时不得说"只有这些"。

## 8. 验证门（实现前必须完成）

每项用一条最小 `allegro_execute` 探测，结果记入 `skill/LESSONS.md`。执行形态：**全部门收敛为单个可重跑的 SKILL 探针脚本**，逐门打印原始返回，汇总 JSON 报告落盘并随版本归档；默认值校准与门 18 回退决策以该报告为唯一依据，不以一次性交互观察为准。

| # | 待验证 | 探测方式 | 阻断 |
|---|---|---|---|
| 1 | `axlAirGap` 三种模式 | `'enhanced` 打印 `airGap/location1/location2/layer1/layer2/isEtch`；默认模式打印三元组，确认是否可作降级；`'overlap` 对重叠/相切对打印 `-1`/`0` | `gap`（坐标、层、overlap 列） |
| 2 | `axlDBGetDesignUnits()` 返回值域 | 打印完整返回，确认是否 `("millimeters" 3)` 二元列表 | 单位与精度 |
| 3 | `axlMKSStr2UU` / `axlMKS2UU` 合法与非法输入 | `"0.2mm"` 两条链路各打印；再测 `"abc"`、`"0mm"`、极小值，确认 nil 与舍入行为 | 单位解析与 `maxGapResolved` |
| 4 | `axlPinsOfNet` 的 mode、网络枚举与长度来源 | 多引脚网络两种 mode 各打印一次，并核对网络枚举 count | `net`、板级网络计数 |
| 5 | `symbol->xy` 原点/中心；`->rotation` 符号方向；旋转后 `->bBox` 是否外接矩形 | 取一个旋转 45 度器件打印三值 | 3.3 锚点表 |
| 6 | `axlGeoIsBoxOverlap` 的边界包含性与适用形状 | 两个相切 bbox；再对弧线/圆角 padstack 各测一次 | 本层保留的 bbox 判定（**不再用于召回**，召回归门 18） |
| 7 | `stringToTime(getCurrentTime())` 与 `cputime()` 的毫秒分辨率 | 连续两次取差，打印 | 超时精度 |
| 8 | `axlGeoGetBBox` 的入参与返回 | 两个点构造 bbox | bbox 归一 |
| 9 | 对象枚举入口 | components 走 `axlDBGetDesign()->components`；**pins/vias 走 selection API**；各打印 count 与 UI 比对 | 全部函数 |
| 10 | layer class 展开 API | 用一个 class 名展开成层列表 | `layers` 过滤 |
| 11 | `axlAirGap` 对 shape/pour 的行为 | 铜皮与相邻 cline 测一次 | `gap` 默认 kinds |
| 12 | `axlAirGap` 跨层行为 | 不同层对象对测一次 | `gap` 的 `layer` 语义 |
| 13 | teardrop / testpoint 可识别属性 | 查找泪滴与测试点对象的属性 | `net` 是否加排除（**不阻断发布**：未找到就先不加排除，相应 `note` 无须声明） |
| 14 | 约束/默认 clearance API 可达性与返回 | 读取默认规则并核对网络对/层相关参数 | `maxGap:"suggested"`（不阻断基础 helper） |
| 15 | 设计变更计数/时间戳 API | 读取 rev，执行一次测试修改后再次读取 | `changedDuringScan`、快照刷新（不阻断基础 helper） |
| 16 | 当前设计 bbox、组件放置侧、网络与 rats 属性枚举 | 打印 bbox、组件总数及 top/bottom/other 分组，与 UI 计数比对；**不探测封装分布**（本版不提供，见 5.5）；**产出：`board` 的 compact 空骨架实测字节数（含 5 项上限回显），回填 2.2 minimum 依据** | `board` |
| 17 | rats 枚举入口、连接段与端点属性 | 对含已知 rat 的网络打印原始对象、段数、端点 refdes/pad 与层；**产出：`rats` 的 compact 空骨架实测字节数，回填 2.2** | `ACL_geoRats`；`ACL_geoBoardSummary` 仅降级省略 `rats_summary` |
| 18 | **`axlAddSelectBox` 召回覆盖率** | symbols/pins/vias/clines(`path`)/shapes/texts 六类各构造已知窗口，比对 selection 结果与 UI 或手工枚举；重点验多段 path 任一段命中、padstack 铜面命中；另取单次 `axlAddSelectBox` 耗时样本（连续 100–1000 次、视机器负载，均值仅作 gap 逐对象窗口查询 `timeoutMs` 校准的**参考数据**，不构成通过判据）；**累积/清空语义**：连续两次同窗口查询，验证选集是累加还是覆盖、`axlClearSelect` 是否完全复位——**探测仍记录实际语义**；覆盖语义不触发回退，5.3 步骤 1 按手动累积实现（结果并入本地候选集 + 每次调用前清空选集） | `query`/`summarize`/`gap` 全部 |
| 19 | **selection 状态可保存/恢复** | 记录 filter 与选集 → 调用 → 比对恢复后完全一致；再在异常路径触发一次 | 全部 helper |
| 20 | `axlAirGap` `'overlap` 语义边界 | 重叠、相切、分离、未填充 shape 各测一次 | `?overlap t` |
| 21 | `axlAirGap` 单对失败返回形态 | 构造非法对象对，确认返回 nil 还是抛错 | `scan.pairErrors` |

按函数绑定的前置门（该行的门全部通过才能写该函数）：

| 函数 | 前置门 |
|---|---|
| 全部 | 2, 3, 7, 8, 9, 18, 19 |
| `ACL_geoBoardSummary` | 4, 16（门 17 仅影响 `rats_summary` 段是否可提供） |
| `ACL_geoRats` | 17 |
| `ACL_geoQueryBox` | 5, 6, 10 |
| `ACL_geoSummarize` | 5, 10 |
| `ACL_geoGap` | 1, 10, 11, 12, 20, 21 |
| `ACL_geoNet` | 4, 13 |

第 2、3、7、8、9、18、19 项是全局硬阻断：未通过不写任何实现。**门 18 是 v14 的架构前提**——以下条件任一触发，该 kind 的召回退回 `axlAddSelectAll` + 本层过滤，并在文档标注例外，不允许静默降级：覆盖不佳、逐对象窗口查询性能不达标（判据定死：探针报告的单次 `axlAddSelectBox` 耗时均值 × 输入对象数 > 该 helper 的 `timeoutMs` 初值——`gap` 为 3000ms；以探针报告为唯一依据，不按一次性观察判定）。回退路径中的 bbox 相交是 O(1) 算术判定，只承担"减法过滤"，不构成自建空间索引，不违反第 6 节的本意。

### 8.1 探针报告回填（v14.7）

唯一依据：`skill/probe_reports/gates_v14.7_20261204_133448.json`（21 门全部 errset 干净；板卡 v1_allgroups.brd uprev 副本：1283 nets / 6413 pins / 6909 vias / 2679 clines / 140 shapes / 813 symbols / 1944 components，mils 单位）。逐项实证已写入 `skill/LESSONS.md`（v14.7 探针批次）。判定如下：

| # | 判定 | 关键证据与契约影响 |
|---|---|---|
| 1 | 通过（overlap 对的返回值未测得） | default / `'enhanced`（不带层）/ `'overlap` / 层名单用均返回 `((x1 y1) (x2 y2) gap)` 三元组；层名 + `'enhanced` 返回属性表（`airgap/location1/location2/layer1/layer2/isEtch` 齐全）。板卡无真实重叠对象对，重叠对的 `'overlap` 值未测得——实现按"重叠对返回值以运行期实测为准"处理，不写死 -1/0 |
| 2 | 通过 | `axlDBGetDesignUnits()` → `("mils" 2 100)`，三元素（单位/精度/换算基数），非猜测的二元 |
| 3 | 通过 | `axlMKSStr2UU` 返回**字符串**（"7.87 MIL"），`axlMKS2UU` 返回数值（7.87）——单位解析固定用 `axlMKS2UU`；`"0.0001mm"` 舍入为 0，极小值有精度损失，`maxGapResolved` 下限检查保持在查询期 |
| 4 | 通过 | `nil`/`t`/`'connected`/`'unconnected` 四种 mode 对已连通网络返回同一列表（GND 2885 pin）；网络名字符串形式等价 |
| 5 | 通过 | 放置属性在 **SYMBOL 对象**上：`rotation`=180.0、`mirrorType`="NO"、`type`="PACKAGE"、`refdes`="D25"；`design->components` 条目的 `rotation` 全 nil（500 样本）——3.3 锚点表的属性读取路径定死走 SYMBOLS selection，不走 `design->components` |
| 6 | 通过 | 相切/相含/部分交/反序角全为 t（**边界包含**），仅真分离为 nil——bbox 相交判定按边界包含语义实现，`match:"bbox"` 结论措辞已排除"侵入"推断，无需改 |
| 7 | 通过（毫秒假设证伪） | SKILL 时钟为 **1 秒粒度**（`cputime`/`stringToTime` 均 fixnum 秒）；3M 次 `while` 循环 ≈ 5 CPU 秒（≈60 万次/秒）。`timeoutMs` 无法以毫秒精度在 SKILL 内计时——超时检查降级为**扫描步进预算**（对象/对计数与迭代计数），报告中不再承诺毫秒级超时精度；`timeoutMs` 初值仅作外部看门狗门限与预算换算参数 |
| 8 | 通过 | 反序角自动归一；单点退化为 `((x y) (x y))`；对象 dbid 入参在 errset 内报错——对象 bbox 一律走 `obj->bBox` |
| 9 | 通过 | components 走 `design->components`（1944）；pins/vias/clines/shapes/symbols 走 selection（6413/6909/2679/140/813）；TEXT 过滤选择 0 但 `design->text` 非空（文本对象来源定死走 `design->text`）；`TEXTS` 关键字被拒，唯一合法形式为 `TEXT` |
| 10 | 部分通过（类名展开待补） | `axlIsLayer`/`axlLayerGet` 仅接受 **"class/subclass"** 全形式（裸类名全 nil）；子类对象属性齐备（`color pattern isEtch name … type userDefined` 共 15 键）；`axlDBGetLayerType` 仅接受叠层子类名（`"TOP"`→`"CONDUCTOR"`）。类名→子类列表展开未实现，候选 API `axlGetXSection()`（返回叠层全表）——`layers` 过滤的类展开待补探针后再冻结 |
| 11 | 通过 | ETCH/TOP 铜皮 vs cline 五种模式均返回三元组（gap 3101.12 mil 样本）；BOARD GEOMETRY 轮廓 shape 与 cline 返回 nil——`gap` 默认 kinds 不受影响，shape 样本按 `car(parseString(shape->layer "/")) == "ETCH"` 口径取 |
| 12 | 部分通过（显式跨层对未测） | `via->layer`/`pin->layer` 为 nil（via 层走 `startEnd`），`shape->layer` 可用（"ETCH/TOP"）；跨层对象对的显式探针待补，`gap` 的 `layer` 列按 v14.6 口径（共享层交集）不变 |
| 13 | 通过（不排除） | via/pin 的 `testPoint` 属性存在、样本上为 nil；`isTestpoint`/`isTestPoint` 均 nil 不报错；`axlDBControl("teardrop")` nil。板卡无泪滴/测试点样本——按 §8 原文不加排除，`note` 无须声明 |
| 14 | 通过 | `axlCNSGetSpacing('DEFAULT "TOP" 'line_line)` → 3.5（mils），大小写敏感（`"default"` nil）；`(nil nil nil)` 返回约束类型目录。`maxGap:"suggested"` 可实现 |
| 15 | 通过（机制修正） | `design->rev`/`revCount`/`changeCount` 全 nil——SKILL 侧无可见变更计数器。`changedDuringScan` **不得**依赖 rev 计数器：实现改为快照内容对比或显式标注"变更检测不可用"；不阻断基础 helper（§8 原口径） |
| 16 | 部分通过（骨架字节待测） | bbox/组件数/网络数核对一致；`isMirrored` 恒 nil（800 样本），top/bottom 分组改按 `mirrorType`（"NO"/其他值）；`board` 的 compact 空骨架字节数待 `ACL_geoBuildEnvelope` 后回填 2.2 |
| 17 | 部分通过（rats 入口待补） | branch 结构验证（branch dbid，`(objType parent net children prop)`，children 为连通成员）；全板 1283 网全部单 branch，`->branches` 不是 ratsnest 分裂指示；RATSNESTS 过滤被接受但选择 0。rats 枚举入口待补探针（候选：branch children 连通性分析 / rat 专用 API）；`rats` 骨架字节待测 |
| 18 | 通过 | **累积语义证实**：同窗口两次 `axlAddSelectBox` 不清空得 1+2=3——v14.6 "手动累积 + 每次调用前清空" 实现正确，回退条件保持两项（覆盖不佳 + 性能不达标）。性能样本：全板 bbox 窗口 select ≈ 0.95 s/次（20 次 19 CPU s），小窗口 200 次 ≈ 0 s——`gap` 的 `timeoutMs` 3000ms 初值按此校准（全板窗口 ~200x 于小窗口，预算换算见门 7 降级口径） |
| 19 | 通过 | 选集经 `axlAddSelectObject` 恢复后集合全等；filter 的 `enabled`/`onButtons` 均为**增量**（恢复必须以 `NOALL` 前缀开头，否则扰动项残留——VIAS 实证）；errset 捕获异常后选集保持 |
| 20 | 通过 | 同网非重叠对五种模式一致（35.0 三元组）；同对象对 nil；未填充 shape 板卡无样本，`?overlap t` 的 `overlapKnown:false` 路径保持 |
| 21 | 通过 | 非法参数（nil/net/text/comp 入参）一律返回 nil **不抛错**——`scan.pairErrors` 把"合法对象对返回 nil"计为该对失败，与非法输入同形态、不可区分，符合 v14.6 预案 |

三项待补探针（`axlGetXSection` 类展开、跨层对象对、rats 枚举入口）与两项待测骨架字节（门 16/17，依赖 `ACL_geoBuildEnvelope`）不解除任何函数的绑定门：`query`/`summarize` 的 `layers` 类展开在补测前按"仅接受显式 class/subclass 名"降级实现并在 `note` 披露；`ACL_geoRats` 在补测前保持 v14.6 的"rat 不可用则整体省略"路径。

## 9. 测试矩阵

| # | 场景 | 断言 |
|---|---|---|
| 1 | bbox 三种输入 | 归一后相等 |
| 2 | bbox 反序 | 自动纠正，不报错 |
| 3 | 空区域 | `ok:true`、`matched:0`、`complete:true`、`known:true`、`note == []`（数组非 `null`，走 `ACL_jsonEmptyArray`） |
| 4 | `limit` 截断 | `rowsReturned==limit`、`rowsTruncated:true`、`truncatedBy:"limit"`、`complete:true`、`known:true` |
| 5 | `maxBytes` 截断 | **整个响应**序列化长度 <= `maxBytes`；被裁段 `truncatedBy:"bytes"` |
| 6 | 超时 | `complete:false`、`reason:"timeout"`、`known:false` |
| 7 | `query` 的 `objectCap` | `complete:false`、`reason:"objectCap"`、`scan.cappedBy:"objects"` |
| 8 | reason 优先级 | `query` 同时触发 timeout 与 objectCap 时取 `"timeout"` |
| 9 | 非法 bbox | `ok:false`，后续调用正常 |
| 10 | aggregate section 字段 | 不含 `matched`/`known`，含 `rowsReturned`/`truncatedBy` |
| 11 | mm 板 | `units` 为 mm 系，`"0.2mm"` 与数值等价 |
| 12 | mil 板 | 换算比例正确 |
| 13 | 旋转 45 度器件 | `rot==45`，bbox 为外接矩形，`match:"bbox"` |
| 14 | 多层 via | `layers` 为数组且覆盖跨层，`gap` 的 `layer` 为单值 |
| 15 | 无 bbox 的 text | 不产出行，`scan.noBbox` 增加，`scan.errors` 不变 |
| 16 | 同网 vs 异网 | `sameNet:false` 不报同网对（配对阶段按 net 属性排除，不发起 `axlAirGap`、不消耗 `pairCap`、不计入 `scan.pairs`）；`true` 才报 |
| 17 | layer class 过滤 | 返回 class 展开后的层 |
| 18 | 间距精度 | 事务内建两个**不同 net** 矩形，**x 区间分离、y 区间部分重叠**（如 A `[0,1]×[0,10]`、B `[1.2,2.2]×[4,5]`，间距 0.2），断言 `gap` 0.2（容差内）；坐标直接取 `axlAirGap` 返回的两个测距点，断言 `axlDistance` 两点 ≈ `gap`，**不比对程序自算的最近点**；结束回滚 |
| 19 | 重复对去重 | 三对象同窗口召回，返回对不重复；坐标浮点格式不影响去重 |
| 20 | key 唯一性 | 叠孔/同锚点文本在响应内带 `#n` 后缀，无重复 |
| 21 | 长对象召回完备 | 超长 cline 与距其 `0.5×maxGap` 的 via——两者 bbox 不相交——必须出现在 `gaps`；两条平行长 cline 相距 `<= maxGap` 同理。窗口外扩 `maxGap` 后由 selection 召回，不再有格数上限 |
| 22 | 栅格中心口径 | 长 cline 只贡献中心格 1 次 |
| 23 | `cells` 推导 | 维度 <= 64x64，`note` 数组包含 `cell`/`nx`/`ny` 条目，与实现一致 |
| 24 | dbid 不泄漏 | 全量返回不含 dbid 形态 |
| 25 | net 不存在 | `ok:false` |
| 26 | net 长度 | `length_by_layer.rowsTruncated:false` 时，各层之和等于总长；`path` 与 `cline` 都计入。被裁剪时等式不成立（见 5.4） |
| 27 | `includeRats` 默认 | 缺省时 `sections` 里**没有** `unrouted` 段，无误导性空段 |
| 28 | helper 直接调用 | 分别通过 `allegro_execute` 调用 `ACL_geoQueryBox(bbox)`、`ACL_geoSummarize(bbox cells)`、`ACL_geoGap(maxGap bbox)`、`ACL_geoNet(net)`，全部按具名 helper 执行，无工具推断 |
| 29 | helper 入口校验 | `ACL_geoSummarize(nil 64)`、`ACL_geoGap("0.2mm")`、`ACL_geoNet(nil)` 直接返回 `ok:false`，且**不抛 SKILL 元数/类型错误**（位置参数个数与 §4 签名一致）；无需 title 或宿主 schema |
| 30 | aggregate 的 `maxBytes` | 小预算下 `grid` 被裁且 `truncatedBy:"bytes"`，`counts_by_kind` 仍有行 |
| 31 | `objectCap` / `pairCap` 分离 | 对象未超限但对数超限 → `reason:"pairCap"`、`cappedBy:"pairs"` |
| 32 | 可选属性 null | symbol 无 net、pin 无 layer 仍返回行：`net` 为 null、`layers` 为 `[]`（数组非 null），`scan.noBbox`/`errors` 不变 |
| 33 | 退化 bbox | `w==0` 或 `h==0` 不崩，`nx/ny` 为 1 或按公式，`cell` 非 0 |
| 34 | hotspots 锚点 | `x/y` **等于格中心，clamp 除外**（溢出格被夹到边界、此时不等于格中心）；退化维度取边界值（`w==0` 时 `x==x1`），全部落在 `[x1,x2]`/`[y1,y2]` 内。**末列越界构形**：`w=100, h=10, cells=400` 时断言 clamp 后全部落在 `[x1,x2]`/`[y1,y2]` 内 |
| 35 | 中心在 bbox 外 | 相交但中心在外的对象不进 grid/counts，`scan.outsideCenter` 增加；守恒等式 `Σ counts_by_kind.count + outsideCenter + noBbox + errors == scan.objects`（complete:true 时精确） |
| 36 | rat 查询三种结果 | 不可用：无 `unrouted` 段，`note` 包含 `"rat query unavailable"`；可用且 0 条：`unrouted` 存在、`matched:0`、`known:true`；有条目：行数 = matched |
| 37 | net 的 `limit` | `pins` 与 `unrouted` 各自 <= `limit`，一段截断不影响另一段 |
| 38 | 候选对受 `pairCap` 约束 | 唯一候选对按序号对去重、排除自身；`scan.pairs` 计唯一候选对，小 `pairCap` 下触发 `reason:"pairCap"` |
| 39 | hotspots 平票 | 构造 count 平票的格与 kind，两次调用输出完全一致（kind 单数形态字典序 / `(ix,iy)` 升序）；`hotspots` 行的 `kind` 为单数（如 `via`） |
| 40 | `maxBytes` 闭合 | `maxBytes:1024`（minimum）下响应完整可解析、整包 <= `maxBytes`、`rowsBudget` 不为负；被裁段 flags 正确 |
| 41 | errors 与 known | 构造结构性失败使 `scan.errors > 0`：`complete:true` 但 `known:false`，不得表述"确实没有" |
| 42 | gap 的 `pairErrors` | 主调用单对失败进 `scan.pairErrors`，`scan.errors` 不变；`?overlap t` 且 `'overlap` 成功（`-1`/`0`）时保留 `gap:null` 行（`overlap` 有效、计入 `matched` 与 `overlapOnlyRows`），`'overlap` 失败或返回 `1` 时跳过；全部对失败且无保留行时 `matched:0` 且 **`gaps.known:false`**，不得表述"没有间距问题" |
| 43 | builder 裁剪/回滚与证据闭合（单元级） | 经 `ACL_geoBuildEnvelope(...)` 注入超长骨架/note 元素，断言 `ok:false`、`error:"response envelope exceeds maxBytes"`、无 `sections`；无需 MCP 黑盒层。分别注入：① `limit` 裁 `gaps` 行；② `limit` 裁 `objects` 行使其从 evidence 消失并连带删除 pair 含该 id 的 `gaps` 行；③ `limit` 裁 `hotspots` 行使其 evidence 记录、gaps 行、专属 objects 行消失；④ 用 `maxBytes` 触发同一套级联。每次断言 evidence 与存活行闭合（无悬空 hotspot/object/gid，每个存活 gaps 行恰被引用一次）、所有被级联删除行的段 `rowsTruncated:true` 且 `truncatedBy` 继承触发值、`extras.summary` 已按最终 flags 追加截断句 |
| 44 | `outsideCenter` 候选集 | 同时构造"相交但中心在外"与"完全不相交"两类对象：只有前者计入 `scan.outsideCenter` |
| 45 | 入口校验（**不访问设计库**） | `maxBytes < 1024`、`limit > 100`、非法 `kinds` 枚举、`gap` 带非允许 `kinds`（如 `symbols`/`texts`）、`gap` 缺 `maxGap`、`maxGap` 为不可解析字符串、`maxGap` 为 0 / 负数 / `"0mm"`、`bbox` 形状非法、`sameNet` 为字符串、`topN > 50`、`gap` 同时缺 bbox 和 refdes、**`gap` 同时给 bbox 和 refdes**、**`layers` 含非字符串元素**、**`maxGap:"suggested"`（门 14 未启用时）**：全部 `ok:false`，error 指明字段，且均不触发 DB 查询 |
| 45b | refdes 存在性（查询期） | `ACL_geoGap` 传入设计内不存在的 refdes：入口校验通过，查询期返回 `ok:false` 并列出未找到的 refdes；不得在 `ACL_geoValidateArgs` 中实现 |
| 46 | gap 与坐标同源 | 非矩形对象（弧线 cline）与旋转 45 度器件的**引脚/焊盘**（gap 默认 kinds 不含 symbols）：`gap`、两个测距点与 `layer` 均来自同一次 `'enhanced` 调用，`axlDistance` 两点 ≈ `gap`（容差内）；本层不得用 bbox 最近点重算或替换 |
| 47 | net 的 `objectCap` | 构造 pins + trace + rat 条目总数超过 `objectCap`：`ok:false`、error 指明 `objectCap` 且含实际计数（`objectCap exceeded for net <name> (<N> > <cap>)`）、无 `sections`、无 `reason` |
| 48 | 长度截断 note | `maxBytes` 使 `length_by_layer.rowsTruncated:true`：`note` 包含 `length_by_layer truncated; sum is not total length`；调用方传入的 `note` 未被修改；`rowsTruncated:false` 时 `note` **不含**该截断句（负向断言，防 truncateNote 误挂） |
| 49 | net 长度去重 | 同一 path/cline 从两条枚举路径出现，按内部对象句柄去重后长度只计一次；`key` 不参与去重 |
| 50 | 板级计数 | `board` 为单行；`width/height` 与 bbox 一致；`components/nets` 与独立枚举 count 一致 |
| 51 | 组件侧分组 | `top + bottom + other == components`；未放置或未知侧只归 `other`，不重复计数 |
| 52 | rats 概览 | **前提：`BoardSummary` 与 `Rats` 均 `complete:true`，且 `rat_segments.rowsTruncated:false`。** 满足时 `rats_summary.nets` 等于 `rats_by_net` 的网络数，`segments` 等于各网络段数之和，且与独立枚举一致；前提不满足时不断言该等式 |
| 53 | rats 不冒充连通性 | 存在 rat 时仍只报告快照；返回中不含“已布完/未布完/合规”结论字段 |
| 54 | rats 截断 | `limit` 只裁 `rat_segments`；`rats_by_net` 不被 limit 截断，`rat_segments.rowsTruncated:true` |
| 55 | rats API 不可用 | 返回 `ok:false`、`error:"rat enumeration unavailable"`，不返回空的 `rat_segments` |
| 56 | 板级部分扫描 | 三条分支各自断言计数不冒充全量：① 注入 timeout → `complete:false`、`reason:"timeout"`；② 注入结构性失败 → `scan.errors > 0`、`known:false`；③ **注入小 `objectCap` → partial（`ok:true`、`complete:false`、`reason:"objectCap"`、`scan.cappedBy:"objects"`）**。三种情况 `note` 均含 `"board counts are partial"` |
| 57 | MCP 零改动 | 调用 geo helper 前后 `md5(allegro_mcp.py)` 不变，`TOOLS` 条数与内容不变，无新增 MCP tool 或 ACP 推断分支 |
| 58 | selection 召回口径 | `query` 的结果集与同窗口的 `axlAddSelectBox` 手工调用一致；kind/layer/net 过滤只做减法，不引入新对象 |
| 59 | selection 状态复原 | 调用前后 find filter 与用户选集逐项相等；超时与异常路径各验一次 |
| 60 | units 与精度 | 头 `units` 为字符串（非列表），`unitsPrecision` 为整数；key 坐标小数位等于 `unitsPrecision` |
| 61 | maxGap 舍入 | `"0.05mm"` 在 3 位精度库上：`maxGapResolved` 为实际使用值，发生舍入时 `note` 含 `"maxGap rounded to DB precision"`；舍入后 <= 0 时 `ok:false`（查询期检查，`error:"maxGap resolved to non-positive value"`；入口只拒输入本身非正，见 3.1 与测试 45 的边界） |
| 62 | overlap 列 | `?overlap t` 时重叠对 `overlap:-1`、相切 `0`、分离 `1`；`note` 含 `"overlap applies to listed pairs only"`；未开启时该列为 null；`'overlap` 单独调用失败时该行 `overlap:null`、`note` 含 `overlap incomplete`、`gaps` 段 `overlapKnown:false`、`scan.pairErrors` 不变；分离对（`overlap:1`）仅当 `gap <= maxGapResolved` 时出现；`'overlap` 判重叠/相切（`-1`/`0`）而主调用 `gap > maxGapResolved` 的行无条件保留、计入 `matched` 与 `overlapOnlyRows`；`gap:null` 保留行仅限 `overlap` 为 `-1`/`0`；被 `limit` 裁掉的重叠/相切行使 `note` 含 `"overlap rows cut by limit: N"` |
| 63 | overlap 不外推 | `?overlap t` 返回的结论只出现在 `gaps` 行；响应中无区域级或全板级重叠断言字段 |
| 64 | 跨层 gap | `'enhanced` 的 `layer1 != layer2` 时 `layer` 取 `layer1`，`note` 含 `"gap crosses layers"`；每对调用次数按 5.3 列定义上限断言：主调用 1 次（`'enhanced` 或默认模式），`?overlap t` 时 +1，至多 2 次；默认模式 `layer` 取两对象层属性交集（恰一层取之，多层/无层为 null） |
| 65 | rats 部分扫描 | 小 `objectCap` 下 `ACL_geoRats` 返回 partial（`ok:true`、`complete:false`、`reason:"objectCap"`），`note` 含 `"rats counts are partial"`；`rat_segments` 行数与 `rats_by_net.segments` 之和在已扫描范围内自洽 |
| 66 | match 覆盖率 | `query`/`summarize`/`gap`(bbox) 的 `match == "bbox"`；`gap`(refdes)、`net`、`board`、`rats` 的 `match == null` |
| 67 | 数组参数比较规则 | `layers`/`nets`/`kinds` 顺序无关、重复元素去重；`layers: []` 等价不过滤；`kinds: []` 返回 `ok:false`；`layers` 大小写敏感 |
| 68 | retrieval 枚举 | 逐 helper 断言：`query`/`summarize`/`gap` → `"selection"`；`board` → `"design"`；`rats` → `"rat-api"`；`net` → `"net-api"`（2.1 封闭枚举） |
| 69 | bbox 跨界披露 | gap bbox 模式 `note` 恒含 `"pairs may straddle bbox by up to maxGap"`；构造跨界配对（bbox 内对象与其 `maxGap` 内、bbox 外的邻居）验证该对仍被召回 |

测试 18 必须给两个矩形分配不同 net，否则默认 `sameNet:false` 会跳过，断言失真。

## 10. 落地顺序

1. 全局硬阻断门 2/3/7/8/9/18/19；**门 18 未过不得开写任何召回逻辑**。门的执行形态为单探针脚本（§8），报告落盘归档。
2. 检索适配层：find filter 映射 + 窗口查询 + 选集 save/restore（门 18/19 的落地）。
3. bbox / 单位归一 + envelope 序列化（纯函数，先测）。
4. **第一刀：`ACL_geoBoardSummary`（门 4/16；门 17 仅决定 `rats_summary` 段是否可提供）+ `ACL_geoRats`（门 17）**；一次跑通 helper → PROMPT → 测试 → agent 调用。
5. `ACL_geoQueryBox`（门 5/6/10）。
6. `ACL_geoSummarize`（门 5/10）。
7. `ACL_geoNet`（门 4）。
8. `ACL_geoGap`（门 1/10/11/12/20/21）。
9. 可选 triage helper、消费端测试与快照/sidecar。

第 4 步只承诺板级数据和 rats 快照；第 8 步后才具备指定阈值的几何间距查询。`clearance < rule` 的规则判定不在本方案内。

## 11. 验收标准

- 空间问题只能引用 `ACL_geo*` helper 的结构化结果；返回可一次解析。
- `complete:false` 或 `known:false` 的回答必须重查或降级表述；`scan.errors` / `scan.pairErrors` 非零时必须披露"部分对象/对象对未完成"。
- 返回无 dbid；`units` 为字符串（非列表），`unitsPrecision` 与 key 小数位一致。
- 全板 `summarize` 2 秒内返回或明确 `reason:"timeout"`。
- 全部 helper 通过既有 `allegro_execute` 可调用；`allegro_mcp.py` 与 MCP 工具清单零改动。
- **每次调用后 find filter 与用户选集复原**；不满足即视为发布阻断。
- **召回统一来自 selection API**；无自建网格、无自建空间索引、无 L∞ 箱距实现、无对全板对象的几何遍历求交——门 18 回退路径是唯一例外，必须按 §8 显式标注。
- `limit` 与 `maxBytes` 的截断在同一响应里可被区分（`truncatedBy`）。
- `query` / `summarize` 的 `objectCap`、`gap` 的 `pairCap` 触发时，`reason` 与 `scan.cappedBy` 能对应到具体是哪一类上限；`gap` / `net` 的 `objectCap` 必须是 `ok:false`，不得伪装成部分结果。
- `gap`、坐标列与 `layer` 全部来自 `axlAirGap` 同一次主调用（`'enhanced` 路径）；默认模式（门 1 触发）的坐标与 `gap` 仍来自主调用，`layer` 取两对象层属性交集（属性访问不是 API 调用），`note` 标注 `"gap: default mode"`；每对至多 2 次调用（主调用 + 可选 `'overlap`）；本层不重算几何。
- `?overlap t` 的结论只出现在 `gaps` 行，且必带 `"overlap applies to listed pairs only"`；响应不含区域级重叠断言。
- **端到端黄金问答**：5–10 条真实设计上的真实问题，每条附关键事实集合；全部 helper 实现后、发布前逐条执行，回答必须命中全部关键事实且无禁止句式。题目与事实清单随 `skill/LESSONS.md` 维护。
