<!--
SPDX-FileCopyrightText: (C) 2026 Meta Platforms Inc.
SPDX-License-Identifier: Apache-2.0
-->

# ACL_geo -- 修订记录归档

`geo_design.md` 主文档只保留现行契约；全部修订记录（只增不改）存于本文件。条目内引用的章节号/行号为当版口径，不保证与现行主文档对齐。

## 0. 修订记录

### v14.7（本版）

探针报告回填版：v14.6 架构不变，§8 新增 8.1 回填小节，把 21 门探测实证定死为契约依据。唯一依据报告：`skill/probe_reports/gates_v14.7_20261204_133448.json`（v1_allgroups.brd uprev 副本，21 门 errset 干净）；逐项实证同步写入 `skill/LESSONS.md`。

| 项 | 决定 |
|---|---|
| 门 7 毫秒假设证伪 | SKILL 时钟 1 秒粒度（`cputime`/`stringToTime` 均 fixnum 秒，3M 循环 ≈ 5 CPU s）；`timeoutMs` 不再承诺 SKILL 内毫秒超时，降级为扫描步进预算（对象/对/迭代计数），`timeoutMs` 初值仅作预算换算参数与外部看门狗门限 |
| 门 18 累积语义证实 | `axlAddSelectBox` 两次同窗口不清空得 1+2=3（累积）；v14.6 "手动累积 + 调用前清空"实现确认正确；性能样本：全板窗口 select ≈ 0.95 s/次，小窗口 200 次 ≈ 0 s，`gap` `timeoutMs` 3000ms 初值据此校准 |
| 门 19 filter 增量语义 | `axlSetFindFilter` 的 `enabled`/`onButtons` 均增量，恢复必须 `NOALL` 前缀否则扰动项残留（VIAS 实证）；选集 `axlAddSelectObject` 恢复全等，errset 异常后选集保持 |
| 门 5/16 放置属性口径 | rotation/mirrorType 只在 SYMBOL 对象上（`rotation`=180.0、`mirrorType`="NO"），`design->components` 条目 rotation 全 nil；`isMirrored` 恒 nil——top/bottom 分组与旋转读取定死走 SYMBOLS selection，`isMirrored` 不作依据 |
| 门 9 文本来源 | TEXT selection 选 0 但 `design->text` 非空；文本 dbid 来源定死 `design->text`；find 过滤关键字唯一合法形式 `TEXT`（`TEXTS` 被拒） |
| 门 10 层 API 形式 | `axlIsLayer`/`axlLayerGet` 仅接受 "class/subclass" 全形式；`axlDBGetLayerType` 仅接受叠层子类名（TOP→CONDUCTOR）；类名展开未实现，候选 `axlGetXSection()`，补测前 `layers` 类展开按"仅显式 class/subclass"降级实现并在 `note` 披露 |
| 门 15 变更计数证伪 | `design->rev`/`revCount`/`changeCount` 全 nil；`changedDuringScan` 不得依赖 rev 计数器，改快照内容对比或显式标注"变更检测不可用"；不阻断基础 helper |
| 门 3 单位解析 | `axlMKSStr2UU` 返回字符串（"7.87 MIL"）、`axlMKS2UU` 返回数值——单位解析固定 `axlMKS2UU`；`"0.0001mm"` 舍入为 0，极小值精度损失由查询期下限检查兜底 |
| 门 1/20/21 airgap 形态 | 层名+`'enhanced` 才返回属性表，其余模式三元组；非法参数一律 nil 不抛错——`scan.pairErrors` 把合法对返回 nil 计为该对失败；重叠对的 `'overlap` 值未测得（板卡无样本），不写死 -1/0 |
| 门 11/12 层归属 | shape 按 ETCH 前缀取样本可行（`car(parseString(shape->layer "/"))=="ETCH"`）；`via->layer`/`pin->layer` nil（via 走 `startEnd`）；跨层对显式探针待补，`gap` layer 列口径不变 |
| 门 17 rats 入口 | branch 结构验证（branch dbid + children 连通成员），全板 1283 网全部单 branch——`->branches` 不作 ratsnest 指示；RATSNESTS 过滤接受但选择 0；rats 入口待补，`ACL_geoRats` 补测前保持"rat 不可用则整体省略" |
| 门 16/17 骨架字节 | 依赖 `ACL_geoBuildEnvelope`，实现阶段回填 2.2 |
| 门 13/14 不阻断确认 | `testPoint` 属性存在、样本 nil，不加排除不加 note；`axlCNSGetSpacing('DEFAULT "TOP" 'line_line)`=3.5，`maxGap:"suggested"` 可实现 |

### v14.6（历史）

