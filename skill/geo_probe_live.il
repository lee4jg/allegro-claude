;; SPDX-FileCopyrightText: (C) 2026 Meta Platforms Inc.
;; SPDX-License-Identifier: Apache-2.0
;;
;; geo_probe_live.il -- 跨 SKILL 求值边界的闭环探针
;;   对应 geo_closed_loop.md v0.5 §6 的三个剩余项：
;;     L8      事务跨求值存活（两次独立求值）
;;     U1c-2   cancel 语义传播（需用户按 Esc）
;;     L5b     制造 DRC 违规后重测回滚新鲜度
;;
;; 为什么不能进 geo_probe_loop.il：
;;   L8 需要"SKILL 代码终止"与两次独立调用；U1c-2 需要真人在循环里按 Esc；
;;   L5b 需要制造真实违规（loop_v0.1 的板 DRC 全程 0，L5 无信号）。
;;
;; 安全边界（必须遵守）：
;;   1) 只在 **board 副本** 上跑；本脚本 **不 save**（save 会取消事务）。
;;   2) 所有写操作包在事务里；退出时把未提交的 mark 回滚（ACL_lvCleanup）。
;;   3) U1c-2 必须用户按 Esc 才有信号；30 秒上限自动超时退出。
;;   4) 会扰动 find filter 与选集；加载前捕获、结束前复原（门 19 口径：NOALL 前缀）。
;;   5) axlTransformObject 固定 ?allOrNone t（loop_v0.1 L2c：nil + 出 extents 会假成功）。
;;
;; 运行方式（经 allegro_execute；三次调用，各自独立）：
;;   (1) load(".../skill/geo_probe_live.il") ; ACL_lvPrepare() ; ACL_lvReport()
;;   (2) ACL_lvL8a() ; ACL_lvReport()
;;   (3) ACL_lvL8b() ; ACL_lvReport()
;;   每次 Report 覆盖同一路径，需手工归档到 skill/probe_reports/。
;;
;; B. batch -nographic（无 live session 时的等价形态；L8 已实测，见下）：
;;    边界等价性 —— allegro_execute 的实现是 errsetstring("progn(<code>)")
;;    （skill/allegro_claude.il:5599），即**每次调用 = 一次独立 SKILL 求值**；
;;    batch 下"一个 .scr 行 = 一次 skill load(...) = 一次独立 SKILL 求值"，边界等价。
;;    实测两种边界（直接 skill load；errsetstring("progn(...)") 与 allegro_execute
;;    同构）结果逐位一致。
;;    runner：/tmp/opencode/geo_probe/live_probe_run.sh（临时，不入库）
;;
;; ---------------------------------------------------------------- L8 结论（2026-12-04）
;;
;; 实测（batch，4 份有效报告一致）：**事务跨求值存活**。
;;   - 对照组：同一次求值内 start -> move -> rollback，几何复原（机制本身是活的）
;;   - 跨求值读 xy：仍是移动后位置（事务未被自动取消）
;;   - 跨求值用**旧 mark** rollback：返回 t（mark 仍有效）
;;   - 回滚**之后**再读 xy：回到基准（rollback 真的撤销了移动）
;;   - 板文件 md5 未变（未自动存盘）
;; 这与 SPB24.10 axlDBTransactionStart.txt 的说法**相反**（"Transactions that are
;; left active when your Skill code terminates are canceled by Allegro"）。
;; 厂商声明该用法不支持，且只在 batch 验证 —— **不要据此设计**。记住失效方向：
;; 泄漏的事务是**静默持续**的，不是被大声丢弃的。
;;
;; 独立项（按需单独调用）：
;;   ACL_lvU1c2()   ; cancel 语义，运行期间按 Esc
;;   ACL_lvL5b()    ; 制造 DRC 违规，测回滚前后 DRC 新鲜度
;;   ACL_lvCleanup(); 兜底：回滚 + 复原 filter/选集
;;
;; 2026-12-05 修订（接手 codebuddy 后重跑前）：
;;   - L8a 不再因 inAppMode=t 中止：GUI 画布常驻 generaledit app mode（粘滞标志），
;;     判据改为"写操作返回值"（与 Prepare 的 18:54 修正同口径）。
;;   - L8b 三态判定：无基线/无 symbol 时报 INCONCLUSIVE，不报 SURVIVED——
;;     修复 18:53 GUI 报告在 Prepare 失败后仍打出假 "SURVIVED" 的判定 bug。
;;   - v3（第一次干净重跑 live_L8_gui_20261205_100730 之后）：GUI 实测 dbid 句柄
;;     跨求值死亡（旧句柄 ->xy 读 nil、transform nil，全局变量仍在；batch 无此现象）。
;;     L8a/L8b 每轮按 refdes 重新解析对象（ACL_lvFreshSym），几何判定以新句柄为准；
;;     陈旧句柄读与 rollback 改三态记录（值 / nil / *-RAISED），错误不再被 car(errset) 吞掉。

