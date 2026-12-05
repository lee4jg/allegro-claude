;; SPDX-FileCopyrightText: (C) 2026 Meta Platforms Inc.
;; SPDX-License-Identifier: Apache-2.0
;;
;; geo_probe_loop.il -- ACL_geo 闭环可行性探针（讨论稿 geo_closed_loop.md §6 的第 0 步）
;;
;; 约定沿用 geo_probe_gates.il：raw = sprintf "%L"；ACL_lpPX 用 errset 包裹；
;; 报告落 /tmp/opencode/geo_probe/loop_report.json，由调用方归档到 skill/probe_reports/。
;;
;; 安全边界（必须遵守）：
;;   1) 只在 board 副本上跑；本脚本**不保存设计**（save 会取消事务）。
;;   2) 所有写操作包在事务里，末尾 rollback；L3c 的 commit 变体用**补偿动作**移回。
;;   3) 任一 prelude 断言失败 → 全部 L 项标 skipped，不做任何写操作。
;;   4) L5 需 `ipcSleep(8)`（LESSONS:263）。这违反 test/ 套件"单次 ipcSleep <= 1 秒"的
;;      约定，因此本脚本**不属于** skill/allegro_claude_tests.il 回归套件，单独运行。
;;   5) 本脚本会扰动全局 find filter 与选集。已在 prelude 前捕获基线、结束前复原
;;      （ACL_lpCaptureBaseline / ACL_lpRestoreBaseline，门 19 口径）。**但仍不要用
;;      allegro_execute 在用户的 live 板上跑**——只在 batch + board 副本上跑。
;;
;; 范围：L1–L7、L9、L10（batch 可跑）。L8（事务跨调用存活性）**不在本脚本**，必须
;;       live session 两次 allegro_execute，见文件末尾注释。
;; v0.2 增量：
;;   L9  = 属性级可见性矩阵（baseline / 事务内 / 提交后 三态），判定 A' 的边界。
;;         v0.1 的 L2 已证 sym->xy 与 sym->bBox 在事务内可见、pinA->xy 为旧值；
;;         L9 补 pinA->bBox / sym->pins / etchChildren / net->branches / 受控 airgap。
;;   L10 = 紧邻对普查（gap <= 阈值），判定本板能否直接用于 U5 案例生成。
;;         **v0.2 只覆盖 PINS**（pin-to-pin），cline / shape / via 间距未覆盖。
;; v0.4 增量：
;;   L10 = 全板普查重写（U5 v0.12 第 0 步数据补全）：v0.3 的 5 窗口 x FirstN(60) 采样
;;         只覆盖 107/6413 pins 且只留 top5，无法回答"非栅格对占比"。v0.4 选全板 PINS、
;;         按 x 升序 sortcar + dx 提前剪枝，gap <= ACL_lpDumpThr 的对逐对 dump（同网封顶
;;         ACL_lpSameNetCap），预筛半径由全板实测最大 padR 推导。栅格分类/直方图/案例
;;         过滤（dn=1 且 gap<=20）全部离线做，SKILL 侧只 dump 原始数据。
;; v0.5 增量：
;;   L10 = 普查修正：pin refdes 改走 parent->refdes（v0.4 的 component->refdes 几乎全 "?"，
;;         与 ACL_geoObjRefdes 同型的 parent 优先 + component 回退）；预筛封顶 120 -> 400
;;         （maxPadR 133.86 时 v0.4 被截到 145，巨型焊盘远距对漏采；实测扫描 68s，解封可控）；
;;         同网 dump 封顶 1000 -> 2000（本板全量 1687，不再截断）。

ACL_lpOutFile = "/tmp/opencode/geo_probe/loop_report.json"
ACL_lpAcc = nil
ACL_lpGateAcc = nil
ACL_lpGates = nil
ACL_lpDesign = nil
ACL_lpTimeStart = nil
ACL_lpDesignName = nil
ACL_lpUnitsRaw = nil
ACL_lpBlocked = nil
ACL_lpSym = nil
ACL_lpSymXY0 = nil
ACL_lpSymBB0 = nil
ACL_lpPinA = nil
ACL_lpPinB = nil
ACL_lpPinXY0 = nil
ACL_lpPinASrc = nil
ACL_lpMovePt = nil
ACL_lpHugePt = nil
ACL_lpOpenMark = nil
ACL_lpFilter0 = nil
ACL_lpOn0 = nil
ACL_lpSel0 = nil

;; 分阶段执行开关：由 wrapper .scr 在 skill load **之前**设置，例如
;;   ACL_lpOnlyGates = list("L1")
;; 未设置时跑全部门。用 car(errset(...)) 读取：未绑定时 errset 捕获错误返回 nil，
;; car(nil) 为 nil，因此本行既不覆盖 wrapper 预设值，也不会因未绑定而报错。
ACL_lpOnlyGates = car(errset(ACL_lpOnlyGates))

;; v0.2 增量用
ACL_lpPinFar = nil
ACL_lpPinFarSrc = nil
ACL_lpGapThr = 20.0

;; v0.4 L10 全板普查用
ACL_lpDumpThr = 25.0     ;; dump 阈值：比案例阈值(20)宽 5 mil，留分布边界可见性；案例域离线按 20 过滤
ACL_lpSameNetCap = 2000  ;; 同网对 dump 封顶（防同网阵列撑爆报告）；本板全量 1687 < 2000，不截断
ACL_lpL10Iter = 0        ;; 以下为扫描统计（ACL_lpAnchorScan2 与 ACL_lpL10 共享的文件级计数器）
ACL_lpL10Calls = 0
ACL_lpL10GapBad = 0
ACL_lpL10Occ = 0
ACL_lpL10Same = 0

;; ---------------------------------------------------------------- 基础工具

defun(ACL_lpTrunc (s n)
  let( (str)
    str = sprintf(nil "%s" s)
    if(strlen(str) > n then
      strcat(substring(str 1 n) "...TRUNC")
      else str
    )
  )
)

defun(ACL_lpEsc (s)
  let( (str out i n c)
    str = sprintf(nil "%s" s)
    n = strlen(str)
    out = ""
    i = 1
    while(i <= n
      c = substring(str i 1)
      cond(
        (c == "\\" out = strcat(out "\\\\"))
        (c == "\"" out = strcat(out "\\\""))
        (c == "\n" out = strcat(out "\\n"))
        (c == "\r" out = strcat(out "\\r"))
        (c == "\t" out = strcat(out "\\t"))
        (t out = strcat(out c))
      )
      i = i + 1
    )
    out
  )
)

defun(ACL_lpRaw (g)
  sprintf(nil "%L" g)
)

defun(ACL_lpTE (s n)
  ACL_lpEsc(ACL_lpTrunc(s n))
)

defun(ACL_lpPP (label g)
  ACL_lpAcc = cons(list(label ACL_lpTE(ACL_lpRaw(g) 600)) ACL_lpAcc)
  g
)

defun(ACL_lpP (label g)
  ACL_lpGateAcc = cons(list(label ACL_lpTE(ACL_lpRaw(g) 600)) ACL_lpGateAcc)
  g
)

defun(ACL_lpPS (label s)
  ACL_lpGateAcc = cons(list(label ACL_lpTE(s 600)) ACL_lpGateAcc)
)

defun(ACL_lpPX (label fn)
  let( (res)
    res = errset(apply(fn nil))
    if(res then
      ACL_lpP(label car(res))
      car(res)
      else
      ACL_lpP(label "ERRSET: eval raised error")
      nil
    )
  )
)

defun(ACL_lpRunGate (n name fn)
  let( (res)
    ACL_lpGateAcc = nil
    res = errset(apply(fn nil))
    ACL_lpGates = cons(list(n name ACL_lpGateAcc null(res)) ACL_lpGates)
    ;; 增量落盘：某个门卡死/超时时，已完成的门仍然留下报告
    errset(ACL_lpEmitReport())
  )
)

defun(ACL_lpFirstN (lst n)
  let( (out i)
    out = nil
    i = 0
    foreach(x lst
      when(i < n
        out = cons(x out)
        i = i + 1
      )
    )
    reverse(out)
  )
)

