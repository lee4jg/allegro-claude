# ACL_geo 设计文档评审意见

评审对象：`geo_design.md` v14.4、`geo_consume.md` v0.3.4、`geo_design_history.md`
评审日期：2026-12-04

分级：**P0** = 契约自相矛盾/会导致实现错误；**P1** = 逻辑漏洞或边界未闭合；**P2** = 表述/一致性问题。

---

## P0 — 必须修，否则实现必然出错

### P0-1 `ACL_geoGap` 的 `scan.objects` 与 `objectCap` 判定时机存在竞态

`geo_design.md` 5.3 步骤 1 写：

> **输入对象集**（过滤后）在发起逐对象窗口查询**之前**判定 `objectCap`：超限即 `ok:false`

但"输入对象集"本身来自 bbox 召回（`axlAddSelectBox`），而召回结果要经过 kind/layer/net 过滤才成为"输入对象集"。问题在于：

- bbox 召回可能返回远超 `objectCap` 的对象（比如全板窗口），此时**召回本身已经付出了 O(n) 的代价**，`objectCap` 只是事后拒绝，起不到保护作用。
- 文档 2.1 说 `scan.objects` 对 gap 是"参与配对的输入对象数"，但 `ok:false` 时不返回 `sections`，也不返回 `scan`——**调用方拿不到"到底超了多少"的信息**，无法决定是缩小 bbox 还是提高 cap。

**建议**：`ok:false` 的 `objectCap` 分支至少回显 `scan.objects` 实际值（或 error 字符串里带上数字），否则第 7 节"重查时允许提高对应 objectCap"这条指引无法执行。

### P0-2 `?overlap t` 时 `matched` 的口径与 `limit` 裁剪互相打架

5.3 步骤 4：

> `?overlap t` 时 `overlap ∈ {-1,0}` 的行**不参与该过滤，无条件保留**……排序时保留行整体居末……同样参与 `limit` 竞争

2.1 的 `matched` 定义：

> `gap` 的 `gaps`：**结果对数**：默认 `gap <= maxGapResolved`；`?overlap t` 时为该过滤结果**并上** `overlap ∈ {-1,0}` 的无条件保留行

矛盾点：`matched` 是"过滤后的结果对数"，但保留行**参与 limit 竞争且可能被裁掉**。那么：

- 被 `limit` 裁掉的保留行，算不算进 `matched`？
- 如果算，`matched` 就大于 `rowsReturned`，且 `note` 里还有 `"overlap rows cut by limit: N"`——但 `matched` 里包含了这些被裁的行，语义上"matched"通常被理解为"匹配到的总数"，这没问题；**但 `known` 的定义是 `complete && errors==0`，而 `matched` 在 `known:false` 时是"下界"**。这里 `matched` 既不是精确值也不是下界，是"过滤后总数（含被裁）"，与 2.4 的"`matched` 为下界"表述冲突。

**建议**：明确 `matched` 在 `?overlap t` 时是否包含被 `limit` 裁掉的保留行，并在 2.4 的"下界"表述里加例外。

### P0-3 `overlapOnlyRows` 与 `matched` 的减法关系未定义

2.1：

> `sections[].overlapOnlyRows`：`overlap ∈ {-1,0}` 且不满足 `gap <= maxGapResolved`（含 `gap:null` 保留行）的行数

消费层 2.4 模板：

> `matched` 含这类保留行，不得被整体转述为间距对数

那么"真正的间距对数" = `matched - overlapOnlyRows`。但文档**从未明确写出这个等式**，也没说 `overlapOnlyRows` 是否受 `limit` 裁剪影响（它统计的是"行数"，是过滤后的全集还是返回的行？）。

**建议**：在 2.1 明确 `overlapOnlyRows` 是**过滤后全集**的计数（不受 limit 影响），并写出 `间距对数 = matched - overlapOnlyRows` 这个等式，供消费层直接使用。

### P0-4 `ACL_geoBuildEnvelope` 的 `sectionSpecs` 与 `truncateNote` 回写机制有歧义

2.2 步骤 1：

> `sectionSpecs` 每项可带可选 `truncateNote`（string）；函数因 `maxBytes` 裁剪该段时，把该字符串追加到**本地 note 副本**，输入 `note` 不变。

但 5.4 说：