ACL_lvOut = "/tmp/opencode/geo_probe/live_report.json"
ACL_lvAcc = nil
ACL_lvDesign = nil
ACL_lvSym = nil
ACL_lvSymRefdes = nil
ACL_lvSymXY0 = nil
ACL_lvMovePt = nil
ACL_lvMark = nil
ACL_lvFilter0 = nil
ACL_lvOn0 = nil
ACL_lvSel0 = nil

;; ---------------------------------------------------------------- 基础工具
;; 不用 return()：SKILL 的 return 只在 prog 内合法，这里全部用 let + 标志变量。

defun(ACL_lvRaw (g) sprintf(nil "%L" g))

defun(ACL_lvTE (s n)
  let( (str)
    str = sprintf(nil "%s" s)
    if(strlen(str) > n then strcat(substring(str 1 n) "...TRUNC") else str)
  )
)

defun(ACL_lvP (label g)
  ACL_lvAcc = cons(list(label ACL_lvTE(ACL_lvRaw(g) 600)) ACL_lvAcc)
  g
)

defun(ACL_lvPX (label fn)
  let( (res)
    res = errset(apply(fn nil))
    if(res then
      ACL_lvP(label car(res))
      car(res)
      else
      ACL_lvP(label "ERRSET: eval raised error")
      nil
    )
  )
)

defun(ACL_lvNote (s) ACL_lvP("note" s) nil)

defun(ACL_lvPtEq (p q)
  and(p q xCoord(p) == xCoord(q) yCoord(p) == yCoord(q))
)

;; 与 geo_probe_loop.il 相同的基线保存/恢复，门 19 口径。
;; 注意：两个列表都要 NOALL 前缀（门 19 / v0.9 实证：缺 ?onButtons 的 NOALL 会让
;; 选集混入 BONDSMART/DYNTHEMALS 等板级选项，其对象会使 axlGetSelSet() 抛错）。
defun(ACL_lvCaptureBaseline ()
  ACL_lvFilter0 = axlGetFindFilter()
  ACL_lvOn0 = cons("NOALL" axlGetFindFilter(t))
  ACL_lvSel0 = axlGetSelSet()
  list(ACL_lvFilter0 ACL_lvOn0 length(ACL_lvSel0))
)

defun(ACL_lvRestoreBaseline ()
  let( (en ok)
    ok = t
    en = ACL_lvFilter0
    when(en && !member("NOALL" en) en = cons("NOALL" en))
    when(ACL_lvFilter0
      unless(errset(axlSetFindFilter(?enabled en ?onButtons ACL_lvOn0)) ok = nil)
    )
    unless(errset(axlClearSelSet()) ok = nil)
    when(ACL_lvSel0
      unless(errset(axlAddSelectObject(ACL_lvSel0)) ok = nil)
    )
    ACL_lvP("baseline restored" ok)
    ok
  )
)

defun(ACL_lvCleanup ()
  when(ACL_lvMark
    errset(axlDBTransactionRollback(ACL_lvMark))
    ACL_lvMark = nil
  )
  ACL_lvRestoreBaseline()
)