defun(ACL_lpObjTypes (lst)
  let( (acc)
    acc = nil
    foreach(x ACL_lpFirstN(lst 20)
      acc = cons(sprintf(nil "%s" x->objType) acc)
    )
    reverse(acc)
  )
)

defun(ACL_lpExpand (bb m)
  when(bb && listp(bb) && length(bb) >= 2
    list(
      list(xCoord(car(bb)) - m yCoord(car(bb)) - m)
      list(xCoord(cadr(bb)) + m yCoord(cadr(bb)) + m)
    )
  )
)

defun(ACL_lpSelKind (kind)
  axlClearSelSet()
  axlSetFindFilter(?enabled list("NOALL" kind) ?onButtons list("NOALL" kind))
  axlAddSelectAll()
  axlGetSelSet()
)

defun(ACL_lpSelBox (kind bb)
  axlClearSelSet()
  axlSetFindFilter(?enabled list("NOALL" kind) ?onButtons list("NOALL" kind))
  axlAddSelectBox(bb)
  axlGetSelSet()
)

;; 区域内容指纹：pins 计数 + 坐标和。用于替代已被门 15 否掉的 rev 计数器。
;; 坐标和是浮点累加，仅作人工比对；判定用 ACL_lpFpChanged（只比 count 与被跟踪 pin 的 xy）。
defun(ACL_lpFingerprint (bb)
  let( (sel cnt sx sy)
    sel = ACL_lpSelBox("PINS" bb)
    cnt = length(sel)
    sx = 0.0
    sy = 0.0
    foreach(p sel
      when(p->xy
        sx = sx + xCoord(p->xy)
        sy = sy + yCoord(p->xy)
      )
    )
    list(cnt sx sy)
  )
)

defun(ACL_lpFpChanged (fp0 fp1)
  let( (chg)
    chg = nil
    when(fp0 && fp1
      when(car(fp0) != car(fp1) chg = t)
      when(ACL_lpPinA
        when(ACL_lpPinA->xy != ACL_lpPinXY0 chg = t)
      )
    )
    chg
  )
)

defun(ACL_lpPtEq (p q)
  and(p q
      xCoord(p) == xCoord(q)
      yCoord(p) == yCoord(q))
)

;; 分阶段执行：ACL_lpOnlyGates 为 nil 时跑全部门，否则只跑列表里的门。
defun(ACL_lpWant (id)
  or(null(ACL_lpOnlyGates) member(id ACL_lpOnlyGates))
)

;; 安全兜底：任何路径退出前把遗留事务回滚。
defun(ACL_lpSafetyRollback ()
  when(ACL_lpOpenMark
    errset(axlDBTransactionRollback(ACL_lpOpenMark))
    ACL_lpOpenMark = nil
  )
  t
)

;; 本脚本会扰动全局 find filter 与选集。门 19 实证：filter 的 enabled/onButtons 是**增量**，
;; 恢复必须以 "NOALL" 前缀开头，否则扰动项残留；选集用 axlAddSelectObject 复原。
;; 因此在任何 selection 之前捕获基线，结束前复原——否则在 live session 里跑会清掉用户状态。
defun(ACL_lpCaptureBaseline ()
  ACL_lpFilter0 = axlGetFindFilter()
  ACL_lpOn0 = axlGetFindFilter(t)
  ACL_lpSel0 = axlGetSelSet()
  list(ACL_lpFilter0 ACL_lpOn0 length(ACL_lpSel0))
)

defun(ACL_lpRestoreBaseline ()
  let( (en ok)
    ok = t
    en = ACL_lpFilter0
    when(en && !member("NOALL" en) en = cons("NOALL" en))
    when(ACL_lpFilter0
      unless(errset(axlSetFindFilter(?enabled en ?onButtons ACL_lpOn0)) ok = nil)
    )
    unless(errset(axlClearSelSet()) ok = nil)
    when(ACL_lpSel0
      unless(errset(axlAddSelectObject(ACL_lpSel0)) ok = nil)
    )
    ok
  )
)

;; axlTransformObject 的 FAILURES 含 "an object is fixed"（以及 pin 缺 UNFIX_PINS、
;; 变换后出 DB extents）。取样到的第一个 symbol 可能是 fixed，直接用会让 L2/L3 拿不到样本。
;; 这里在一次性事务里逐个试，取第一个可变换的，并记录尝试次数。
defun(ACL_lpPickTransformable (cands)
  let( (mark ret tried pick)
    pick = nil
    tried = 0
    foreach(s cands
      unless(pick
        mark = errset(axlDBTransactionStart())
        when(mark && car(mark)
          mark = car(mark)
          tried = tried + 1
          ret = errset(axlTransformObject(s ?move ACL_lpMovePt ?allOrNone t))
          when(ret && car(ret)
            pick = s
            ACL_lpPP("transformable candidate refdes" errset(s->refdes))
            ACL_lpPP("candidate transform ret" car(ret))
            ACL_lpPP("candidate transform ret length" when(listp(car(ret)) length(car(ret))))
          )
          errset(axlDBTransactionRollback(mark))
        )
      )
    )
    ACL_lpPP("transform candidates tried" tried)
    pick
  )
)

;; ---------------------------------------------------------------- 报告输出

defun(ACL_lpEmitProbes (port probes)
  let( (first)
    first = t
    foreach(p probes
      unless(first fprintf(port ",\n"))
      first = nil
      fprintf(port "{\"label\":\"%s\",\"raw\":\"%s\"}" car(p) cadr(p))
    )
    fprintf(port "\n")
  )
)

defun(ACL_lpEmitReport ()
  let( (port first efs)
    port = outfile(ACL_lpOutFile "w")
    unless(port error("ACL_lpEmitReport: cannot open %s" ACL_lpOutFile))
    fprintf(port "{\n")
    fprintf(port "  \"meta\": {\n")
    fprintf(port "    \"script\": \"geo_probe_loop.il\",\n")
    fprintf(port "    \"version\": \"loop_v0.5\",\n")
    fprintf(port "    \"time_start\": \"%s\",\n" ACL_lpTimeStart)
    fprintf(port "    \"design_name\": \"%s\",\n" ACL_lpDesignName)
    fprintf(port "    \"units_raw\": \"%s\",\n" ACL_lpUnitsRaw)
    fprintf(port "    \"blocked\": \"%s\",\n" ACL_lpEsc(or(ACL_lpBlocked "")))
    fprintf(port "    \"only_gates\": \"%s\",\n" ACL_lpEsc(ACL_lpRaw(ACL_lpOnlyGates)))
    fprintf(port "    \"raw_convention\": \"raw = sprintf %%L of return value; ERRSET marker = eval raised error inside errset\",\n")
    fprintf(port "    \"safety\": \"no design save; all writes inside transactions; L3c commit variant restored by compensating move\",\n")
    fprintf(port "    \"L8_note\": \"transaction survival across SKILL termination is NOT covered here - requires live session, two allegro_execute calls\"\n")
    fprintf(port "  },\n")
    fprintf(port "  \"prelude\": [\n")
    ACL_lpEmitProbes(port ACL_lpAcc)
    fprintf(port "  ],\n")
    fprintf(port "  \"gates\": [\n")
    first = t
    foreach(g reverse(ACL_lpGates)
      unless(first fprintf(port ",\n"))
      first = nil
      efs = "null"
      when(cadddr(g) efs = "\"errset-nil\"")
      fprintf(port "    {\"gate\": \"%s\", \"name\": \"%s\", \"error\": %s, \"probes\": [\n" car(g) cadr(g) efs)
      ACL_lpEmitProbes(port caddr(g))
      fprintf(port "    ]}")
    )
    fprintf(port "\n  ]\n}\n")
    close(port)
  )
)

;; ---------------------------------------------------------------- prelude