| 项 | 决定 |
|---|---|
| triage 段级相位完整性 | `sections[].phase` 仅 triage 携带（`summarize`/`query`/`gap`）。`known` 与 assessment 公式中的 `complete` 在该段取所属相位 `complete`，不是响应级 `complete`；gap 超时只把 `gaps` 段置为不可信，已完成的 `hotspots`/`objects` 保持 `known:true`。响应级 `complete:false` 仍禁止整包全量结论 |
| 全部行裁剪路径闭合 | builder 最终化统一处理 `limit`、字节预算、整包回滚与引用级联：裁 hotspots 删对应 evidence/专属 objects/gaps；裁 objects 删 evidence 引用、含该 id 的 pair 与对应 gaps 行；裁 gaps 删 evidence gid；重复至不动点；级联段继承 `truncatedBy`（`limit` 优先） |
| summary 最终化 | `extras.summary` 是基础摘要；builder 在最终行集/flags 确定后为每个 `rowsTruncated:true` 的 rowset 追加截断句，调用方不预写。消除“summary 不受回滚影响”与消费层截断文案的矛盾 |
| 测试 43 扩展 | 覆盖 limit 裁 gaps、objects、hotspots 三条路径与 maxBytes 同级联；断言无悬空引用、每个存活 gaps 行恰被引用一次、级联 flags 与 summary 截断句 |
| 第六轮评审吸收（P0） | `ok:false` 路径无 scan 回显，计数入 `error`：gap `"objectCap exceeded: <N> > <cap>"`、net 带 `(<N> > <cap>)`（5.3 步骤 1 / 5.4，§7 重查指引与测试 47 同步）；`matched` 定为**先于 limit 裁剪**的全集计数，被裁行仍计入（2.4）；`overlapOnlyRows` 重定义为两类保留行（`gap > maxGapResolved` 正值行 + `gap:null` 主调用失败行），全集计数不受 limit 影响，**间距结论对数 = matched − overlapOnlyRows**（2.1）；truncateNote 负向断言（测试 48） |
| selection 累积语义 | `axlAddSelectBox` 覆盖语义按**手动累积**实现：每次调用结果并入本地候选集 + 调用前 `axlClearSelect` 清空，不依赖 API 自带累积（5.3 步骤 1）；门 18 探测仍记录实际语义；**回退条件移除“多次调用选集不累积”**（§8，只剩覆盖不佳 + 性能不达标） |
| axlAirGap 调用次数重定 | 每对**至多 2 次**（主调用 + 可选 `'overlap`）；默认模式坐标与 `gap` 仍来自主调用（`((x1 y1) (x2 y2) dist)` 自带），`layer` 取两对象层属性交集（召回时已得，属性访问非 API 调用）：恰一层取之，多层/无层为 null，note 仍 `"gap: default mode"`——**更正 v14.5 把层属性读取误计为 API 调用**（原上限随之作废）；5.3 列定义/步骤 3、测试 64、§11 同步 |
| 守恒与排序口径 | summarize 对象守恒等式 `Σ counts_by_kind.count + scan.outsideCenter + scan.noBbox + scan.errors == scan.objects`（5.2，测试 35）；`hotspots.kind` 单数输出、平票按单数形态字典序（5.2，测试 39，与 3.4 行内 kind 一致）；rats 六键全等按枚举序号终极 tie-break（5.6）；行内 kind 单数 / 输入 kinds 复数映射定死（3.4） |
| refdes 与 sameNet | `sameNet` 语义不随 bbox/refdes 模式变化——refdes 模式下同网引脚对（如连接器多 GND 引脚）在 `sameNet:false` 时同样排除；refdes 模式且 `sameNet:false` 时 note 恒追加 `"refdes mode: same-net pins excluded"`（`sameNet:t` 不追加）（5.3） |
| 边界与上限 | `maxGapResolved` 舍入后 <=0 的检查移到**查询期**（`error:"maxGap resolved to non-positive value"`；入口只拒输入本身非正/不可解析，测试 45 vs 61 边界）（3.1）；`objectCap`/`pairCap` 无硬上限（`>=1` 即合法，`timeoutMs` 兜底）（4.1）；`board` 的 `scan.objects` 口径随 rats 可用性变化并披露、不承诺可反拆（2.1） |

### v14.5（历史）