> 该段 sectionSpec 设 `truncateNote:"length_by_layer truncated; sum is not total length"`；被 `maxBytes` 裁剪时由 `ACL_geoBuildEnvelope` 自动追加，调用方不回写。

问题：`truncateNote` 是**无条件追加**还是**仅当该段被裁剪时追加**？2.2 说"因 maxBytes 裁剪该段时"，5.4 说"被 maxBytes 裁剪时"——两处一致，是条件追加。但**测试 48 的断言**是：

> `maxBytes` 使 `length_by_layer.rowsTruncated:true`：`note` 包含 `length_by_layer truncated; sum is not total length`

这里只测了"被裁剪"的正向分支，**没测"未被裁剪时不追加"的负向分支**。如果实现写成无条件追加，测试 48 依然通过，但契约被破坏（未截断时 note 里出现"sum is not total length"是误导）。

**建议**：测试 48 补一条负向断言：`rowsTruncated:false` 时 `note` **不含**该字符串。

### P0-5 `changedDuringScan` 恒 `false` 与 assessment 的 `partial` 归约冲突

数据层 2.5：

> `changedDuringScan`：**恒 `false`**（门 15 未过时不得声称做了新鲜度检测）

消费层 2.3：

> `partial : complete == false || changedDuringScan == true`

门 15 未过时 `changedDuringScan` 恒 `false`，所以 `partial` 只能由 `complete:false` 触发——这没问题。但消费层 2.3 又说：

> assessment 相对 `known` 有**两处扩展**：`changedDuringScan:true` 强制降级为 `partial`

**这个扩展在门 15 通过前是死代码**。文档没有说明"门 15 未过时，这条扩展分支不可达"，实现者可能误以为需要处理这个分支，或者误以为 `changedDuringScan` 会真的变 `true`。

**建议**：在消费层 2.3 加一句"门 15 未通过时该分支不可达，`changedDuringScan` 恒 `false`"，与数据层 2.5 对齐。

---

## P1 — 逻辑漏洞或边界未闭合

### P1-1 `axlAddSelectBox` 的"累积/覆盖"语义是架构级风险，但门 18 的判定标准不够硬

门 18 要求验证：

> **累积/清空语义**：连续两次同窗口查询，验证选集是累加还是覆盖、`axlClearSelect` 是否完全复位——不累积则 5.3 步骤 1 的候选并集不成立，直接触发回退

但 5.3 步骤 1 的算法是：

> 对集合内每个对象，用其 `bBox` 外扩 `maxGapResolved` 作为窗口，调用 `axlAddSelectBox` 取相交对象

如果 `axlAddSelectBox` 是**覆盖**语义（每次调用清空上次结果），那么"候选并集"根本不成立——每次窗口查询只能拿到当前窗口的结果，需要**手动累积**到本地集合。文档说"不累积则触发回退"，但**回退路径是什么？** 门 18 的回退条件是"该 kind 的召回退回 `axlAddSelectAll` + 本层过滤"，但 `axlAddSelectAll` 是全板枚举，对 gap 的逐对象窗口查询来说，**全板枚举 + 本层 bbox 相交判定**是 O(n²) 的，性能上不可接受。

**建议**：明确"覆盖语义"下的正确做法是**手动累积**（每次 `axlAddSelectBox` 后把结果并入本地集合，再 `axlClearSelect`），而不是回退到全板枚举。回退条件应该只针对"覆盖不佳"（召回漏对象），不针对"覆盖语义"（这是可以手动处理的）。

### P1-2 `axlAirGap` 的 `'enhanced` 模式不可用时的降级路径，坐标来源未闭合

5.3 列定义：

> `gap`、`(x1,y1)/(x2,y2)` 与 `layer` **来自同一次 `axlAirGap` 调用**：优先 `'enhanced`……只有在门 1 证明 `'enhanced` 不可用时才退回默认模式（`((x1 y1) (x2 y2) dist)`），并此时才需要第二次调用取层

但默认模式返回的是 `((x1 y1) (x2 y2) dist)`——**这个三元组里已经有坐标了**，为什么还需要"第二次调用取层"？文档说"并此时才需要第二次调用取层"，但没说第二次调用用什么模式、返回什么。