defun(ACL_lpPrelude ()
  let( (bb syms cands pins dx dy)
    ACL_lpPP("baseline filter/onButtons/selcount" ACL_lpCaptureBaseline())
    ACL_lpPP("axlUIAppMode('inAppMode)" axlUIAppMode('inAppMode))
    when(axlUIAppMode('inAppMode)
      ACL_lpBlocked = "inAppMode active - DB writes blocked (LESSONS:254-261)"
    )
    ACL_lpDesign = axlDBGetDesign()
    ACL_lpPP("axlDBGetDesign()" ACL_lpDesign)
    unless(ACL_lpDesign
      unless(ACL_lpBlocked ACL_lpBlocked = "no design loaded")
    )
    when(ACL_lpDesign && null(ACL_lpBlocked)
      ACL_lpDesignName = sprintf(nil "%L" ACL_lpDesign->name)
      ACL_lpUnitsRaw = ACL_lpEsc(sprintf(nil "%L" axlDBGetDesignUnits()))
      bb = ACL_lpDesign->bBox
      ACL_lpPP("design->bBox" bb)
      unless(bb && listp(bb) && length(bb) >= 2
        ACL_lpBlocked = "design->bBox unusable"
      )
    )
    when(ACL_lpDesign && null(ACL_lpBlocked)
      dx = (xCoord(cadr(bb)) - xCoord(car(bb))) / 100.0
      dy = (yCoord(cadr(bb)) - yCoord(car(bb))) / 100.0
      ACL_lpMovePt = list(dx dy)
      ACL_lpHugePt = list(xCoord(cadr(bb)) * 100.0 yCoord(cadr(bb)) * 100.0)
      ACL_lpPP("movePt (1% of design bbox)" ACL_lpMovePt)
      ACL_lpPP("hugePt (out of extents)" ACL_lpHugePt)

      syms = ACL_lpSelKind("SYMBOLS")
      ACL_lpPP("SYMBOLS selcount" length(syms))
      cands = ACL_lpFirstN(syms 20)
      ACL_lpPP("symbol candidates (first 20)" length(cands))
      ACL_lpSym = ACL_lpPickTransformable(cands)
      unless(ACL_lpSym
        ACL_lpBlocked = "no transformable symbol in first 20 candidates (fixed / rejected / out of extents)"
      )
    )
    when(ACL_lpSym && null(ACL_lpBlocked)
      ACL_lpSymXY0 = ACL_lpSym->xy
      ACL_lpSymBB0 = ACL_lpSym->bBox
      ACL_lpPP("sym->objType" ACL_lpSym->objType)
      ACL_lpPP("sym->refdes" errset(ACL_lpSym->refdes))
      ACL_lpPP("sym->xy baseline" ACL_lpSymXY0)
      ACL_lpPP("sym->bBox baseline" ACL_lpSymBB0)
      ACL_lpPP("sym->?" errset(ACL_lpSym->?))
      ACL_lpPP("sym->isFixed" errset(ACL_lpSym->isFixed))
      ACL_lpPP("sym->fixed" errset(ACL_lpSym->fixed))
      ;; pinA 必须是"被移动 symbol 自己的引脚"，否则 L3 的 moved 判定会**假阴性**
      ;; （窗口里最近的 pin 可能属于相邻器件，不随 symbol 移动）。
      pins = errset(ACL_lpSym->pins)
      when(pins && car(pins) && listp(car(pins)) && length(car(pins)) > 0
        ACL_lpPinA = car(car(pins))
        ACL_lpPinASrc = "sym->pins"
      )
      unless(ACL_lpPinA
        pins = ACL_lpSelBox("PINS" ACL_lpExpand(ACL_lpSymBB0 500))
        ACL_lpPP("PINS in sym window" length(pins))
        ACL_lpPinA = car(pins)
        ACL_lpPinASrc = "window-fallback (may not belong to moved symbol)"
      )
      pins = ACL_lpSelBox("PINS" ACL_lpExpand(ACL_lpSymBB0 500))
      ACL_lpPinB = cadr(pins)
      ;; 远端固定参照 pin：受控 airgap 的另一端必须是不随 symbol 移动的对象。
      ;; 取 design->bBox 最大角附近的窗口；取不到则退回 pinB（并记录来源）。
      ACL_lpPinFar = car(ACL_lpSelBox("PINS" ACL_lpExpand(list(cadr(ACL_lpDesign->bBox) cadr(ACL_lpDesign->bBox)) 2000)))
      if(ACL_lpPinFar then
        ACL_lpPinFarSrc = "far-corner window"
        else
        ACL_lpPinFar = ACL_lpPinB
        ACL_lpPinFarSrc = "fallback pinB (may move with symbol)")
      ACL_lpPP("pinFar source" ACL_lpPinFarSrc)
      ACL_lpPP("pinFar->xy" when(ACL_lpPinFar errset(ACL_lpPinFar->xy)))
      ACL_lpPP("pinA source" ACL_lpPinASrc)
      ACL_lpPP("pinA->xy" when(ACL_lpPinA ACL_lpPinA->xy))
      ACL_lpPP("pinB->xy" when(ACL_lpPinB ACL_lpPinB->xy))
      unless(ACL_lpPinA
        ACL_lpBlocked = "no pin sample"
      )
    )
    when(ACL_lpPinA ACL_lpPinXY0 = ACL_lpPinA->xy)
    ACL_lpPP("blocked" ACL_lpBlocked)
  )
)

;; ---------------------------------------------------------------- L1 事务基本语义

defun(ACL_lpT_L1a () axlDBTransactionStart())
defun(ACL_lpT_L1b () axlDBTransactionMark(ACL_lpOpenMark))
defun(ACL_lpT_L1c () axlDBTransactionOops(ACL_lpOpenMark))
defun(ACL_lpT_L1d () axlDBTransactionRollback(ACL_lpOpenMark))
defun(ACL_lpT_L1e () axlDBTransactionCommit(ACL_lpOpenMark))

defun(ACL_lpL1 ()
  let( (m m2 r)
    ACL_lpPS("purpose" "transaction primitives: mark type, nesting, mark/oops/rollback/commit return shapes")
    m = ACL_lpPX("axlDBTransactionStart() outer" 'ACL_lpT_L1a)
    ACL_lpP("outer mark type" type(m))
    ACL_lpP("outer mark numberp" numberp(m))
    unless(m
      ACL_lpPS("verdict" "transaction unavailable - all write probes skipped")
    )
    when(m
      ACL_lpOpenMark = m
      m2 = errset(axlDBTransactionStart())
      ACL_lpP("nested axlDBTransactionStart() raw" m2)
      ACL_lpP("nested mark numberp" when(m2 numberp(car(m2))))
      ACL_lpPS("note" "Allegro doc: nested marks supported; ACL_progressBegin refuses nesting (allegro_claude.il:1576)")
      ACL_lpPX("axlDBTransactionMark(mark)" 'ACL_lpT_L1b)
      ACL_lpPX("axlDBTransactionOops(mark)" 'ACL_lpT_L1c)
      r = ACL_lpPX("axlDBTransactionRollback(mark)" 'ACL_lpT_L1d)
      ACL_lpP("rollback return is t" r == t)
      ACL_lpPS("note" "rollback returns t/nil but ACL_progressEnd discards it (allegro_claude.il:1644) - action layer must self-verify")
      ACL_lpOpenMark = nil
      m = ACL_lpPX("axlDBTransactionStart() again" 'ACL_lpT_L1a)
      when(m
        ACL_lpOpenMark = m
        ACL_lpPX("axlDBTransactionCommit(mark)" 'ACL_lpT_L1e)
        ACL_lpOpenMark = nil
      )
    )
  )
)

;; ---------------------------------------------------------------- L2 = U1a 撤销可靠性

defun(ACL_lpL2 ()
  let( (mark ret rb)
    ACL_lpPS("purpose" "U1a: does rollback restore a moved symbol; does the dbid survive; allOrNone failure shape")
    unless(ACL_lpSym
      ACL_lpPS("verdict" "skipped - no symbol sample")
    )
    when(ACL_lpSym
      mark = axlDBTransactionStart()
      ACL_lpP("mark" mark)
      when(mark
        ACL_lpOpenMark = mark
        ret = errset(axlTransformObject(ACL_lpSym ?move ACL_lpMovePt ?allOrNone t))
        ACL_lpP("transform ret raw" ret)
        ACL_lpP("transform ret listp" when(ret listp(car(ret))))
        ACL_lpP("transform ret length" when(ret && listp(car(ret)) length(car(ret))))
        ACL_lpPS("note" "axlTransformObject RETURNS: list of transformed objects or nil; FAILURES: object not transformable / fixed / pin without UNFIX_PINS / outside DB extents")
        ACL_lpP("sym->xy after move (in tx)" errset(ACL_lpSym->xy))
        ACL_lpP("sym->bBox after move (in tx)" errset(ACL_lpSym->bBox))
        ACL_lpP("in-tx xy differs from baseline" and(ACL_lpSym->xy !ACL_lpPtEq(ACL_lpSym->xy ACL_lpSymXY0)))
        rb = errset(axlDBTransactionRollback(mark))
        ACL_lpOpenMark = nil
        ACL_lpP("rollback ret raw" rb)
        ACL_lpP("sym->xy after rollback" errset(ACL_lpSym->xy))
        ACL_lpP("sym->bBox after rollback" errset(ACL_lpSym->bBox))
        ACL_lpP("xy restored to baseline" ACL_lpPtEq(ACL_lpSym->xy ACL_lpSymXY0))
        ACL_lpP("bBox restored to baseline" ACL_lpSym->bBox == ACL_lpSymBB0)
        ACL_lpP("sym->objType after rollback" errset(ACL_lpSym->objType))
        ACL_lpP("sym->? after rollback (dbid validity)" errset(ACL_lpSym->?))
        ACL_lpP("pinA->xy after rollback" when(ACL_lpPinA errset(ACL_lpPinA->xy)))
        ACL_lpP("pinA xy restored" when(ACL_lpPinA ACL_lpPtEq(ACL_lpPinA->xy ACL_lpPinXY0)))
      )
      unless(mark
        ACL_lpPS("verdict" "transaction start failed - see L1")
      )
      ;; L2c: allOrNone 语义 + 出界失败形态
      mark = axlDBTransactionStart()
      when(mark
        ACL_lpOpenMark = mark
        ACL_lpP("L2c transform out-of-extents allOrNone=t" errset(axlTransformObject(ACL_lpSym ?move ACL_lpHugePt ?allOrNone t)))
        ACL_lpP("L2c sym->xy after huge move" errset(ACL_lpSym->xy))
        ACL_lpP("L2c transform out-of-extents allOrNone=nil" errset(axlTransformObject(ACL_lpSym ?move ACL_lpHugePt ?allOrNone nil)))
        ACL_lpP("L2c sym->xy after huge move 2" errset(ACL_lpSym->xy))
        errset(axlDBTransactionRollback(mark))
        ACL_lpOpenMark = nil
        ACL_lpP("L2c xy after rollback" errset(ACL_lpSym->xy))
        ACL_lpP("L2c xy restored" ACL_lpPtEq(ACL_lpSym->xy ACL_lpSymXY0))
      )
    )
  )
)

;; ---------------------------------------------------------------- L3 = U1b 事务内可见性（架构分叉点）

defun(ACL_lpL3 ()
  let( (mark sel cnt air fp0 fp1 chg)
    ACL_lpPS("purpose" "U1b: can perception see uncommitted geometry inside an open transaction (limbo, LESSONS:94-101)")
    ACL_lpPS("raw proxy" "selection + axlAirGap stands in for ACL_geoQueryBox/ACL_geoGap (not implemented yet)")
    unless(ACL_lpSym && ACL_lpPinA
      ACL_lpPS("verdict" "skipped - no samples")
    )
    when(ACL_lpSym && ACL_lpPinA
      fp0 = ACL_lpFingerprint(ACL_lpExpand(ACL_lpSymBB0 500))
      ACL_lpP("fingerprint baseline" fp0)
      mark = axlDBTransactionStart()
      ACL_lpP("mark" mark)
      when(mark
        ACL_lpOpenMark = mark
        ACL_lpP("transform ret" errset(axlTransformObject(ACL_lpSym ?move ACL_lpMovePt ?allOrNone t)))
        ;; 事务内、不提交，直接读
        sel = ACL_lpSelBox("PINS" ACL_lpExpand(ACL_lpSymBB0 500))
        cnt = length(sel)
        ACL_lpP("inTx window pin count" cnt)
        ACL_lpP("inTx pinA->xy" errset(ACL_lpPinA->xy))
        ACL_lpP("inTx pinA xy moved" !ACL_lpPtEq(ACL_lpPinA->xy ACL_lpPinXY0))
        ACL_lpP("inTx sym->xy" errset(ACL_lpSym->xy))
        when(ACL_lpPinB
          ACL_lpP("inTx airgap(pinA pinB)" errset(axlAirGap(ACL_lpPinA ACL_lpPinB)))
        )
        fp1 = ACL_lpFingerprint(ACL_lpExpand(ACL_lpSymBB0 500))
        ACL_lpP("inTx fingerprint" fp1)
        ACL_lpP("inTx fingerprint changed" ACL_lpFpChanged(fp0 fp1))
        errset(axlDBTransactionRollback(mark))
        ACL_lpOpenMark = nil
        ACL_lpP("after rollback pinA->xy" errset(ACL_lpPinA->xy))
        ACL_lpP("after rollback fingerprint" ACL_lpFingerprint(ACL_lpExpand(ACL_lpSymBB0 500)))
      )
      ;; L3c: commit 变体 + 补偿动作复原（架构 B 的可行性）
      mark = axlDBTransactionStart()
      when(mark
        ACL_lpOpenMark = mark
        ACL_lpP("L3c transform ret" errset(axlTransformObject(ACL_lpSym ?move ACL_lpMovePt ?allOrNone t)))
        ACL_lpP("L3c commit ret" errset(axlDBTransactionCommit(mark)))
        ACL_lpOpenMark = nil
        ACL_lpP("L3c post-commit sym->xy" errset(ACL_lpSym->xy))
        ACL_lpP("L3c post-commit pinA->xy" errset(ACL_lpPinA->xy))
        ACL_lpP("L3c post-commit fingerprint" ACL_lpFingerprint(ACL_lpExpand(ACL_lpSymBB0 500)))
        when(ACL_lpPinB
          ACL_lpP("L3c post-commit airgap" errset(axlAirGap(ACL_lpPinA ACL_lpPinB)))
        )
        ;; 补偿动作：反向 move（架构 B 依赖它）
        ACL_lpP("L3c compensating move ret"
          errset(axlTransformObject(ACL_lpSym ?move list(-xCoord(ACL_lpMovePt) -yCoord(ACL_lpMovePt)) ?allOrNone t)))
        ACL_lpP("L3c xy after compensate" errset(ACL_lpSym->xy))
        ACL_lpP("L3c compensate restored baseline" ACL_lpPtEq(ACL_lpSym->xy ACL_lpSymXY0))
        ACL_lpP("L3c pinA xy after compensate" errset(ACL_lpPinA->xy))
        ACL_lpP("L3c pinA restored" ACL_lpPtEq(ACL_lpPinA->xy ACL_lpPinXY0))
      )
      ACL_lpPS("verdict key" "require BOTH inTx sym->xy moved AND inTx pinA xy moved = t, plus post-commit moved = t -> limbo refuted, architecture A viable; inTx = nil AND post-commit = t -> limbo confirmed, architecture A dead, only B (commit + compensate)")
      ACL_lpPS("pinA source" ACL_lpPinASrc)
      ACL_lpPS("caution" "if pinA source is window-fallback, the pinA moved verdict can be a FALSE NEGATIVE - judge by sym->xy in that case")
    )
  )
)

;; ---------------------------------------------------------------- L4 = U1c-1 选集/filter 是否随回滚复原

defun(ACL_lpL4 ()
  let( (mark f0 f0t s0 sel)
    ACL_lpPS("purpose" "U1c-1: do find filter and selection set revert on rollback (batch-testable half of U1c)")
    ACL_lpPS("U1c-2 note" "cancel semantics NOT testable here - batch has no Esc; needs live session")
    f0 = axlGetFindFilter()
    f0t = axlGetFindFilter(t)
    ACL_lpP("filter baseline" f0)
    ACL_lpP("filter onButtons baseline" f0t)
    axlClearSelSet()
    axlSetFindFilter(?enabled list("NOALL" "PINS") ?onButtons list("NOALL" "PINS"))
    axlAddSelectBox(ACL_lpExpand(ACL_lpSymBB0 500))
    s0 = axlGetSelSet()
    ACL_lpP("selection baseline count" length(s0))
    mark = axlDBTransactionStart()
    when(mark
      ACL_lpOpenMark = mark
      axlClearSelSet()
      axlSetFindFilter(?enabled list("NOALL" "VIAS") ?onButtons list("NOALL" "VIAS"))
      axlAddSelectAll()
      sel = axlGetSelSet()
      ACL_lpP("in-tx disturbed via count" length(sel))
      ACL_lpP("in-tx filter" axlGetFindFilter())
      errset(axlDBTransactionRollback(mark))
      ACL_lpOpenMark = nil
      ACL_lpP("post-rollback filter" axlGetFindFilter())
      ACL_lpP("post-rollback onButtons" axlGetFindFilter(t))
      ACL_lpP("post-rollback sel count" length(axlGetSelSet()))
      ACL_lpP("filter equals baseline" axlGetFindFilter() == f0)
      ACL_lpP("onButtons equals baseline" axlGetFindFilter(t) == f0t)
    )
    unless(mark
      ACL_lpPS("verdict" "skipped - transaction start failed")
    )
    ACL_lpPS("note" "gate 19: filter enabled/onButtons are incremental - restore must start with NOALL prefix")
  )
)

;; ---------------------------------------------------------------- L5 = U1d 回滚后 DRC 新鲜度

defun(ACL_lpT_L5a () axlDRCGetCount())
defun(ACL_lpT_L5b () length(ACL_lpSelKind("DRCS")))

defun(ACL_lpL5 ()
  let( (mark c0 c1 c2)
    ACL_lpPS("purpose" "U1d: is the DRC count consistent right after rollback, or is a full drcupdate + sleep required")
    c0 = ACL_lpPX("axlDRCGetCount() baseline" 'ACL_lpT_L5a)
    ACL_lpPX("DRCS filter count baseline" 'ACL_lpT_L5b)
    mark = axlDBTransactionStart()
    when(mark
      ACL_lpOpenMark = mark
      ACL_lpP("transform ret" errset(axlTransformObject(ACL_lpSym ?move ACL_lpMovePt ?allOrNone t)))
      ACL_lpPX("axlDRCGetCount() in-tx" 'ACL_lpT_L5a)
      errset(axlDBTransactionRollback(mark))
      ACL_lpOpenMark = nil
      c1 = ACL_lpPX("axlDRCGetCount() right after rollback" 'ACL_lpT_L5a)
      ACL_lpPX("DRCS filter count right after rollback" 'ACL_lpT_L5b)
      axlShellPost("drcupdate")
      ipcSleep(8)
      c2 = ACL_lpPX("axlDRCGetCount() after drcupdate+ipcSleep(8)" 'ACL_lpT_L5a)
      ACL_lpPX("DRCS filter count after drcupdate" 'ACL_lpT_L5b)
      ACL_lpP("baseline vs right-after-rollback equal" c0 == c1)
      ACL_lpP("right-after-rollback vs after-drcupdate equal" c1 == c2)
      ACL_lpPS("verdict key" "if right-after-rollback != after-drcupdate, every rollback costs a full-board drcupdate + 5-8s")
      ACL_lpPS("caution" "LESSONS:243 create-path DRC flag is conservative; LESSONS:248 find-filter keyword is DRCS, not DRCERRORS")
    )
    unless(mark
      ACL_lpPS("verdict" "skipped - transaction start failed")
    )
  )
)

;; ---------------------------------------------------------------- L6 = U2 重测延迟（raw 代理）

defun(ACL_lpL6 ()
  let( (i t0 t1 c0 c1 bb small)
    ACL_lpPS("purpose" "U2: re-measure latency magnitude using the raw proxy path (gate 7: SKILL clock is 1s granularity)")
    unless(ACL_lpSym
      ACL_lpPS("verdict" "skipped - no symbol sample")
    )
    when(ACL_lpSym
      small = ACL_lpExpand(ACL_lpSymBB0 500)
      bb = ACL_lpDesign->bBox
      i = 0
      t0 = stringToTime(getCurrentTime())
      c0 = cputime()
      while(i < 200
        ACL_lpSelBox("PINS" small)
        i = i + 1
      )
      c1 = cputime()
      t1 = stringToTime(getCurrentTime())
      ACL_lpP("200x small-window select cputime s" c1 - c0)
      ACL_lpP("200x small-window select wall s" t1 - t0)
      i = 0
      t0 = stringToTime(getCurrentTime())
      c0 = cputime()
      while(i < 20
        ACL_lpSelBox("PINS" bb)
        i = i + 1
      )
      c1 = cputime()
      t1 = stringToTime(getCurrentTime())
      ACL_lpP("20x design-bbox select cputime s" c1 - c0)
      ACL_lpP("20x design-bbox select wall s" t1 - t0)
      ACL_lpPS("note" "gate 18 reference: full-board window select ~0.95 s/call; ms-precision timing is not available in SKILL")
    )
  )
)

;; ---------------------------------------------------------------- L7 = U4 内容指纹（替代 rev 计数器）

defun(ACL_lpL7 ()
  let( (mark fp0 fp1 fp2 chg t0 c0 c1)
    ACL_lpPS("purpose" "U4: content fingerprint feasibility - gate 15 proved design->rev/revCount/changeCount are all nil")
    unless(ACL_lpSym
      ACL_lpPS("verdict" "skipped - no symbol sample")
    )
    when(ACL_lpSym
      fp0 = ACL_lpFingerprint(ACL_lpExpand(ACL_lpSymBB0 500))
      ACL_lpP("fingerprint baseline (window)" fp0)
      mark = axlDBTransactionStart()
      when(mark
        ACL_lpOpenMark = mark
        ACL_lpP("transform ret" errset(axlTransformObject(ACL_lpSym ?move ACL_lpMovePt ?allOrNone t)))
        fp1 = ACL_lpFingerprint(ACL_lpExpand(ACL_lpSymBB0 500))
        ACL_lpP("fingerprint after move (in tx)" fp1)
        chg = ACL_lpFpChanged(fp0 fp1)
        ACL_lpP("fingerprint detected change" chg)
        errset(axlDBTransactionRollback(mark))
        ACL_lpOpenMark = nil
        fp2 = ACL_lpFingerprint(ACL_lpExpand(ACL_lpSymBB0 500))
        ACL_lpP("fingerprint after rollback" fp2)
        ACL_lpP("fingerprint back to baseline" !ACL_lpFpChanged(fp0 fp2))
      )
      unless(mark
        ACL_lpPS("verdict" "skipped - transaction start failed")
      )
      ;; 全板指纹成本
      t0 = stringToTime(getCurrentTime())
      c0 = cputime()
      ACL_lpP("full-board fingerprint" ACL_lpFingerprint(ACL_lpDesign->bBox))
      c1 = cputime()
      t1 = stringToTime(getCurrentTime())
      ACL_lpP("full-board fingerprint cputime s" c1 - c0)
      ACL_lpP("full-board fingerprint wall s" t1 - t0)
      ACL_lpPS("verdict key" "if a window fingerprint detects a single-object move cheaply, freshness can be contract-carried by the action layer (actionId + affected bbox) instead of DB-side detection")
    )
  )
)

;; ---------------------------------------------------------------- v0.2 增量辅助

defun(ACL_lpSig (x)
  if(x then sprintf(nil "%L" car(x)) else "UNREADABLE")
)

;; 固定顺序的读数集合；用 errset 包裹，读不到即记 UNREADABLE。
defun(ACL_lpReadSet ()
  list(
    list("sym->xy" errset(ACL_lpSym->xy))
    list("sym->bBox" errset(ACL_lpSym->bBox))
    list("pinA->xy" errset(ACL_lpPinA->xy))
    list("pinA->bBox" errset(ACL_lpPinA->bBox))
    list("sym->pins length" errset(length(ACL_lpSym->pins)))
    list("sym->etchChildren length" errset(length(ACL_lpSym->etchChildren)))
    list("etchChild0->bBox" errset(car(ACL_lpSym->etchChildren)->bBox))
    list("pinA->net->branches length" errset(length(ACL_lpPinA->net->branches)))
    list("airgap(pinA,pinFar)" errset(axlAirGap(ACL_lpPinA ACL_lpPinFar)))
  )
)

defun(ACL_lpZip3 (a b c)
  let( (out)
    out = nil
    while(a && b && c
      out = cons(list(car(car(a)) ACL_lpSig(cadr(car(a))) ACL_lpSig(cadr(car(b))) ACL_lpSig(cadr(car(c)))) out)
      a = cdr(a)
      b = cdr(b)
      c = cdr(c)
    )
    reverse(out)
  )
)

defun(ACL_lpVisVerdict (row)
  let( (sb si sp)
    sb = cadr(row)
    si = caddr(row)
    sp = cadddr(row)
    cond(
      (equal(si "UNREADABLE") "unreadable")
      (!equal(si sb) && equal(si sp) "VISIBLE")
      (equal(si sb) && !equal(sp sb) "STALE")
      (equal(si sb) && equal(sp sb) "unchanged")
      (t "INCONSISTENT")
    )
  )
)

;; ---------------------------------------------------------------- L9 属性级可见性矩阵（A' 边界）

defun(ACL_lpL9 ()
  let( (base inTx post mark row)
    ACL_lpPS("purpose" "attribute-level visibility matrix: baseline vs in-transaction vs post-commit (A' boundary)")
    ACL_lpPS("method" "one tx: move -> read in-tx -> commit -> read post -> compensating move back")
    unless(ACL_lpSym && ACL_lpPinA
      ACL_lpPS("verdict" "skipped - no samples")
    )
    when(ACL_lpSym && ACL_lpPinA
      base = ACL_lpReadSet()
      mark = axlDBTransactionStart()
      unless(mark
        ACL_lpPS("verdict" "skipped - transaction start failed")
      )
      when(mark
        ACL_lpOpenMark = mark
        ACL_lpP("transform ret" errset(axlTransformObject(ACL_lpSym ?move ACL_lpMovePt ?allOrNone t)))
        inTx = ACL_lpReadSet()
        ACL_lpP("commit ret" errset(axlDBTransactionCommit(mark)))
        ACL_lpOpenMark = nil
        post = ACL_lpReadSet()
        ACL_lpP("compensate ret" errset(axlTransformObject(ACL_lpSym ?move list(-xCoord(ACL_lpMovePt) -yCoord(ACL_lpMovePt)) ?allOrNone t)))
        ACL_lpP("restored baseline xy" ACL_lpPtEq(ACL_lpSym->xy ACL_lpSymXY0))
        ACL_lpP("pinFar source" ACL_lpPinFarSrc)
        foreach(row ACL_lpZip3(base inTx post)
          ACL_lpPS(strcat("matrix " car(row))
                   strcat("verdict=" ACL_lpVisVerdict(row)
                          " | base=" cadr(row)
                          " | inTx=" caddr(row)
                          " | post=" cadddr(row)))
        )
        ACL_lpPS("verdict key" "VISIBLE = in-tx already reflects the move; STALE = in-tx still baseline, only post-commit updates; INCONSISTENT = in-tx differs from both")
        ACL_lpPS("A' rule" "A' survives only if pinA->bBox or airgap(pinA,pinFar) is VISIBLE; if both STALE, A' can only verify that the move happened, never a clearance -> drop A' and verify after commit (architecture B)")
      )
    )
  )
)

;; ---------------------------------------------------------------- L9b airgap 跨类事务内可见性

;; 只保留 ETCH 类的对象（LESSONS: airgap 对非 ETCH shape 返回 nil）
defun(ACL_lpEtchObjs (lst)
  let( (out lay)
    out = nil
    foreach(o lst
      lay = errset(o->layer)
      when(lay && car(lay) && stringp(car(lay))
        when(equal(car(parseString(car(lay) "/")) "ETCH")
          out = cons(o out))
      )
    )
    reverse(out)
  )
)

;; 在候选里挑与 pin 间距最小者（保证"移动"能改变读数，测试才有灵敏度）
defun(ACL_lpPickClosest (pin cands)
  let( (best bestG g)
    best = nil
    bestG = nil
    foreach(c cands
      g = errset(axlAirGap(pin c))
      when(g && car(g) && listp(car(g)) && length(car(g)) >= 3 && numberp(caddr(car(g)))
        when(null(bestG) || caddr(car(g)) < bestG
          bestG = caddr(car(g))
          best = c)
      )
    )
    list(best bestG)
  )
)

;; 固定读数集合（base / inTx / post 三次调用顺序一致）
;; CONTROL 两行用不动的 pinFar：若它们在事务内也变了，说明整组读数不可信。
defun(ACL_lpL9bReads (cline shape)
  let( (r)
    r = nil
    when(cline
      r = cons(list("airgap(pinA,cline)" errset(axlAirGap(ACL_lpPinA cline))) r)
      r = cons(list("airgap(pinFar,cline) CONTROL" errset(axlAirGap(ACL_lpPinFar cline))) r))
    when(shape
      r = cons(list("airgap(pinA,shape)" errset(axlAirGap(ACL_lpPinA shape))) r)
      r = cons(list("airgap(pinFar,shape) CONTROL" errset(axlAirGap(ACL_lpPinFar shape))) r))
    reverse(r)
  )
)

defun(ACL_lpL9b ()
  let( (win clines shapes ecl esh pickC pickS cline shape base inTx post mark row)
    ACL_lpPS("purpose" "airgap in-transaction visibility across object classes: pin-vs-cline and pin-vs-shape")
    ACL_lpPS("method" "one tx: move -> read in-tx -> commit -> read post -> compensating move back")
    unless(ACL_lpSym && ACL_lpPinA
      ACL_lpPS("verdict" "skipped - no samples")
    )
    when(ACL_lpSym && ACL_lpPinA
      win = ACL_lpExpand(ACL_lpSymBB0 500)
      clines = errset(ACL_lpSelBox("CLINES" win))
      shapes = errset(ACL_lpSelBox("SHAPES" win))
      ACL_lpP("CLINES in window" when(clines && car(clines) length(car(clines))))
      ACL_lpP("SHAPES in window" when(shapes && car(shapes) length(car(shapes))))
      ecl = when(clines && car(clines) ACL_lpEtchObjs(car(clines)))
      esh = when(shapes && car(shapes) ACL_lpEtchObjs(car(shapes)))
      ACL_lpP("ETCH clines" length(ecl))
      ACL_lpP("ETCH shapes" length(esh))
      pickC = ACL_lpPickClosest(ACL_lpPinA ACL_lpFirstN(ecl 30))
      pickS = ACL_lpPickClosest(ACL_lpPinA ACL_lpFirstN(esh 30))
      cline = car(pickC)
      shape = car(pickS)
      ACL_lpP("picked cline objType" when(cline errset(cline->objType)))
      ACL_lpP("picked cline layer" when(cline errset(cline->layer)))
      ACL_lpP("picked cline baseline gap to pinA" cadr(pickC))
      ACL_lpP("picked shape objType" when(shape errset(shape->objType)))
      ACL_lpP("picked shape layer" when(shape errset(shape->layer)))
      ACL_lpP("picked shape baseline gap to pinA" cadr(pickS))
      unless(cline || shape
        ACL_lpPS("verdict" "skipped - no ETCH cline and no ETCH shape near the symbol")
      )
      when(cline || shape
        base = ACL_lpL9bReads(cline shape)
        mark = axlDBTransactionStart()
        unless(mark
          ACL_lpPS("verdict" "skipped - transaction start failed")
        )
        when(mark
          ACL_lpOpenMark = mark
          ACL_lpP("transform ret" errset(axlTransformObject(ACL_lpSym ?move ACL_lpMovePt ?allOrNone t)))
          inTx = ACL_lpL9bReads(cline shape)
          ACL_lpP("commit ret" errset(axlDBTransactionCommit(mark)))
          ACL_lpOpenMark = nil
          post = ACL_lpL9bReads(cline shape)
          ACL_lpP("compensate ret" errset(axlTransformObject(ACL_lpSym ?move list(-xCoord(ACL_lpMovePt) -yCoord(ACL_lpMovePt)) ?allOrNone t)))
          ACL_lpP("restored baseline xy" ACL_lpPtEq(ACL_lpSym->xy ACL_lpSymXY0))
          foreach(row ACL_lpZip3(base inTx post)
            ACL_lpPS(strcat("matrix " car(row))
                     strcat("verdict=" ACL_lpVisVerdict(row)
                            " | base=" cadr(row)
                            " | inTx=" caddr(row)
                            " | post=" cadddr(row)))
          )
          ACL_lpPS("verdict key" "pin-vs-cline / pin-vs-shape VISIBLE -> A' can use airgap across classes; STALE -> A' limited to pin-pin; CONTROL rows must read 'unchanged' or the whole reading is invalid")
        )
      )
    )
  )
)

;; ---------------------------------------------------------------- L10 紧邻对普查（U5 案例来源）
;;
;; v0.4 全板普查（U5 v0.12 协议第 0 步数据补全）。v0.3 的 5 窗口 x FirstN(60) 采样只覆盖
;; 107/6413 pins、只留 top5，无法回答"非栅格对占比是否 >= 50%"。v0.4：
;;   1) 选全板 PINS（axlAddSelectAll，无窗口无截断）；
;;   2) 预取 xy 与 padR（pin->bBox 半宽/半高较大者，圆盘近似），按 x 升序 sortcar；
;;   3) 逐锚点扫描：dx > prefR 即停（升序保证其后元素只会更远），中心距 <= prefR 才调
;;      axlAirGap（C 调用是运行时间主导项）；
;;   4) prefR = ACL_lpDumpThr + 2*maxPadR（全板实测），封顶 400（安全上限防病态 padR
;;      拖垮运行时间）；封顶命中会 dump 警告行（巨型焊盘的远距对可能漏采）；
;;   5) gap <= ACL_lpDumpThr 的对逐对 dump 一行（label "pair N"，含 gap/dn/dxdy/xy/net/
;;      refdes）；同网对封顶 ACL_lpSameNetCap，异网对不封顶；
;;   6) 排序扫描保证每个无序对恰访问一次 —— 去重无需离线做；
;;   7) 栅格分类/直方图/案例过滤（gap<=20 且 dn=1）全部离线做，SKILL 侧只 dump 原始数据；
;;   8) 每 1000 锚点增量落盘（合成门条目 + EmitReport），单锚点 errset 隔离防崩。

;; v0.5 pin 的 refdes：先 parent（symbol）->refdes，失败再 component->refdes。
;; 与 ACL_geoObjRefdes(allegro_claude.il) 同型 —— v0.4 直接走 pin->component->refdes
;; 几乎全 "?"，parent 路径才是有效路径。
defun(ACL_lpPinRefdes (p)
  let( (r par c)
    r = nil
    par = errset(p->parent)
    when(par && car(par)
      r = car(errset(car(par)->refdes))
    )
    unless(r && stringp(r)
      c = errset(p->component)
      when(c && car(c)
        r = car(errset(car(c)->refdes))
      )
    )
    if(r && stringp(r) then r else "?")
  )
)

;; v0.4 单对记录：一行字符串。net/refdes 读取失败记 "?"（errset 捕获，不中断）。
defun(ACL_lpPairRec (ap op ax ay ox oy dx dy g dn)
  let( (r na nb ra rb)
    r = car(errset(ap->net->name))
    na = if(r && stringp(r) then r else "?")
    r = car(errset(op->net->name))
    nb = if(r && stringp(r) then r else "?")
    ra = ACL_lpPinRefdes(ap)
    rb = ACL_lpPinRefdes(op)
    sprintf(nil "g=%L dn=%d dxdy=(%L %L) A=(%L %L) B=(%L %L) nA=%s nB=%s rA=%s rB=%s"
            g dn dx dy ax ay ox oy na nb ra rb)
  )
)

;; v0.4 单锚点扫描：restL 为按 x 升序的 (x y obj) 列表（仅含锚点之后的元素）。
;; 返回该锚点的记录列表，每项 (dn 记录字符串)；统计走文件级计数器 ACL_lpL10*。
defun(ACL_lpAnchorScan2 (ax ay ap restL prefR)
  let( (out e ox oy op dx dy d2 stop gres g sn)
    out = nil
    e = restL
    stop = nil
    while(e && !stop
      ox = car(car(e))
      oy = cadr(car(e))
      op = caddr(car(e))
      ACL_lpL10Iter = ACL_lpL10Iter + 1
      dx = ox - ax
      when(dx > prefR stop = t)
      unless(stop
        dy = oy - ay
        d2 = dx * dx + dy * dy
        when(d2 <= prefR * prefR
          ACL_lpL10Calls = ACL_lpL10Calls + 1
          gres = errset(axlAirGap(ap op))
          if(gres && car(gres) && listp(car(gres)) && length(car(gres)) >= 3 && numberp(caddr(car(gres)))
            then
            g = caddr(car(gres))
            ACL_lpL10Occ = ACL_lpL10Occ + 1
            when(g <= ACL_lpDumpThr
              sn = errset(equal(ap->net op->net))
              if(sn && !car(sn) then
                out = cons(list(1 ACL_lpPairRec(ap op ax ay ox oy dx dy g 1)) out)
                else
                ACL_lpL10Same = ACL_lpL10Same + 1
                when(ACL_lpL10Same <= ACL_lpSameNetCap
                  out = cons(list(0 ACL_lpPairRec(ap op ax ay ox oy dx dy g 0)) out)
                )
              )
            )
            else
            ACL_lpL10GapBad = ACL_lpL10GapBad + 1
          )
        )
        e = cdr(e)
      )
    )
    reverse(out)
  )
)

defun(ACL_lpL10 ()
  let( (selres pins pl p pv pxy bres bbx w h padR maxPadR prefR capPrefR
         selTypes r nNoBB a ax ay ap restL ares rc pairIdx nAnchor nOk nErr
         nDiffDump nSel elapsed t0 c1)
    ACL_lpPS("purpose" "full-board close-pair census for U5 case generation, complete dump for offline grid classification")
    ACL_lpPS("method" "select ALL pins, sort by x ascending, per-anchor scan with early break on dx, per-pair axlAirGap, one probe line per dumped pair")
    ACL_lpP("case threshold (design units)" ACL_lpGapThr)
    ACL_lpP("dump threshold (design units)" ACL_lpDumpThr)
    ACL_lpP("same-net dump cap" ACL_lpSameNetCap)
    unless(ACL_lpDesign
      ACL_lpPS("verdict" "skipped - no design")
    )
    when(ACL_lpDesign
      t0 = cputime()
      ACL_lpL10Iter = 0
      ACL_lpL10Calls = 0
      ACL_lpL10GapBad = 0
      ACL_lpL10Occ = 0
      ACL_lpL10Same = 0
      selres = errset(ACL_lpSelKind("PINS"))
      if(selres then
        pins = car(selres)
        nSel = length(pins)
        ACL_lpP("pins selected (axlAddSelectAll)" nSel)
        ;; 选集类型抽查（first 20）：验证 find filter 没有混入非 pin 对象
        selTypes = nil
        foreach(p ACL_lpFirstN(pins 20)
          r = car(errset(p->objType))
          when(r && !member(r selTypes) selTypes = cons(r selTypes))
        )
        ACL_lpP("selected objTypes (first 20 sampled)" selTypes)
        ;; 预取 xy 与 padR（一次），后续只做算术比较
        pl = nil
        nNoBB = 0
        maxPadR = 0.0
        foreach(p pins
          pv = errset(p->xy)
          if(pv && car(pv) then
            pxy = car(pv)
            bres = errset(p->bBox)
            padR = 0.0
            if(bres && car(bres) && listp(car(bres)) && length(car(bres)) >= 2 then
              bbx = car(bres)
              w = (xCoord(cadr(bbx)) - xCoord(car(bbx))) / 2.0
              h = (yCoord(cadr(bbx)) - yCoord(car(bbx))) / 2.0
              padR = max(w h)
              else
              nNoBB = nNoBB + 1
            )
            when(padR > maxPadR maxPadR = padR)
            pl = cons(list(xCoord(pxy) yCoord(pxy) p) pl)
          )
        )
        ACL_lpP("pins with xy (anchors)" length(pl))
        ACL_lpP("pins skipped (nil xy)" nSel - length(pl))
        ACL_lpP("pins without bBox (padR=0)" nNoBB)
        ACL_lpP("max padR measured (pin bBox half-extent)" maxPadR)
        ;; 预筛半径：dump 阈值 + 两个 padR；封顶防巨型焊盘拖垮运行时间
        capPrefR = 400.0
        prefR = ACL_lpDumpThr + 2.0 * maxPadR
        when(prefR > capPrefR
          ACL_lpPS("prefilter warning" strcat("maxPadR " sprintf(nil "%L" maxPadR)
                                              " -> prefR wanted " sprintf(nil "%L" prefR)
                                              " capped at " sprintf(nil "%L" capPrefR)
                                              " : mega-pad far pairs may be missed"))
          prefR = capPrefR
        )
        ACL_lpP("xy prefilter radius (center distance)" prefR)
        ;; 按 x 升序排序（提前剪枝的前提）；排序扫描保证每个无序对恰访问一次
        pl = sortcar(pl 'lessp)
        a = pl
        nAnchor = 0
        nOk = 0
        nErr = 0
        nDiffDump = 0
        pairIdx = 0
        while(a
          ax = car(car(a))
          ay = cadr(car(a))
          ap = caddr(car(a))
          restL = cdr(a)
          nAnchor = nAnchor + 1
          ;; 逐 anchor 隔离：单个 pin 出错不会中断普查，且能定位到具体对象
          ares = errset(ACL_lpAnchorScan2(ax ay ap restL prefR))
          if(ares then
            nOk = nOk + 1
            foreach(rc car(ares)
              pairIdx = pairIdx + 1
              when(car(rc) == 1 nDiffDump = nDiffDump + 1)
              ACL_lpPS(sprintf(nil "pair %d" pairIdx) cadr(rc))
            )
            else
            nErr = nErr + 1
            ACL_lpPS(sprintf(nil "anchor error #%d" nErr)
                     sprintf(nil "anchor scan raised after pair %d" pairIdx))
          )
          when(mod(nAnchor 1000) == 0
            elapsed = cputime() - t0
            ACL_lpPS("progress" sprintf(nil "anchors=%d pairs=%d elapsed=%Ls" nAnchor pairIdx elapsed))
            ;; 增量落盘：把进行中的门合成临时条目写进报告再摘掉，崩了也有已 dump 的对
            ACL_lpGates = cons(list("L10" "close_pair_census_U5" ACL_lpGateAcc nil) ACL_lpGates)
            errset(ACL_lpEmitReport())
            ACL_lpGates = cdr(ACL_lpGates)
          )
          a = cdr(a)
        )
        c1 = cputime()
        ACL_lpP("anchors scanned" nAnchor)
        ACL_lpP("anchors OK" nOk)
        ACL_lpP("anchor scan errors (errset nil)" nErr)
        ACL_lpP("inner iterations (early-break scan)" ACL_lpL10Iter)
        ACL_lpP("airgap calls" ACL_lpL10Calls)
        ACL_lpP("airgap invalid results" ACL_lpL10GapBad)
        ACL_lpP("occurrences within prefilter (valid gap)" ACL_lpL10Occ)
        ACL_lpP("pairs dumped (all)" pairIdx)
        ACL_lpP("pairs dumped diff-net" nDiffDump)
        ACL_lpP("same-net pairs within dump threshold" ACL_lpL10Same)
        ACL_lpP("scan cputime s" c1 - t0)
        ACL_lpPS("verdict key" "offline: U5 case domain = dn=1 and gap <= 20; classify grid vs non-grid from dxdy/xy; complete census - no sampling, dedup-free by construction")
        else
        ACL_lpPS("select error" "axlAddSelectAll / selection raised")
      )
    )
  )
)

;; ---------------------------------------------------------------- main

defun(ACL_lpBlockedGate ()
  ACL_lpPS("blocked" ACL_lpBlocked)
  ACL_lpPS("note" "all write probes skipped; no transaction opened, no design modified")
)

defun(ACL_lpMain ()
  ACL_lpTimeStart = getCurrentTime()
  ACL_lpDesignName = "no-design"
  ACL_lpUnitsRaw = "no-design"
  ACL_lpPrelude()
  if(ACL_lpBlocked then
    ACL_lpRunGate("L0" "prelude_blocked" 'ACL_lpBlockedGate)
    else
    when(ACL_lpWant("L1") ACL_lpRunGate("L1" "transaction_primitives" 'ACL_lpL1))
    when(ACL_lpWant("L2") ACL_lpRunGate("L2" "rollback_reliability_U1a" 'ACL_lpL2))
    when(ACL_lpWant("L3") ACL_lpRunGate("L3" "in_transaction_visibility_U1b" 'ACL_lpL3))
    when(ACL_lpWant("L4") ACL_lpRunGate("L4" "selection_filter_revert_U1c1" 'ACL_lpL4))
    when(ACL_lpWant("L5") ACL_lpRunGate("L5" "drc_freshness_after_rollback_U1d" 'ACL_lpL5))
    when(ACL_lpWant("L6") ACL_lpRunGate("L6" "remeasure_latency_U2" 'ACL_lpL6))
    when(ACL_lpWant("L7") ACL_lpRunGate("L7" "content_fingerprint_U4" 'ACL_lpL7))
    when(ACL_lpWant("L9") ACL_lpRunGate("L9" "attribute_visibility_matrix_Aprime" 'ACL_lpL9))
    when(ACL_lpWant("L9b") ACL_lpRunGate("L9b" "airgap_cross_class_visibility" 'ACL_lpL9b))
    when(ACL_lpWant("L10") ACL_lpRunGate("L10" "close_pair_census_U5" 'ACL_lpL10))
  )
  ACL_lpSafetyRollback()
  ACL_lpPP("baseline restored" ACL_lpRestoreBaseline())
  ACL_lpEmitReport()
)

let( (res)
  res = errset(ACL_lpMain())
  unless(res
    errset(ACL_lpSafetyRollback())
    errset(ACL_lpRestoreBaseline())
    errset(ACL_lpEmitReport())
  )
)

;; ---------------------------------------------------------------- L8（不在本脚本）
;;
;; L8 = 事务跨调用存活性。axlDBTransactionStart 文档明示：
;;   "Transactions that are left active when your Skill code terminates are
;;    canceled by Allegro. This means you cannot start a transaction and keep
;;    it active across Allegro commands as an attempt to support 'undo'."
;;   "Transactions are canceled if you save or open a database."
;;
;; batch 单脚本无法模拟"SKILL 代码终止"，必须 live session：
;;   1) allegro_execute:  mark = axlDBTransactionStart()
;;                        axlTransformObject(sym ?move list(100:100))
;;                        printf("%L %L" mark sym->xy)   ; 不 commit 不 rollback，脚本结束
;;   2) allegro_execute:  printf("%L" sym->xy)           ; 位置是否已被回滚
;;                        printf("%L" axlDBTransactionStart())  ; 是否还能拿到 mark
;;   预期：事务被取消、变更回滚 → 证实事务不能跨调用存活 → 模型轮内裁决不可能，
;;         闭环只能走架构 A（SKILL 内自裁决）或 B（提交 + 补偿）。