| 项 | 决定 |
|---|---|
| builder 可构造 triage | `ACL_geoBuildEnvelope` 增加可选 `@key (extras nil)`：响应级附加字段有序键值表（triage 的 `phases`/`evidence`/`summary`），序列化在 `sections` 之后、`note` 之前，全量计入 `envelopeBytes`；`sectionSpecs` 每项可带可选 `assessment`；行回滚波及 `evidence` 时按引用裁剪（回滚 gaps 行删对应 evidence 项；回滚 objects 行连带删含该 id 的 pair；记录 objects 裁空删整条记录；裁后闭合性必须仍成立）；测试 43 补 extras 闭合断言 |
| gap 内部对象集入口 | 5.3 步骤 2 起以输入对象集为唯一入口，可由调用方显式提供（triage gap 相位传入相位 2 对象列表，consume 3.4），只存在于内部函数层、公开 helper 不暴露——triage 的 gaps 对象 ⊆ objects 段可静态校验 |
| 调用次数定死 | 消除"默认模式第二次调用取层"与"?overlap 额外的第二次调用/每对至多两次"的矛盾：`'enhanced` 主调用 1 次；默认模式（门 1 触发）主调用 + 取层 2 次；`?overlap t` 在所在路径上 +1，上限 3 次；5.3 列定义/步骤 3、测试 64、§11 验收同步改写 |
| 门 18 性能判据 | "性能不达标"定死：探针报告的单次 `axlAddSelectBox` 耗时均值 × 输入对象数 > 该 helper `timeoutMs` 初值（`gap` 3000ms），以探针报告为唯一依据，不按一次性观察判定 |
| 验收例外表述 | §11 "无自建网格、无本层全板遍历"扩为封闭表述：无自建网格、无自建空间索引、无 L∞ 箱距实现、无对全板对象的几何遍历求交——门 18 回退路径是唯一例外，必须按 §8 显式标注（与回退路径 `axlAddSelectAll` + 本层过滤自洽，消除"回退路径违反验收"的矛盾） |
| length_by_layer 层归属 | 按段归属：跨层段按各段层属性分记多层，无层属性段归 `layer:"?"`，各层（含 `"?"`）之和 == 总长的闭合等式不变 |
| retrieval 补注 | `board` 的 `"design"` 标记描述主体机制：`rats_summary` 段内部另用 rat API，不承诺逐段同源 |
| 消费层同步 | triage 示例闭合重写、maxGap 省略相位语义、相位预算口径、partial 模板分支、形态分化形状定死、assessment 依赖清单补齐——见 `geo_consume.md` v0.3.5 |
| v14.6 消费层同步 | triage 段级相位语义、summary 最终化与 evidence 级联裁剪——见 `geo_consume.md` v0.3.6 |

### v14.4（历史）

| 项 | 决定 |
|---|---|
| 门 18 累积语义 | 新增探针：连续两次同窗口查询，验证选集是累加还是覆盖、`axlClearSelect` 是否完全复位；不累积则 5.3 步骤 1 的候选并集不成立，直接触发回退 |
| 回退条件扩展 | 门 18 回退条件从"覆盖不佳"扩为"覆盖不佳、多次调用不累积、逐对象窗口查询性能不达标"任一触发；回退后 bbox 相交为 O(1) 算术判定，不违反第 6 节"不自建索引"的本意 |
| sameNet 过滤时机 | 定死在配对阶段：按对象 net 属性排除同网对，不发起 `axlAirGap`、不消耗 `pairCap`；`scan.pairs` 为过滤后实际测量对数；测试 16 同步 |
| bbox 跨界披露 | gap bbox 模式 `note` 恒追加 `"pairs may straddle bbox by up to maxGap"`；新增测试 69 |
| 默认值降级为初值 | `objectCap`/`pairCap`/`timeoutMs` 等默认值为初值：门 18/21 实测耗时 + 运行期调用遥测（helper/参数/耗时/ok/reason）校准后才冻结（4.1） |
| 门执行形态 | 21 门收敛为单个可重跑 SKILL 探针脚本，逐门输出原始返回，汇总 JSON 报告落盘并版本化（§8）；默认值校准与回退决策以报告为唯一依据 |
| 黄金问答 | §11 验收新增端到端黄金问答 5–10 条（真实设计 + 真实问题 → 关键事实集合），全部 helper 实现后、发布前执行 |
| 历史拆分 | 修订记录整体剪切至 `geo_design_history.md`（只增不改），主文档 §0 只留指针 |
| 消费层同步 | triage `overlap` 能力缺口声明、`topK`→`topN`、响应形态分化入简化工具箱、快照细化推迟、删 `negativeConclusionAllowed`——见 `geo_consume.md` v0.3.4 |

### v14.3（历史）

| 项 | 决定 |
|---|---|
| overlap 保留行扩展 | `?overlap t` 时 `overlap ∈ {-1,0}` 的行**无条件保留**，不论 `gap` 值——补上"'overlap 判重叠/相切但主调用 `gap > maxGapResolved` 的行被过滤丢弃"的漏洞（跨层、弧线、未填充 shape 情形，与上轮"主调用失败被丢"同类，只是入口不同） |
| `overlapOnlyRows` | `gaps` 段新增计数（2.1）：`overlap ∈ {-1,0}` 且未过 `gap <= maxGapResolved`（含 `gap:null`）的保留行数；消费层模板据此拆分"其中 N 行仅有重叠/相切判定"，`matched` 不被整体当作间距对数 |
| limit 裁剪披露 | `?overlap t` 且被 `limit` 裁掉的行中有 `overlap ∈ {-1,0}` 时，`note` 追加 `"overlap rows cut by limit: N"` |
| 回显 null 语义 | 上限回显不适用的项取 `null`（非 `gap` 无 `pairCap`；`board`/`summarize` 无 `limit`），不填 0 或默认值 |
| 保留段名 | `gaps` 为保留段名（5.3），消费层 assessment 以段名判定，不用 `columns` 探测 |
| 骨架实测 | 门 16/17 产出项明确含 compact 空骨架字节数（回填 2.2） |
| 测试 | 新增测试 68（`retrieval` 枚举）；测试 42/62 补 overlap 保留行与裁剪披露分支 |