**建议**：明确降级路径的完整调用序列。如果默认模式已含坐标，那"第二次调用取层"是多余的；如果默认模式不含坐标（与括号里的描述矛盾），那 5.3 的"坐标列置 null"分支才成立。**当前描述自相矛盾**。

### P1-3 `ACL_geoNet` 的 `objectCap` 与 `ok:false` 的 `scan` 回显缺失

5.4：

> `objectCap` 统计本网络枚举到的 pins、去重后的 cline/path 段（`includeRats:true` 时 rat 条目也计入）；超限 → `ok:false`，`error:"objectCap exceeded for net <name>"`

与 P0-1 同类问题：`ok:false` 时不返回 `scan`，调用方不知道实际枚举了多少对象。error 字符串里只有网络名，没有数字。

**建议**：error 字符串带上实际计数，如 `"objectCap exceeded for net GND (52341 > 5000)"`。

### P1-4 `summarize` 的 `outsideCenter` 与 `matched` 的关系未定义

5.2：

> 中心在 bbox 外……的候选不计入任何 section，累加 `scan.outsideCenter`

但 `summarize` 的 4 个 section 都是 `aggregate` 类型，**没有 `matched` 字段**（2.4 明确说"`summarize` 的 4 段：无 `matched` 字段"）。那么：

- `counts_by_kind` 的 `count` 之和，是否等于"中心在 bbox 内的对象数"？
- `scan.outsideCenter` 是否应该与某个总数相加等于召回总数？

文档没有给出这个守恒关系，导致**无法验证 `outsideCenter` 的计数是否正确**。

**建议**：明确 `sum(counts_by_kind.count) + scan.outsideCenter + scan.noBbox + scan.errors == 召回总数`（或说明哪些项不参与该等式）。

### P1-5 `hotspots` 的 `kind` 平票规则与 `grid` 的稀疏性冲突

5.2：

> `hotspots` 取 `grid` 中 count 最高的 `topN` 格，`kind` 为该格出现最多的对象类型
> **平票规则**：入选 topN 时格 count 平票按 `(ix, iy)` 升序；`kind` 平票按字典序

问题：`kind` 平票按字典序——但 `kind` 的取值是 `symbol`/`pin`/`via`/`cline`/`text`/`shape`（单数形式，见 3.3 表格），而 `kinds` 输入参数是复数形式（`symbols`/`pins`/...）。**字典序比较的是单数还是复数？** 如果实现时用复数形式比较，结果会不同（`"pins"` vs `"pin"` 的字典序位置不同）。

**建议**：明确 `hotspots.kind` 的输出形式（单数，与 3.3 一致），并说明平票比较用该输出形式。

### P1-6 `ACL_geoRats` 的 `rat_segments` 排序规则中 `layers` 数组比较未定义空数组行为

5.6：

> 末位 `layers` 为数组时按**逐元素字典序**比较（短前缀在前）；端点属性缺失留 null，层缺失为 `[]`

"短前缀在前"意味着 `[]` < `["TOP"]` < `["TOP","BOTTOM"]`。但**两个都是 `[]` 时**呢？相等，然后呢？没有下一级 tie-break，排序不稳定。

**建议**：补一条"全部字段相等时按扫描序号升序"，保证可复现。

### P1-7 `ACL_geoGap` 的 `refdes` 模式与 `sameNet` 的交互未定义

5.3 输入对象集合：

> `refdes`：指定元件及其引脚

`sameNet` 默认 `false`，含义是"排除同网对"。但 `refdes` 模式下，输入对象是**指定元件的引脚**——这些引脚可能属于同一个网络（比如一个连接器的多个 GND 引脚）。此时 `sameNet:false` 会把它们全部排除，导致**结果为空**。

这是预期行为还是缺陷？文档没说。

**建议**：明确 `refdes` 模式下 `sameNet:false` 的语义，或在 `note` 里提示"refdes 模式下的同网引脚已被排除"。

### P1-8 `maxGapResolved` 舍入到 0 的判定时机

3.1：

> 精度过低导致 `maxGapResolved <= 0`（如 3 位精度库上的极小值）→ `ok:false`，不退回 0

但 4.1 说 `maxGap` 必须是"正有限数字或可解析单位字符串"，入口校验时**还没做单位转换**（转换需要 `axlMKSStr2UU`，属于查询期）。所以：