;; 取一个可变换的 symbol：一次性事务里逐个试 ?allOrNone t，取第一个成功的。
defun(ACL_lvPickTransformable (cands)
  let( (mark ret pick tried)
    pick = nil
    tried = 0
    foreach(s cands
      unless(pick
        mark = car(errset(axlDBTransactionStart()))
        when(mark
          tried = tried + 1
          ret = car(errset(axlTransformObject(s ?move ACL_lvMovePt ?allOrNone t)))
          when(ret pick = s)
          errset(axlDBTransactionRollback(mark))
        )
      )
    )
    ACL_lvP("transformable tried" tried)
    ACL_lvP("transformable refdes" car(errset(pick && pick->refdes)))
    pick
  )
)

;; 前置：交互命令激活时 DB 写入会静默返回 nil（LESSONS:254-261）。
defun(ACL_lvPrepare ()
  let( (inApp syms ok)
    ok = t
    inApp = car(errset(axlUIAppMode('inAppMode)))
    ACL_lvP("inAppMode (sticky flag - record only)" inApp)
    ;; 不因 inAppMode 中止：LESSONS:261 说这个标志可能是**粘滞**的（命令清了也还是 t），
    ;; 判据应该是"写到底能不能用"——axlDBTransactionStart() 返回有效 mark 就说明能写。
    ;; GUI 里画布本身就在 generaledit app mode，inAppMode 恒 t，此时中止会把整个探针废掉。
    when(inApp
      ACL_lvNote("inAppMode=t (expected in GUI); continuing - writes verified by mark/transform return values")
    )
    when(ok
      ACL_lvDesign = axlDBGetDesign()
      ACL_lvCaptureBaseline()
      axlClearSelSet()
      axlSetFindFilter(?enabled list("NOALL" "SYMBOLS") ?onButtons list("NOALL" "SYMBOLS"))
      axlAddSelectAll()
      syms = axlGetSelSet()
      ACL_lvP("symbols count" length(syms))
      ACL_lvMovePt = list(100.0 100.0)
      ACL_lvSym = ACL_lvPickTransformable(syms)
      when(ACL_lvSym
        ACL_lvSymRefdes = car(errset(ACL_lvSym->refdes))
        ACL_lvSymXY0 = ACL_lvSym->xy
        ACL_lvP("baseline sym xy" ACL_lvSymXY0)
      )
      unless(ACL_lvSym
        ACL_lvNote("no transformable symbol - all gates will be skipped")
      )
    )
    ACL_lvSym
  )
)

;; ---------------------------------------------------------------- L8
;; L8 = 事务跨 allegro_execute 调用存活。
;; 必须用 raw axlDBTransactionStart()，不能用 ACL_progressBegin——
;; 后者会在调用结束时被 harness 的 auto-cancel 截获（allegro_claude.il:5061），
;; 那样测的是 harness 行为，不是 Allegro 事务生命周期。
;;
;; 边界语义：allegro_execute 每次 = 一次独立的 SKILL 求值
;; （ACL_execBlock -> errsetstring("progn(<code>)")，allegro_claude.il:5599）。
;; 本脚本用「一个 .scr 行 = 一次 skill load(...)」复现同一边界。

;; 边界标记：每次求值开头写一条，便于事后确认确实分成了多次求值。
defun(ACL_lvCall (tag)
  ACL_lvP(strcat("=== evaluation " tag " ===") "boundary")
  nil
)

;; 对照组：事务在**同一次求值内**开启 → 移动 → 回滚。
;; 证明 batch 模式下事务机制本身是活的（否则 L8 的"跨调用不存活"没有意义）。
defun(ACL_lvL8ctl ()
  let( (mark xy0 xy1 xy2 rb ok)
    ok = t
    xy0 = car(errset(ACL_lvSym && ACL_lvSym->xy))
    mark = car(errset(axlDBTransactionStart()))
    ACL_lvP("ctl mark" mark)
    unless(mark
      ACL_lvNote("ABORT: axlDBTransactionStart returned nil in batch mode")
      ok = nil
    )
    when(ok
      ACL_lvP("ctl transform ret" car(errset(axlTransformObject(ACL_lvSym ?move ACL_lvMovePt ?allOrNone t))))
      xy1 = car(errset(ACL_lvSym && ACL_lvSym->xy))
      ACL_lvP("ctl xy inside tx (should differ from baseline)" xy1)
      ACL_lvP("ctl xy moved inside tx" not(ACL_lvPtEq(xy0 xy1)))
      rb = car(errset(axlDBTransactionRollback(mark)))
      ACL_lvP("ctl rollback ret" rb)
      xy2 = car(errset(ACL_lvSym && ACL_lvSym->xy))
      ACL_lvP("ctl xy after rollback (should equal baseline)" xy2)
      ACL_lvP("ctl geometry restored by rollback" ACL_lvPtEq(xy0 xy2))
      ;; 为 L8 重新取基准（若回滚失败，基准必须是当前位置，否则 L8 判据失真）
      ACL_lvSymXY0 = xy2
      ACL_lvP("ctl verdict" "if ctl geometry restored = t, transaction machinery works in batch mode")
    )
    ok
  )
)

;; 句柄新鲜化（2026-12-05 GUI 实测：dbid 跨求值死亡——ACL_lvSym 在下一个
;; timer 回调求值里 ->xy 读 nil、transform 返回 nil，但全局变量本身非 nil）。
;; 按 refdes 重新解析对象拿新句柄；几何判定一律以新句柄为准。
defun(ACL_lvFreshSym ()
  let( (sel s found)
    found = nil
    errset(axlClearSelSet())
    errset(axlSetFindFilter(?enabled list("NOALL" "SYMBOLS") ?onButtons list("NOALL" "SYMBOLS")))
    errset(axlAddSelectAll())
    sel = car(errset(axlGetSelSet()))
    when(sel
      foreach(s sel
        unless(found
          when(s && ACL_lvSymRefdes && s->refdes == ACL_lvSymRefdes found = s)
        )
      )
    )
    found
  )
)

defun(ACL_lvL8a ()
  let( (mark ret inApp ok freshOk)
    ok = t
    ;; 与 ACL_lvPrepare 同口径（18:54 修正）：GUI 画布常驻 generaledit app mode，
    ;; inAppMode 是粘滞标志，恒 t；判据是写操作能否真的生效（mark/transform 返回值）。
    ;; 18:53 GUI 实测：inAppMode=t 时 axlDBTransactionStart 照常返回有效 mark（ctl mark=1）。
    inApp = car(errset(axlUIAppMode('inAppMode)))
    ACL_lvP("inAppMode (sticky in GUI - record only)" inApp)
    unless(ACL_lvSym
      ACL_lvNote("ABORT: no transformable symbol (run ACL_lvPrepare first)")
      ok = nil
    )
    when(inApp
      ACL_lvNote("inAppMode=t (expected in GUI); continuing - writes verified by mark/transform return values")
    )
    when(ok
      ;; 句柄新鲜化：每轮 L8a 按 refdes 重新解析，优先用新句柄
      ;; （旧 dbid 跨求值可能死亡，见 ACL_lvFreshSym 注释）
      freshOk = ACL_lvFreshSym()
      ACL_lvP("L8a fresh resolve" if(freshOk 'FOUND 'NOT-FOUND))
      when(freshOk ACL_lvSym = freshOk)
      ;; 本轮基准：每次 L8a 重新取，L8b 据此判定"几何是否回到基准"
      ACL_lvSymXY0 = car(errset(ACL_lvSym && ACL_lvSym->xy))
      ACL_lvP("L8a baseline xy (this round)" ACL_lvSymXY0)
      mark = car(errset(axlDBTransactionStart()))
      ACL_lvP("L8a mark" mark)
      when(mark
        ACL_lvMark = mark
        ret = car(errset(axlTransformObject(ACL_lvSym ?move ACL_lvMovePt ?allOrNone t)))
        ACL_lvP("L8a transform ret" ret)
        ACL_lvP("L8a xy inside tx" ACL_lvSym->xy)
        ACL_lvNote("call 1 ends here - do NOT commit, do NOT rollback, do NOT save")
      )
      unless(mark
        ACL_lvNote("ABORT: axlDBTransactionStart returned nil")
      )
    )
    mark
  )
)

defun(ACL_lvL8b ()
  ;; v3（2026-12-05）：几何判定改用**重新解析的新句柄**（ACL_lvFreshSym），
  ;; 陈旧句柄读与 rollback 改三态记录（值 / nil / *-RAISED）——
  ;; car(errset(...)) 会把"求值抛错"吞成 nil，与"返回 nil"无法区分（P1-6）。
  let( (e xy sFresh xyFresh rb xyAfterFresh mark2 freshBeforeBase freshAfterBase)
    ;; -- 1) 陈旧句柄三态读
    e = errset(ACL_lvSym && ACL_lvSym->xy)
    xy = if(e car(e) 'READ-RAISED)
    ACL_lvP("L8b stale-handle xy (value/nil/READ-RAISED)" xy)
    ACL_lvP("L8b stale handle raw" ACL_lvRaw(ACL_lvSym))
    ;; -- 2) 新句柄：按 refdes 重新解析，几何判定以此为准
    sFresh = ACL_lvFreshSym()
    ACL_lvP("L8b fresh resolve" if(sFresh 'FOUND 'NOT-FOUND))
    when(sFresh
      e = errset(sFresh->xy)
      xyFresh = if(e car(e) 'READ-RAISED)
      ACL_lvP("L8b fresh xy before rollback" xyFresh)
    )
    freshBeforeBase = and(ACL_lvSymXY0 listp(xyFresh) ACL_lvPtEq(xyFresh ACL_lvSymXY0))
    ACL_lvP("L8b fresh geometry already at baseline (tx auto-canceled at eval end?)" freshBeforeBase)
    ;; -- 3) 旧 mark 回滚（三态）
    e = errset(ACL_lvMark && axlDBTransactionRollback(ACL_lvMark))
    rb = if(e car(e) 'RB-RAISED)
    ACL_lvP("L8b rollback old mark (value/nil/RB-RAISED)" rb)
    ;; -- 4) 回滚后新句柄再读
    when(sFresh
      e = errset(sFresh->xy)
      xyAfterFresh = if(e car(e) 'READ-RAISED)
      ACL_lvP("L8b fresh xy after rollback" xyAfterFresh)
    )
    freshAfterBase = and(ACL_lvSymXY0 listp(xyAfterFresh) ACL_lvPtEq(xyAfterFresh ACL_lvSymXY0))
    ACL_lvP("L8b fresh geometry back to baseline after rollback" freshAfterBase)
    ACL_lvMark = nil
    ;; -- 5) 机制活性：新事务开+立刻回滚
    mark2 = car(errset(axlDBTransactionStart()))
    ACL_lvP("L8b fresh transaction mark" mark2)
    when(mark2 errset(axlDBTransactionRollback(mark2)))
    ;; -- 6) 判定（以新句柄几何为准；无新句柄/读失败 -> INCONCLUSIVE）
    cond(
      (!sFresh || !listp(xyFresh)
        ACL_lvNote("INCONCLUSIVE: fresh resolve/read failed - verdict suppressed"))
      (freshBeforeBase
        ACL_lvNote("VERDICT: tx did NOT survive the eval boundary - geometry already at baseline before rollback"))
      (freshAfterBase
        ACL_lvNote("VERDICT: tx SURVIVED the eval boundary - old-mark rollback truly undid the move"))
      (t
        ACL_lvNote("VERDICT: move persisted after old-mark rollback (auto-commit at eval end?) - rollback was a no-op"))
    )
    freshAfterBase
  )
)

;; ---------------------------------------------------------------- U1c-2
;; cancel 语义：事务存续期间按 Esc，观察 ACL_progressTick / ACL_progressCancelled
;; 与回滚是否把几何复原。
;; harness 在每次 allegro_execute 结束时 auto-cancel（allegro_claude.il:3836），
;; 所以必须在同一次调用内 Begin → 等 Esc → End。

defun(ACL_lvU1c2 ()
  let( (inApp ok mark i cancelled tickRet xy secs)
    ok = t
    inApp = car(errset(axlUIAppMode('inAppMode)))
    ACL_lvP("inAppMode (must be nil)" inApp)
    unless(ACL_lvSym
      ACL_lvNote("ABORT: no transformable symbol (run ACL_lvPrepare first)")
      ok = nil
    )
    when(inApp
      ACL_lvNote("ABORT: interactive command active")
      ok = nil
    )
    when(ok
      ok = ACL_progressBegin("U1c-2 cancel probe" 100)
      ACL_lvP("progress begin" ok)
    )
    when(ok
      mark = ACL_progressMark
      ACL_lvP("transaction mark" mark)
      ACL_lvP("transform ret" car(errset(axlTransformObject(ACL_lvSym ?move ACL_lvMovePt ?allOrNone t))))
      ACL_lvP("xy inside tx" ACL_lvSym->xy)
      cancelled = nil
      i = 0
      while(and(!cancelled i < 30)
        ipcSleep(1)
        tickRet = ACL_progressTick()
        cancelled = null(tickRet)
        i = i + 1
      )
      secs = i
      ACL_lvP("seconds waited" secs)
      ACL_lvP("cancel observed via ACL_progressTick" cancelled)
      ACL_lvP("cancel observed via ACL_progressCancelled" ACL_progressCancelled())
      ACL_lvP("ACL_progressEnd(?cancelled t)" car(errset(ACL_progressEnd(?cancelled t))))
      xy = car(errset(ACL_lvSym && ACL_lvSym->xy))
      ACL_lvP("xy after cancel+rollback" xy)
      ACL_lvP("geometry reverted" and(ACL_lvSymXY0 ACL_lvPtEq(xy ACL_lvSymXY0)))
      ACL_lvNote("if no Esc within 30s, cancelled=nil - rerun and press Esc")
      ACL_lvNote("if cancel propagates, geo-style reads inside tx must report reason:'cancel' and the iteration must roll back")
    )
    cancelled
  )
)

;; ---------------------------------------------------------------- L5b
;; 制造真实 DRC 违规后重测回滚新鲜度。
;; loop_v0.1 的 L5 无效（DRC 全程 0）；这里把两个 symbol 原点重合以期产生违规。

defun(ACL_lvDRCCount () axlDRCGetCount())

defun(ACL_lvSelDRCS ()
  let( (sel)
    axlClearSelSet()
    axlSetFindFilter(?enabled list("NOALL" "DRCS") ?onButtons list("NOALL" "DRCS"))
    axlAddSelectAll()
    sel = axlGetSelSet()
    length(sel)
  )
)

defun(ACL_lvL5b ()
  let( (inApp ok mark target xy0 c0 c1 c2 f0 f1 f2 syms)
    ok = t
    inApp = car(errset(axlUIAppMode('inAppMode)))
    ACL_lvP("inAppMode (must be nil)" inApp)
    unless(ACL_lvSym
      ACL_lvNote("ABORT: no transformable symbol (run ACL_lvPrepare first)")
      ok = nil
    )
    when(inApp
      ACL_lvNote("ABORT: interactive command active")
      ok = nil
    )
    when(ok
      axlClearSelSet()
      axlSetFindFilter(?enabled list("NOALL" "SYMBOLS") ?onButtons list("SYMBOLS"))
      axlAddSelectAll()
      syms = axlGetSelSet()
      target = nil
      foreach(s syms
        unless(target
          when(s && s != ACL_lvSym && s->xy target = s)
        )
      )
      ACL_lvP("target refdes" car(errset(target && target->refdes)))
      unless(target
        ACL_lvNote("ABORT: no second symbol to overlap")
        ok = nil
      )
    )
    when(ok
      c0 = ACL_lvPX("DRC count baseline" 'ACL_lvDRCCount)
      f0 = ACL_lvPX("DRCS filter count baseline" 'ACL_lvSelDRCS)
      mark = car(errset(axlDBTransactionStart()))
      ACL_lvP("mark" mark)
      when(mark
        ACL_lvMark = mark
        xy0 = ACL_lvSym->xy
        ACL_lvP("transform ret" car(errset(axlTransformObject(
          ACL_lvSym
          ?move list(xCoord(target->xy) - xCoord(xy0) yCoord(target->xy) - yCoord(xy0))
          ?allOrNone t))))
        ACL_lvPX("DRC count in-tx" 'ACL_lvDRCCount)
        ACL_lvPX("DRCS filter count in-tx" 'ACL_lvSelDRCS)
        ACL_lvP("rollback" car(errset(axlDBTransactionRollback(mark))))
        ACL_lvMark = nil
      )
      c1 = ACL_lvPX("DRC count right after rollback" 'ACL_lvDRCCount)
      f1 = ACL_lvPX("DRCS filter count right after rollback" 'ACL_lvSelDRCS)
      axlShellPost("drcupdate")
      ipcSleep(8)
      c2 = ACL_lvPX("DRC count after drcupdate+ipcSleep(8)" 'ACL_lvDRCCount)
      f2 = ACL_lvPX("DRCS filter count after drcupdate" 'ACL_lvSelDRCS)
      ACL_lvP("baseline vs right-after-rollback equal" c0 == c1)
      ACL_lvP("right-after-rollback vs after-drcupdate equal" c1 == c2)
      ACL_lvP("verdict key" "if c1 != c2, every rollback costs a full-board drcupdate + 5-8s")
      when(and(numberp(c0) numberp(c2) c0 == c2 c2 == 0)
        ACL_lvNote("NO SIGNAL: DRC stayed 0 - board has no enabled constraints; use a constrained board")
      )
    )
    c2
  )
)

;; ---------------------------------------------------------------- 报告

;; JSON 字符串转义（与 geo_probe_loop.il 的 ACL_lpEsc 同口径）
defun(ACL_lvEsc (s)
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

;; 注意两个 SKILL 层面的坑（都是本轮实测踩到的）：
;;   1) foreach 的列表实参必须先绑到变量再传：`foreach(g accRev)`。
;;      写成 `foreach(g (reverse(ACL_lvAcc)))` 会**静默迭代 0 次**——不报错，
;;      报告只写到 "entries": [ 就停。本仓库 93 处 foreach 全部用裸符号。
;;   2) 值本身要自己转义才能进 JSON：ACL_lvRaw 产出的是 SKILL 字面量
;;      （字符串带引号、list 带括号），必须走 ACL_lvEsc 再包引号。
defun(ACL_lvEmitReportTo (path)
  let( (port e accRev)
    port = outfile(path "w")
    if(port then
      fprintf(port "{\n")
      fprintf(port "  \"probe\": \"live\",\n")
      fprintf(port "  \"date\": \"%s\",\n" ACL_lvEsc(ACL_lvRaw(getCurrentTime())))
      fprintf(port "  \"entries\": [\n")
      accRev = reverse(ACL_lvAcc)
      foreach(g accRev
        e = errset(fprintf(port "    {\"label\": \"%s\", \"value\": \"%s\"},\n"
                           ACL_lvEsc(car(g)) ACL_lvEsc(cadr(g))))
        unless(e
          printf("emit entry write FAILED: %L\n" errset.errset)
        )
      )
      fprintf(port "    null\n  ]\n}\n")
      close(port)
      printf("report written: %s (%d entries)\n" path length(ACL_lvAcc))
      else
      printf("emit: cannot open %s\n" path)
    )
    path
  )
)

defun(ACL_lvEmitReport () ACL_lvEmitReportTo(ACL_lvOut))

defun(ACL_lvReport () ACL_lvEmitReport())