### v14.2（历史）

| 项 | 决定 |
|---|---|
| `overlapKnown` | `gaps` 段新增布尔（仅 `?overlap t`）：任一 `'overlap` 调用失败即 `false`；**不翻转 `known`**（主调用可信度），经消费层 assessment/summary 披露。堵住"全部 `'overlap` 失败仍 clean → 模型说'没有重叠'"的漏洞 |
| 主调用失败但 `'overlap` 成功 | 该对**保留行**：`gap`/坐标/`layer` 置 null、`overlap` 取 `'overlap` 结果、计入 `matched`、`pairErrors` 仍计一次；`'overlap` 失败或返回 `1` 时仍跳过。`gap:null` 行不参与阈值过滤、无条件保留、排序居末（其内稳定 `(seqA, seqB)`）。测试 42 同步 |
| `retrieval` 枚举 | 不再恒 `"selection"`：`query`/`summarize`/`gap` → `"selection"`；`board` → `"design"`；`rats` → `"rat-api"`；`net` → `"net-api"`（后三者不用 selection 召回，恒 `"selection"` 是假话） |
| 上限回显 | `scan` 新增 `objectCap`/`pairCap`/`timeoutMs`/`limit`/`maxBytes` 生效值，兑现第 7 节"上限在响应中回显，可核对"；计入骨架约 +60B（2.2 注明） |
| 其余 | `scan.pairErrors` 字段定义限定"主调用"；matched 表 `gaps` 行含 `gap:null` 保留行；落地顺序第 4 步移除门 17（仅影响 `rats_summary`）；§5.5 注明 rats 不可用时 `scan.objects` 不含 rat 段；门 18 耗时采样降为**参考数据**（不作通过判据）；测试 62 补分离对与保留行口径 |

### v14.1（历史）

| 项 | 决定 |
|---|---|
| `?overlap t` 调用次数 | 定死为**每对至多两次**：主调用（`'enhanced`，不可用退默认模式）产出 `gap`/坐标/层，不因 `?overlap` 改变；`'overlap` 是额外的第二次调用，只产出 `overlap` 列。消除"gap/坐标/层来自同一次调用"与"`?overlap t` 时改用 `'overlap` 模式"两处表述的矛盾。`'overlap` 调用失败：该行 `overlap:null`、`note` 追加 `"overlap incomplete: N pair(s)"`，不计入 `scan.pairErrors`（该计数仅指主调用失败）。门 20 若证明 `'overlap` 模式同时返回距离/坐标/层，可简化回单次；证明之前以两次为准 |
| gap `scan.objects` 口径 | = 参与配对的**输入对象数**（bbox 召回或 refdes 枚举、kind/layer/net 过滤后）；`objectCap` 对该数判定，且在发起逐对象窗口查询**之前**判定；窗口查询产生的候选并集不单独计数。补入 2.1"按函数定口径"清单与 5.3 步骤 1 |
| envelope 头部字段 | `ACL_geoBuildEnvelope` 的 `meta` 清单与第 2 节示例补齐 `unitsPrecision` / `retrieval` / `maxGapResolved`（仅 `gap`）/ `changedDuringScan` |
| gap 性能预期 | 逐对象窗口查询开销随输入对象数线性增长：门 18 加测单次 `axlAddSelectBox` 调用耗时；5.3 新增步骤 8，注明大集合下默认 `timeoutMs:3000` 可能 `ok:false, reason:"timeout"`，应缩小范围或提高 `timeoutMs` 重试 |
| rat_segments 排序 | 末位 `layers` 为数组时按逐元素字典序比较（短前缀在前） |
| PROMPT 重查指引 | `complete:false` 重查时允许提高对应 `objectCap`/`timeoutMs`（上限在响应中回显，可核对） |
| 测试 | 测试 62 补 `'overlap` 调用失败分支（`overlap:null` + note + `pairErrors` 不变）；测试 64 的"每对只调用一次"补 `?overlap t` 例外 |

### v14（历史）