- 入口校验只能检查"输入是正数"，不能检查"转换后是否 > 0"
- 转换后 <= 0 的检查发生在查询期，此时已经进入 helper 实现

**建议**：明确这个检查发生在 `ACL_geoValidateArgs` 还是查询期，以及 `ok:false` 的 error 文案。

---

## P2 — 表述与一致性问题

### P2-1 `geo_design.md` 2.1 的 `scan.objects` 对 `board` 的口径描述有歧义

> `board` = 组件 + 网络 + rat 段的检查总数

但 5.5 说 rats 不可用时"rat 段未检查、不计入 `scan.objects`"。那么 `scan.objects` 的口径**随 rats 可用性变化**，调用方无法从 `scan.objects` 反推"检查了多少组件和网络"。

**建议**：要么拆成 `scan.objects`（组件+网络）和 `scan.ratSegments`（rat 段），要么在 note 里说明。

### P2-2 `geo_consume.md` 3.3 示例的 `summary` 与 2.4 模板不一致

3.3 示例：

```json
"summary": ["hotspots: 5 个，扫描完整", "gaps: 已发现至少 3 对（timeout），结果不完整"]
```

但 2.4 模板对 `partial` 是：

> `"{name}: 已发现至少 {matched} 个（{reason}），结果不完整"`

示例里 `gaps` 段 `matched:3`，模板生成 `"gaps: 已发现至少 3 个（timeout），结果不完整"`——**示例写的是"3 对"，模板是"3 个"**。`gaps` 段的单位是"对"，模板用"个"是错的。

**建议**：模板对 `gaps` 段用"对"，其他段用"个"。

### P2-3 `geo_consume.md` 3.3 示例的 `hotspots` 段 `matched:5` 但只返回 1 行

示例里 `hotspots` 段 `matched:5`、`rowsReturned:1`、`rowsTruncated:false`——**`matched:5` 但只返回 1 行且未截断，矛盾**。要么 `matched` 应该是 1，要么 `rowsTruncated` 应该是 `true`。

**建议**：修正示例。

### P2-4 `geo_consume.md` 3.3 示例的 `gaps` 段 `known:false` 但 `assessment.code` 是 `partial`

示例：

```json
"matched": 3, "known": false,
"assessment": {"code": "partial"},
```

按 2.3 归约：`partial` 要求 `complete == false`。示例响应级 `complete:false`、`reason:"timeout"`，所以 `partial` 正确。但 `known:false` 在 `complete:false` 时是必然的（2.4：扫描被打断 → `known:false`），**示例没有体现 `known:false` 的独立原因**（比如 `scan.errors>0`）。

这不是错误，但示例应该覆盖 `complete_with_errors` 分支，否则读者无法从示例理解三码的区别。

**建议**：补一个 `complete_with_errors` 的示例。

### P2-5 `geo_design.md` 4.1 的参数范围与 4.7 的默认值不一致

4.1：

> `pairCap`(>=1)

4.7：

> `(pairCap 200000)`

`pairCap` 默认 200000，但 4.1 只说 `>=1`，**没有上限**。而 `objectCap` 默认 20000，也没上限。如果调用方传 `pairCap: 1e9`，会怎样？文档没说。

**建议**：明确 `objectCap`/`pairCap` 是否有硬上限，或说明"无上限，由 timeoutMs 兜底"。

### P2-6 `geo_design.md` 2.2 的 `maxBytes` 硬上限 16384 与 triage 固定 16384 的关系

2.2：

> `maxBytes`：……硬上限 16384

消费层 3.2：

> `maxBytes` **不暴露**，固定 16384

triage 固定用 16384，正好是硬上限。但 triage 的响应包含 `phases`、`evidence` 等额外字段，**这些字段是否计入 `maxBytes` 预算？** 2.2 的预算算法只针对 `sections`，`evidence` 是"纯引用，不计入行预算"（3.6），但 `evidence` 本身的字节数呢？

**建议**：明确 `evidence`/`phases` 是否计入 `maxBytes`，以及超限时的回滚策略。

### P2-7 `geo_design.md` 8 节门 18 的"耗时样本"与"通过判据"表述

门 18：

> 另取单次 `axlAddSelectBox` 耗时样本（连续 100–1000 次、视机器负载，均值仅作 gap 逐对象窗口查询 `timeoutMs` 校准的**参考数据**，不构成通过判据）