| 项 | 决定 |
|---|---|
| 空间检索 | 不再自己枚举全板 + 自建网格。改由 `axlSetFindFilter` + `axlAddSelectBox` / `axlAddSelectAll` 完成 bbox 相交召回；本层只做 kind 分类、layer 归一、net 归属、单位换算与可信度传播 |
| gap 候选 | 删除网格桶、外扩格、L∞ `bboxDist` 谓词、64 格 / 64 长对象上限。候选 = 对每个对象调用一次 `axlAddSelectBox(其 bbox 外扩 maxGap)`，按扫描序号对去重 |
| 限流语义 | `scan.objects` / `objectCap` 改为**召回命中数**上限；`pairCap` 不变；`timeoutMs` 仍按对象循环计 |
| `axlAirGap` | 采用原生三模式：默认返回 `((x1 y1) (x2 y2) dist)`，`'enhanced` 返回 `location1/location2/layer1/layer2/isEtch`，`'overlap` 对重叠返回 `-1`、相切返回 `0`。删除"共享层逐个调用取最小"和 bbox 最近点 fallback |
| overlap | `ACL_geoGap` 增加 `?overlap t`：逐对用 `'overlap` 模式，新增 `overlap` 列（`-1`/`0`/`1`）与段级 note；结论**仅对该对象对成立**，不外推到全板或规则合规 |
| units | `units = car(axlDBGetDesignUnits())`，新增 `unitsPrecision = cadr(...)`；key 坐标小数位改用 `unitsPrecision`，不再硬编码 3 |
| 单位解析 | `axlMKSStr2UU` 只得到 MKS 串，数值需 `axlMKS2UU`；结果按 DB 精度舍入，回显 `maxGapResolved` 并在发生舍入时加 note |
| selection 副作用 | 采用检索外包后，find filter 与选集是全局状态。新增显式 save/restore 契约；这是"只读"承诺的唯一例外，必须成对恢复 |
| 门与测试 | 门 6/9/10 重写，新增门 18–21；测试矩阵补 overlap、selection 复原、单位精度、召回完备性 |
| 历史 errata | v12.1 记录中的 L∞ 不等式方向写反（`max(a,b) <= √(a²+b²)`，故 `bboxDist` 是下界）。因 v14 已删除 `bboxDist` 谓词，该错误不再影响实现，仅作历史更正 |
| match 覆盖 | `match` 不再是常量：`query`/`summarize`/`gap`(bbox) 为 `"bbox"`；`gap`(refdes)/`net`/`board`/`rats` 为 **null** |
| 限流语义补全 | `board`/`rats` 的 `objectCap`/`timeoutMs` 超限 → partial + note（与 5.5 的 partial 口径、测试 56 自洽）；`gap`/`net` 仍 `ok:false` |

### v13（历史）

| 项 | 决定 |
|---|---|
| 暴露层 | 四个 `allegro_geo_*` MCP tool 改为 `ACL_geo*` SKILL helper，由 `allegro_execute` 调用；不改 `allegro_mcp.py`、`ACL_runTool`、`ACL_toolPreview`、ACP 推断或 `--allowedTools` |
| 参数校验 | helper 自己在入口调用 `ACL_geoValidateArgs(op, input)`；不依赖 JSON Schema，也没有无 title 推断 |
| 返回契约 | v12 envelope、`complete`/`known`/`matched`/截断语义、单位与字节预算全部保留 |
| 第一阶段 | `ACL_geoBoardSummary()` + `ACL_geoRats()`；只读、全局、依赖最少 |
| rats 承诺 | 只报告 rats 快照，不宣称网络“已布完/未布完”，不做连通性或 DRC 判定 |
| 规则间距 | 不实现 `clearance < rule`；几何间距由 `ACL_geoGap` 提供，规则判定另立范围 |
| 消费层 | triage 也实现为 helper；安全规矩以 `PROMPT.md` 为唯一提示词载体，不迁入 MCP description |

### v12.1（历史）

| v12 问题 | v12.1 决定 |
|---|---|
| `bboxDist` 未定义；"等价"按欧氏距离不成立 | 5.3 步骤 2 定义 `bboxDist = max(sepX, sepY)`（**L∞ 箱距**），外扩方形相交恰好等价于 `bboxDist <= maxGap`；**errata（v14 更正）**：`max(sepX,sepY) <= sqrt(sepX²+sepY²)`，故 `bboxDist` 是欧氏箱距的**下界**，原文"欧氏箱距只是其下界"方向写反。安全链 `gap <= maxGap ⟹ 欧氏箱距 <= gap ⟹ bboxDist <= maxGap` 仍成立。**该谓词已在 v14 整体删除**，此行为历史记录 |
| 测试 34 "等于格中心"与"clamp 后落在界内"互斥 | 改为"等于格中心，**clamp 除外**"，并注明溢出格被夹到边界后不再等于格中心 |
| 溢出算例只举 x 轴 | 5.2 补 y 轴同理（`ny=7`，末行 `y1+10.28 > y2`），两轴独立 clamp |
| `?` 占位规则未进修订记录；`cline@<width>` 对 path 未定义 | 修订记录补记；5.3 明确 `<width>` 取该对象所有段的最大宽度，缺失用 `?` |
| 2.1 残留 `v5 固定为` | 改为"固定为"，冻结文档统一版本无关表述 |
| 4.5 "仅共享参数"清单不全 | 补 `kinds`/`nets`/`refdes`/`sameNet`/`includeRats`，明确这些本身不是 tool 标识，单独出现仍返回 unknown tool |
| 门 1 与门 12 重复验跨层；门 13 阻断表述矛盾 | 门 1 删去"跨层行为"（归门 12）；门 13 阻断列写明"不阻断发布" |
| 测试 18 坐标断言缺门 1 前提 | 补：带坐标断言等于最近点，不带坐标断言 `note` 含 `coords are bbox-level` 且坐标为程序计算值 |
| §6 未回指 `layers:[]` 例外 | 属性访问行补例外说明，指向 5.1 |

### v12（历史）

| v11 问题 | v12 决定 |
|---|---|
| 长对象通道召回谓词错（plain bbox 相交会漏"bbox 不相交但间距 <= maxGap"的对） | 5.3 步骤 2 改为 **长对象 bbox 外扩 `maxGap` 后与候选 plain bbox 相交**（等价 `bboxDist <= maxGap`），写明召回依据与反例（距长 cline `0.5×maxGap` 的 via）；测试 21 补漏报复测 |
| hotspot 末列可能越出 `x2`/`y2` | 5.2 格中心公式补 **clamp**（`x=min(x,x2)`、`y=min(y,y2)`），给出 `w=100,h=10,cells=400` 越界算例；测试 34 补该构形 |
| 头部 `bbox` 与 `scan.clock` 未进字段表 | 2.1 补两行：`bbox` 回显规则（refdes 模式与 `net` 为 null）、`scan.clock` 精度标记 |
| `rowsBudget` 在 envelope 超限时为负 | 2.2 步骤 3 改 `max(0, floor(...))`，负值归 0 并必然走第 4 步回滚/terminal |
| gap 同 gap 值行序不定、bbox+refdes 同时给未定、refdes 无匹配口径不一致 | 5.3 步骤 5 定序 `(gap, seqA, seqB)`；第 4 节 required 明确同时给 → `ok:false`；5.3 输入集明确任一 refdes 不存在 → `ok:false`（对齐 5.4 net 先例） |
| 4.5"派发之后"双义 | 改为"tool 选定之后的 SKILL 入口校验（`ACL_geoValidateArgs`）" |
| 行号漂移 | `ACL_runTool` :3183 → **:3178**；`ACL_progressCancelled` :1098 → **:1094**（已核对源文件） |
| trace 的 `path`/`cline` 输出口径未定 | 5.1 明确枚举同时认两者，但行内 `kind`/`key` 一律按 `cline` 输出 |
| 评审小洞 6（path key 唯一性） | **撤回**——v11 句柄去重已覆盖，无需 path key |

### v11（历史）

| v10 / hy4 问题 | v11 决定 |
|---|---|
| `net` 的 `objectCap` 未定义 | `net` 计 pins + 去重后的 cline/path 段 + `includeRats` 时的 rat 条目；超限直接 `ok:false`，error 指明 `objectCap`，不返回 `sections` |
| `§5.1` 的 `note` 仍写单值 | 改为 `note` 数组追加 `"rotated symbols: N; bbox may overcount"`；N=0 不追加 |
| 长度截断 note 无法回写 | `sectionSpecs` 增加可选 `truncateNote`；`ACL_geoBuildEnvelope` 在内部 bytes 裁剪时追加到本地 note 副本，输入 `note` 不变 |
| `§3.4` 与 `§5.4` 去重口径冲突 | `net` 长度按内部对象句柄去重；`key` 只展示，不参与去重 |
| `§1` 与 `§6` 的 progress 冲突 | 禁止 `ACL_progressBegin/Tick/End`；允许只读 `ACL_progressCancelled()` 作为取消信号 |
| `layers` 的 null 口径冲突 | §5.1 可选属性示例改为 symbol 无 net / via 无 padstack；层缺失统一 `layers:[]`；测试 32 增加该断言 |

### v10（历史）

| v9 问题 | v10 决定 |
|---|---|
| `ACL_geoBuildEnvelope` 参数不够，读全局就不是纯 seam | 签名改为 **`ACL_geoBuildEnvelope(op, meta, sectionSpecs, scan, note, maxBytes)`**：`meta` 显式携带 `units`/`bbox`/`match`/`complete`/`reason` 全部头部字段，函数不读全局，测试 43 才能完整注入 |
| 测试 23 的 note 措辞 | 改为"`note` 包含 `cell`/`nx`/`ny` 条目"（数组语义） |
| 测试 26 无条件等式 | 加 `rowsTruncated:false` 前提，与 5.4 截断规则一致 |
| `kinds` 校验未按 tool 区分 | `ACL_geoValidateArgs` 按 tool 各自的枚举校验：query/summarize 允许 `symbols`+`texts`，gap 只允许 `pins`/`vias`/`clines`/`shapes`；测试 45 加 `gap + symbols` 拒绝 |
| 改动点表漏新函数 | 补 `ACL_geoValidateArgs` 与 `ACL_geoBuildEnvelope` 的定义位置行 |