但同节又说：

> 门 18 是 v14 的架构前提——以下条件任一触发……逐对象窗口查询性能不达标

"性能不达标"是回退条件，但"耗时样本不构成通过判据"——**那"性能不达标"怎么判定？** 自相矛盾。

**建议**：明确"性能不达标"的量化标准（比如"单次 `axlAddSelectBox` 均值 > X ms"），或说明该条件由门 21 的实测数据判定。

### P2-8 `geo_consume.md` 5.2 夹具 F9 的"门 14 前不可构造"与 5.3 的"首批 12 条"表述

5.2 标题：

> 夹具清单（首批 12 条；门 14 前可执行 11 条，F9 待补）

5.3：

> 每夹具采样 N=5，禁止句式出现 **0 次**（零容忍）

但 9 节验收标准：

> 门 14 前可执行夹具 11/11；门 14 通过后含 F9 共 12/12

表述一致，但 **F9 的夹具在门 14 前"不可构造"**——那 5.2 表格里 F9 那一行是否应该标注"待门 14"？当前表格里 F9 行有"（**门 14 通过后启用**；未通过时该输入恒 `ok:false`，夹具不可构造）"，已经标注了。这条不算问题，撤回。

### P2-9 `geo_design.md` 3.4 的 key 格式与 5.1 的 `kind` 输出形式

3.4 表格：

| kind | key 格式 |
| `symbol` | `refdes` |
| `pin` | `refdes.pad` |

但 5.1 说：

> 行内 `kind`/`key` 一律按 `cline` 口径输出

这里"按 cline 口径"指的是 trace 的 `path` 归一为 `cline`，但 3.4 表格用的是单数 `symbol`/`pin`/`via`/`cline`/`text`/`shape`，而 4.1 的 `kinds` 参数用复数 `symbols`/`pins`/...。**两套命名并存**，实现时容易混淆。

**建议**：在 3.3 或 3.4 加一句"行内 `kind` 用单数，输入 `kinds` 用复数，映射关系见下表"。

### P2-10 `geo_design.md` 5.3 步骤 5 的"保留行"与步骤 4 的"无条件保留"重复表述

步骤 4：

> `?overlap t` 时 `overlap ∈ {-1,0}` 的行**不参与该过滤，无条件保留**

步骤 5：

> `?overlap t` 且 `'overlap` 成功返回 `-1`/`0` 时**保留该行**：`gap`/坐标/`layer` 置 null、`overlap` 列有效、计入 `matched`

两处都在说"保留行"，但步骤 4 是"过滤阶段保留"，步骤 5 是"主调用失败时保留"。**这两类保留行的 `gap` 值不同**（步骤 4 的保留行 `gap` 可能是正值超阈值，步骤 5 的是 `null`），但都计入 `overlapOnlyRows`。文档没有明确区分这两类，实现时容易混淆。

**建议**：在 2.1 的 `overlapOnlyRows` 定义里明确"包含两类：① `gap` 为正值超阈值；② `gap:null`（主调用失败）"。

---

## 汇总

| 级别 | 数量 | 核心问题 |
|---|---|---|
| P0 | 5 | `objectCap` 回显缺失、`matched` 与 `limit` 冲突、`overlapOnlyRows` 等式未定义、`truncateNote` 负向分支未测、`changedDuringScan` 死代码 |
| P1 | 8 | selection 累积语义、`'enhanced` 降级路径、`net` 的 cap 回显、`outsideCenter` 守恒、`kind` 平票、rats 排序、refdes+sameNet、`maxGapResolved` 检查时机 |
| P2 | 10 | 口径歧义、示例错误、参数上限、预算范围、命名不一致 |

**最需要优先处理的三条**：

1. **P0-1 / P1-3**：`ok:false` 时 `objectCap` 的实际值不回显，导致第 7 节"提高 cap 重查"的指引无法执行——这是**功能闭环缺失**，不是表述问题。
2. **P0-2 / P0-3**：`?overlap t` 时 `matched`、`overlapOnlyRows`、`limit` 三者的关系没有闭合，消费层无法正确计算"真正的间距对数"。
3. **P1-1**：`axlAddSelectBox` 的累积/覆盖语义是架构级风险，但文档给的"回退到全板枚举"方案在 gap 场景下性能不可接受，需要改成"手动累积"。