### v9

| v8 问题 | v9 决定 |
|---|---|
| bbox 最近点 tie-break 错（角点组合在部分投影重叠时不成立） | **逐轴处理**：分离轴取近端点，重叠轴取交集区间中点，两轴都重叠才取交集中心；测试 18 改用 x 分离 / y 重叠的矩形 |
| `maxGap` 无范围校验 | 入口校验加 **`maxGap` 解析后必须 > 0 且有限**（0/负/`"0mm"` 拒绝，防止网格边长除零与负格）；schema 加 `exclusiveMinimum` 描述；测试 45 补 0、负数、`"0mm"` |
| `note:[]` 与序列化器冲突 | 空数组必须用 **`ACL_jsonEmptyArray` 哨兵**（nil 会序列化成 `null`，`allegro_claude.il:202`）；第 6 节序列化约束同步；测试 3 断言 `note == []` |
| 测试 43 注入点未定义 | envelope 构造收敛为单一函数 **`ACL_geoBuildEnvelope(tool, sectionSpecs, scan, note, maxBytes)`**，即单元 seam |
| 验证门 3 缺非法字符串探测 | 门 3 同时探测 `axlMKSStr2UU` 对 `"abc"` / `"0mm"` 的返回（nil / 错误 / 静默 0），结果决定入口校验写法 |
| 测试 46 用了 symbols（gap 默认 kinds 不含） | 改用旋转 45 度器件的**引脚/焊盘** |

### v8

| v7 问题 | v8 决定 |
|---|---|
| gap 值与坐标来源冲突 | `gap` **永远取 `axlAirGap`**；bbox 最近点只做定位列，永不参与 gap 值；仅当 API 携带坐标才可断言两者一致。新增测试 46（非矩形/旋转对象） |
| 两 bbox 重叠时最近点不唯一 | tie-break 定死：重叠时两点都取**重叠区中心**（交集矩形中点），唯一且可复现 |
| `note` 单字符串多来源冲突 | `note` 改为**字符串数组**，每条独立；空为 `[]`；测试改 contains 断言 |
| 入口校验清单不全 | `ACL_geoValidateArgs` 补齐：`maxGap` 类型/单位解析、bbox 形状、`refdes`/`layers`/`nets` 数组元素类型、`sameNet`/`includeRats` 布尔、`topN` 范围；测试 45 同步扩 |
| 测试 40/41 挤同一行 | 拆分为独立表格行 |
| 测试 43 黑盒不可达 | 改为**单元级**：向 envelope 构造函数注入超长骨架/note，断言 `ok:false`；MCP 黑盒层不要求可达 |
| 验收标准漏 `known` | 补 `known:false` / `scan.errors` / `scan.pairErrors` 验收项 |
| 2.4 首条缺 gap 例外 | 补 `（gap 还需 pairErrors == 0）`，与 2.1/known 定义一致 |
| 测试 28/36 覆盖不全 | 28 加 `topN` 推断分支；36 加"rat 可用但零条目 → `unrouted` 存在且 `matched:0`" |

### v7

| v6 问题 | v7 决定 |
|---|---|
| gap 的 `x1,y1,x2,y2` 含义未定 | 定义为**最近点对**（各自属于对象 1/2），来源 `axlAirGap` 返回；API 不带坐标时程序计算两 `bBox` 最近点；验证门 1 绑定坐标探测 |
| `pairErrors` 与 `known` 矛盾 | `gap` 的 `known` 额外要求 `pairErrors == 0`；全部 `axlAirGap` 失败时 `matched:0` 且 `known:false`，模型不能说"没有间距问题" |
| schema 不是执行门 | 明确 schema 只是宿主提示，**真正校验在 SKILL 入口**（`ACL_runTool` 派发前）：required/range/enum 不满足一律 `ok:false`；测试 29 改断言入口拒绝 |
| `outsideCenter` 候选集未定 | 只对**通过 bbox 相交召回**的对象做中心判定；完全不相交的对象不计 `outsideCenter` |
| PROMPT 只处理 `complete:false` | 补 `known:false` / `scan.errors` / `pairErrors` / rat note 四条表述规矩 |
| `length_by_layer` 等式无条件成立 | 等式只在**该段未被截断**时成立；`rowsTruncated:true` 时在 `note` 说明 |
| 回滚到零行仍超 `maxBytes` | terminal 分支：`ok:false`，error 说明 envelope 本身超过 `maxBytes` |

### v6

| v5 问题 | v6 决定 |
|---|---|
| `maxBytes:512` 下 rowsBudget 为负 | schema minimum 升到 **1024**；预算只做分配指导，硬保证是**整包序列化 <= maxBytes**，超限回滚最后一行再置 flags；"恰好用完"改为 "<=" |
| ACP 推断无法识别"summarize 漏参" | 推断标记加入 `topN`；测试 29 改为带显式 title 断言 schema 拒绝，无 title 仅 bbox 落 query 是**预期行为** |
| `scan.errors` 一数两义 | `errors` 保持"对象数"口径；gap 的单对失败改记 `scan.pairErrors`；`known = complete && errors == 0` |
| summarize 中心来源未定 | 中心 = 对象自身 `bBox` 中点，不用行内 `x/y`；中心判定用闭区间 |
| summarize `kinds` 无默认 | 补默认 `["symbols","pins","vias","clines"]`，与 query 一致 |
| gap 长对象通道不去重 | 长对象互比按扫描序号对去重、排除自身；`pairCap` 计唯一候选对 |
| 落地顺序残留门 8 | 删除，与前置门表一致 |

### v5

| v4 问题 | v5 决定 |
|---|---|
| `maxBytes` 预算不闭合 | 先构造空 sections 的 envelope 测出固定开销，`rowsBudget = (maxBytes - envelopeBytes) / sectionCount`；测试仍断言总序列化 <= `maxBytes` |
| rat 不可用时空段被当成"0 未布线" | rat 未查询或不可用时**整体省略 `unrouted` section**，不返回空段 |
| summarize 中心夹边人为抬高边缘密度 | 中心在 bbox 外的对象不计入任何 section，累加 `scan.outsideCenter` |
| net 的 `limit` 作用段未定 | `limit` 对**每个 rowset 各自生效**：pins 与 unrouted 各限 `limit` 行 |
| 示例仍是 `layer` 单列 | 示例同步为 `layers` 数组 |
| 验证门 8 只绑 query | 门 8（`axlGeoGetBBox`）升级为全局硬阻断 |
| gap 长对象可绕过 `pairCap` | 长对象产生的对**计入 `scan.pairs`**，超 `pairCap` 同样停止 |
| `matched` 各函数口径未定 | 2.4 给出按函数的 matched 定义表 |
| hotspots 平票不可重复 | `kind` 平票取字典序；格平票按 `(ix, iy)` 升序 |
| 退化 bbox 的热点坐标越界 | 退化维度的坐标取边界值：`w==0` 时 `x = x1`，`h==0` 时 `y = y1` |

### v4

| v3 问题 | v4 决定 |
|---|---|
| gap 的 `scanCap` 同时管对象与对数 | 拆成 `objectCap`（对象数）与 `pairCap`（比较对数），`scan.cappedBy` 标明是哪一个 |
| ACP 推断 `cells` 可选导致歧义 | `cells` 改为**必填**，省略时 schema 层就拒绝，不存在推断歧义 |
| aggregate 的 `maxBytes` 无原因字段 | 所有 section 都有 `truncatedBy`；各段独立字节预算 |
| `cell` 公式与网格不一致 | `cell = max(sqrt(area/cells), w/64, h/64)`，再由它算 `nx/ny`，返回值就是实际用的 cell |
| `scan.skipped` 混两种失败 | 拆 `scan.noBbox`（缺 bbox）与 `scan.errors`（结构性失败）；可选属性失败留 null，不跳过 |
| 多层对象 `layer` 类型未定 | 行内改为 `layers` 字符串数组；gap 单列 `layer` 仍是单值，取共享层中最小间距层 |

小洞：key 坐标固定 3 位小数且不参与去重（去重用扫描序号）；gap 的 `kinds` 删除 `symbols`；net 长度统一写 cline/path；验证门按函数绑定。

### v3

| v2 问题 | v3 决定 |
|---|---|
| `conclusionSafe` 与 `match` 冲突 | 删除 `conclusionSafe`，只保留 `complete`（扫描语义）与 `match`（召回语义） |
| summarize 的 section 级 matched 无定义 | section 增加 `type`：`rowset` 才有 `matched/known`，`aggregate` 只有 `rowsReturned/rowsTruncated` |
| `limit` 语义不清 | **`limit` 只截 rows，永不停止扫描**。扫描由 `scanCap`/`timeoutMs` 独立约束 |
| text 无 bbox 与测试矛盾 | 无可相交 bbox 的对象直接跳过，计入 `scan.skipped`，不产出行 |
| gap 网格桶被长对象打爆 | 每对象格数上限 64，超限进"长对象"通道（bbox 对全量），长对象数上限 64，超限 `ok:false` |
| key 不唯一 | 增加 layer/width/序号；同一响应内用 `#n` 消歧；**删除 `keys` 输入**，gap 只接受 bbox 或 refdes |
| scanCap/timeout 不完整 | 四个函数全部支持 `scanCap`；超时检查间隔固定 64；时钟分辨率进验证门，必要时降级并标注 |
| MCP schema / ACP 推断未定死 | 第 4 节给出完整 JSON Schema 与推断优先级 |

### v2（评审通过）

返回契约改 JSON envelope、`total` 改 `matched/known`、行内去 dbid、单位显式化、新增 MCP 层。详见 v2 评审记录。
