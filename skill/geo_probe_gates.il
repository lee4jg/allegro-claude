ACL_gpOutFile = "/tmp/opencode/geo_probe/gates_report.json"
ACL_gpAcc = nil
ACL_gpGateAcc = nil
ACL_gpGates = nil
ACL_gpDesign = nil
ACL_gpTimeStart = nil
ACL_gpDesignName = nil
ACL_gpUnitsRaw = nil
ACL_gpPinA = nil
ACL_gpPinB = nil
ACL_gpPinANet = nil
ACL_gpPinBNet = nil
ACL_gpPinFar = nil
ACL_gpSameNetP1 = nil
ACL_gpSameNetP2 = nil
ACL_gpNetA = nil
ACL_gpViaA = nil
ACL_gpViaB = nil
ACL_gpClineA = nil
ACL_gpShapeA = nil
ACL_gpTextA = nil
ACL_gpCompA = nil
ACL_gpTmpObj = nil
ACL_gpTmpPt = nil

defun(ACL_gpTrunc (s n)
  let( (str)
    str = sprintf(nil "%s" s)
    if(strlen(str) > n then
      strcat(substring(str 1 n) "...TRUNC")
      else str
    )
  )
)

defun(ACL_gpEsc (s)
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

defun(ACL_gpRaw (g)
  sprintf(nil "%L" g)
)

defun(ACL_gpTE (s n)
  ACL_gpEsc(ACL_gpTrunc(s n))
)

defun(ACL_gpPP (label g)
  ACL_gpAcc = cons(list(label ACL_gpTE(ACL_gpRaw(g) 600)) ACL_gpAcc)
  g
)

defun(ACL_gpP (label g)
  ACL_gpGateAcc = cons(list(label ACL_gpTE(ACL_gpRaw(g) 600)) ACL_gpGateAcc)
  g
)

defun(ACL_gpPS (label s)
  ACL_gpGateAcc = cons(list(label ACL_gpTE(s 600)) ACL_gpGateAcc)
)

defun(ACL_gpPX (label fn)
  let( (res)
    res = errset(apply(fn nil))
    if(res then
      ACL_gpP(label car(res))
      car(res)
      else
      ACL_gpP(label "ERRSET: eval raised error")
      nil
    )
  )
)

defun(ACL_gpRunGate (n name fn)
  let( (res)
    ACL_gpGateAcc = nil
    res = errset(apply(fn nil))
    ACL_gpGates = cons(list(n name ACL_gpGateAcc null(res)) ACL_gpGates)
  )
)

defun(ACL_gpFirstN (lst n)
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

defun(ACL_gpObjTypes (lst)
  let( (acc)
    acc = nil
    foreach(x ACL_gpFirstN(lst 40)
      acc = cons(sprintf(nil "%s" x->objType) acc)
    )
    reverse(acc)
  )
)

defun(ACL_gpExpand (bb m)
  when(bb && listp(bb) && length(bb) >= 2
    list(
      list(xCoord(car(bb)) - m yCoord(car(bb)) - m)
      list(xCoord(cadr(bb)) + m yCoord(cadr(bb)) + m)
    )
  )
)

defun(ACL_gpSelKind (kind)
  axlClearSelSet()
  axlSetFindFilter(?enabled list("NOALL" kind) ?onButtons list(kind))
  axlAddSelectAll()
  axlGetSelSet()
)

defun(ACL_gpKindCount (kind)
  let( (sel fr)
    axlClearSelSet()
    fr = axlSetFindFilter(?enabled list("NOALL" kind) ?onButtons list(kind))
    axlAddSelectAll()
    sel = axlGetSelSet()
    list(kind length(sel) fr)
  )
)

defun(ACL_gpEmitProbes (port probes)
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

defun(ACL_gpEmitReport ()
  let( (port first efs)
    port = outfile(ACL_gpOutFile "w")
    unless(port error("ACL_gpEmitReport: cannot open %s" ACL_gpOutFile))
    fprintf(port "{\n")
    fprintf(port "  \"meta\": {\n")
    fprintf(port "    \"script\": \"geo_probe_gates.il\",\n")
    fprintf(port "    \"version\": \"gates_v14.7\",\n")
    fprintf(port "    \"time_start\": \"%s\",\n" ACL_gpTimeStart)
    fprintf(port "    \"design_name\": \"%s\",\n" ACL_gpDesignName)
    fprintf(port "    \"units_raw\": \"%s\",\n" ACL_gpUnitsRaw)
    fprintf(port "    \"raw_convention\": \"raw = sprintf %%L of return value; ERRSET marker = eval raised error inside errset\",\n")
    fprintf(port "    \"gate16_17_skeleton_bytes\": \"pending - requires ACL_geoBuildEnvelope\"\n")
    fprintf(port "  },\n")
    fprintf(port "  \"prelude\": [\n")
    ACL_gpEmitProbes(port ACL_gpAcc)
    fprintf(port "  ],\n")
    fprintf(port "  \"gates\": [\n")
    first = t
    foreach(g reverse(ACL_gpGates)
      unless(first fprintf(port ",\n"))
      first = nil
      efs = "null"
      when(cadddr(g) efs = "\"errset-nil\"")
      fprintf(port "    {\"gate\": %d, \"name\": \"%s\", \"error\": %s, \"probes\": [\n" car(g) cadr(g) efs)
      ACL_gpEmitProbes(port caddr(g))
      fprintf(port "    ]}")
    )
    fprintf(port "\n  ]\n}\n")
    close(port)
  )
)

defun(ACL_gpFirstTextOf (g)
  let( (res x)
    when(g
      when(listp(g) g = car(g))
      when(g && !listp(g) && !stringp(g) && !numberp(g) && !symbolp(g)
        res = errset(g->objType)
        when(res && car(res) == "text" x = g)
      )
    )
    x
  )
)

defun(ACL_gpCollect ()
  let( (pins tmp ax px)
    ACL_gpPP("design->name" ACL_gpDesign->name)
    ACL_gpPP("axlDBGetDesignUnits()" axlDBGetDesignUnits())
    ACL_gpPP("design->?" ACL_gpDesign->?)
    axlClearSelSet()
    axlSetFindFilter(?enabled list("NOALL" "PINS") ?onButtons list("PINS"))
    axlAddSelectAll()
    pins = axlGetSelSet()
    ACL_gpPP("PINS selcount" length(pins))
    pins = ACL_gpFirstN(pins 3000)
    foreach(p pins
      unless(ACL_gpPinA
        tmp = p->net
        when(tmp && tmp->name
          ACL_gpPinA = p
          ACL_gpPinANet = tmp
        )
      )
    )
    when(ACL_gpPinA
      ax = nil
      when(ACL_gpPinA->xy ax = xCoord(ACL_gpPinA->xy))
      foreach(p pins
        unless(ACL_gpPinB
          tmp = p->net
          when(tmp && tmp->name && tmp->name != ACL_gpPinANet->name
            ACL_gpPinB = p
            ACL_gpPinBNet = tmp
          )
        )
        unless(ACL_gpSameNetP1
          tmp = p->net
          when(tmp && tmp->name && tmp->name == ACL_gpPinANet->name && p != ACL_gpPinA
            ACL_gpSameNetP1 = p
            ACL_gpSameNetP2 = ACL_gpPinA
          )
        )
        unless(ACL_gpPinFar
          when(p->xy
            px = xCoord(p->xy)
            when(ax && abs(px - ax) > 5000
              ACL_gpPinFar = p
            )
          )
        )
      )
    )
    when(ACL_gpPinA
      ACL_gpPP("PinA->xy" ACL_gpPinA->xy)
      ACL_gpPP("PinA->objType" ACL_gpPinA->objType)
    )
    when(ACL_gpPinANet ACL_gpPP("PinANet->name" ACL_gpPinANet->name))
    when(ACL_gpPinB ACL_gpPP("PinB->xy" ACL_gpPinB->xy))
    when(ACL_gpPinBNet ACL_gpPP("PinBNet->name" ACL_gpPinBNet->name))
    ACL_gpPP("SameNetP1/P2 captured" list(ACL_gpSameNetP1 != nil ACL_gpSameNetP2 != nil))
    when(ACL_gpPinFar ACL_gpPP("PinFar->xy" ACL_gpPinFar->xy))
    tmp = ACL_gpSelKind("VIAS")
    ACL_gpPP("VIAS selcount" length(tmp))
    ACL_gpViaA = car(tmp)
    ACL_gpViaB = cadr(tmp)
    tmp = ACL_gpSelKind("CLINES")
    ACL_gpPP("CLINES selcount" length(tmp))
    ACL_gpClineA = car(tmp)
    tmp = ACL_gpSelKind("SHAPES")
    ACL_gpPP("SHAPES selcount" length(tmp))
    ACL_gpShapeA = nil
    foreach(s tmp
      unless(ACL_gpShapeA
        when(s->layer && car(parseString(s->layer "/")) == "ETCH"
          ACL_gpShapeA = s
        )
      )
    )
    unless(ACL_gpShapeA ACL_gpShapeA = car(tmp))
    when(ACL_gpShapeA ACL_gpPP("ShapeA->layer" ACL_gpShapeA->layer))
    tmp = ACL_gpSelKind("TEXT")
    ACL_gpPP("TEXT selcount" length(tmp))
    ACL_gpTextA = car(tmp)
    unless(ACL_gpTextA
      tmp = errset(ACL_gpDesign->text)
      when(tmp tmp = car(tmp))
      ACL_gpPP("design->text (TEXT empty fallback)" tmp)
      ACL_gpTextA = ACL_gpFirstTextOf(tmp)
    )
    when(ACL_gpTextA ACL_gpPP("TextA->objType" ACL_gpTextA->objType))
    tmp = ACL_gpSelKind("SYMBOLS")
    ACL_gpPP("SYMBOLS selcount" length(tmp))
    ACL_gpCompA = car(tmp)
    tmp = ACL_gpDesign->nets
    ACL_gpPP("nets count" length(tmp))
    ACL_gpNetA = car(tmp)
    when(ACL_gpNetA ACL_gpPP("NetA->name" ACL_gpNetA->name))
  )
)

defun(ACL_gpGate1 ()
  when(ACL_gpPinA && ACL_gpPinB
    ACL_gpP("airgap(pinA pinB)" axlAirGap(ACL_gpPinA ACL_gpPinB))
    ACL_gpP("airgap(pinA pinB nil)" axlAirGap(ACL_gpPinA ACL_gpPinB nil))
    ACL_gpP("airgap(pinA pinB TOP)" axlAirGap(ACL_gpPinA ACL_gpPinB "TOP"))
    ACL_gpP("airgap(pinA pinB 'enhanced)" axlAirGap(ACL_gpPinA ACL_gpPinB 'enhanced))
    ACL_gpP("airgap(pinA pinB 'overlap)" axlAirGap(ACL_gpPinA ACL_gpPinB 'overlap))
    ACL_gpP("airgap(pinA pinB TOP 'enhanced)" axlAirGap(ACL_gpPinA ACL_gpPinB "TOP" 'enhanced))
  )
  unless(ACL_gpPinA && ACL_gpPinB
    ACL_gpP("samples" "pinA/pinB missing")
  )
)

defun(ACL_gpGate2 ()
  let( (u)
    u = axlDBGetDesignUnits()
    ACL_gpP("axlDBGetDesignUnits()" u)
    ACL_gpP("units type" type(u))
    ACL_gpP("axlMKSStr2UU(1.0mil)" axlMKSStr2UU("1.0mil"))
    ACL_gpP("axlMKS2UU(1.0mil)" axlMKS2UU("1.0mil"))
  )
)

defun(ACL_gpT_g3a () axlMKSStr2UU("0.2mm"))
defun(ACL_gpT_g3b () axlMKSStr2UU("0mm"))
defun(ACL_gpT_g3c () axlMKSStr2UU("abc"))
defun(ACL_gpT_g3d () axlMKSStr2UU("0.0001mm"))
defun(ACL_gpT_g3e () axlMKSStr2UU("1mil"))
defun(ACL_gpT_g3f () axlMKS2UU("0.2mm"))
defun(ACL_gpT_g3g () axlMKS2UU("abc"))
defun(ACL_gpT_g3h () axlMKS2UU("mil"))

defun(ACL_gpGate3 ()
  ACL_gpPX("axlMKSStr2UU(0.2mm)" 'ACL_gpT_g3a)
  ACL_gpPX("axlMKSStr2UU(0mm)" 'ACL_gpT_g3b)
  ACL_gpPX("axlMKSStr2UU(abc)" 'ACL_gpT_g3c)
  ACL_gpPX("axlMKSStr2UU(0.0001mm)" 'ACL_gpT_g3d)
  ACL_gpPX("axlMKSStr2UU(1mil)" 'ACL_gpT_g3e)
  ACL_gpPX("axlMKS2UU(0.2mm)" 'ACL_gpT_g3f)
  ACL_gpPX("axlMKS2UU(abc)" 'ACL_gpT_g3g)
  ACL_gpPX("axlMKS2UU(mil)" 'ACL_gpT_g3h)
)

defun(ACL_gpT_g4a () axlPinsOfNet(ACL_gpNetA nil))
defun(ACL_gpT_g4b () axlPinsOfNet(ACL_gpNetA t))
defun(ACL_gpT_g4c () axlPinsOfNet(ACL_gpNetA 'connected))
defun(ACL_gpT_g4d () axlPinsOfNet(ACL_gpNetA 'unconnected))
defun(ACL_gpT_g4e () axlPinsOfNet(ACL_gpNetA->name nil))

defun(ACL_gpGate4 ()
  let( (pns)
    ACL_gpP("design->nets count" length(ACL_gpDesign->nets))
    when(ACL_gpNetA
      ACL_gpP("NetA->name" ACL_gpNetA->name)
      ACL_gpP("NetA->branches" ACL_gpNetA->branches)
      ACL_gpP("NetA->pins" ACL_gpNetA->pins)
      pns = ACL_gpPX("axlPinsOfNet(netA nil) raw" 'ACL_gpT_g4a)
      ACL_gpPX("axlPinsOfNet(netA t) raw" 'ACL_gpT_g4b)
      ACL_gpPX("axlPinsOfNet(netA 'connected) raw" 'ACL_gpT_g4c)
      ACL_gpPX("axlPinsOfNet(netA 'unconnected) raw" 'ACL_gpT_g4d)
      ACL_gpPX("axlPinsOfNet(netName nil) raw" 'ACL_gpT_g4e)
      when(pns
        ACL_gpP("axlPinsOfNet(netA nil) count" length(pns))
        ACL_gpP("axlPinsOfNet(netA nil) objTypes" ACL_gpObjTypes(pns))
      )
    )
  )
)

defun(ACL_gpGate5 ()
  let( (comps rc rotVals firstRot)
    comps = ACL_gpDesign->components
    ACL_gpP("component count" length(comps))
    rotVals = nil
    foreach(c ACL_gpFirstN(comps 500)
      rc = c->rotation
      rc = sprintf(nil "%L" rc)
      unless(member(rc rotVals) rotVals = cons(rc rotVals))
    )
    ACL_gpP("rotation values first 500" reverse(rotVals))
    firstRot = nil
    foreach(c comps
      unless(firstRot
        rc = c->rotation
        when(rc && rc != 0
          firstRot = c
        )
      )
    )
    when(firstRot
      ACL_gpP("rotated comp ->name" firstRot->name)
      ACL_gpP("rotated comp ->xy" firstRot->xy)
      ACL_gpP("rotated comp ->rotation" firstRot->rotation)
      ACL_gpP("rotated comp ->bBox" firstRot->bBox)
      ACL_gpP("rotated comp ->?" firstRot->?)
    )
    unless(firstRot
      ACL_gpP("rotated comp" "none found")
    )
  )
)

defun(ACL_gpT_g6a () axlGeoGetBBox(ACL_gpPinA))

defun(ACL_gpGate6 ()
  ACL_gpP("overlap identical" axlGeoIsBoxOverlap(list(0:0 100:100) list(0:0 100:100)))
  ACL_gpP("overlap touching-edge" axlGeoIsBoxOverlap(list(0:0 100:100) list(100:0 200:100)))
  ACL_gpP("overlap gap" axlGeoIsBoxOverlap(list(0:0 100:100) list(150:0 250:100)))
  ACL_gpP("overlap partial" axlGeoIsBoxOverlap(list(0:0 100:100) list(50:0 150:100)))
  ACL_gpP("overlap contained" axlGeoIsBoxOverlap(list(0:0 100:100) list(25:25 75:75)))
  ACL_gpP("overlap reversed-corners" axlGeoIsBoxOverlap(list(100:100 0:0) list(0:0 100:100)))
  when(ACL_gpPinA
    ACL_gpP("pinA->bBox" ACL_gpPinA->bBox)
  )
  when(ACL_gpPinB
    ACL_gpP("pinB->bBox" ACL_gpPinB->bBox)
  )
  when(ACL_gpPinA
    ACL_gpPX("axlGeoGetBBox(pinA) object arg" 'ACL_gpT_g6a)
  )
)

defun(ACL_gpT_g7a () ipcSleep(2))

defun(ACL_gpGate7 ()
  let( (t0 t1 c0 c1 i)
    t0 = stringToTime(getCurrentTime())
    ACL_gpPX("ipcSleep(2)" 'ACL_gpT_g7a)
    t1 = stringToTime(getCurrentTime())
    ACL_gpP("stringToTime delta over ipcSleep(2)" t1 - t0)
    i = 0
    t0 = stringToTime(getCurrentTime())
    c0 = cputime()
    while(i < 3000000 i = i + 1)
    c1 = cputime()
    t1 = stringToTime(getCurrentTime())
    ACL_gpP("cputime busyloop 3M" c1 - c0)
    ACL_gpP("wall busyloop 3M" t1 - t0)
    c0 = cputime()
    c1 = cputime()
    ACL_gpP("consecutive cputime delta" c1 - c0)
    ACL_gpP("cputime() type" type(cputime()))
    ACL_gpP("getCurrentTime()" getCurrentTime())
    ACL_gpP("stringToTime(now) type" type(stringToTime(getCurrentTime())))
  )
)

defun(ACL_gpGate8 ()
  ACL_gpP("getBBox 2pts" axlGeoGetBBox(list(0:0 100:50)))
  ACL_gpP("getBBox reversed" axlGeoGetBBox(list(100:50 0:0)))
  ACL_gpP("getBBox 1pt" axlGeoGetBBox(list(10:20)))
  ACL_gpP("getBBox 3pts" axlGeoGetBBox(list(0:0 100:50 50:120)))
)

defun(ACL_gpT_g9a () ACL_gpKindCount("FIGURES"))

defun(ACL_gpGate9 ()
  ACL_gpP("design->components" length(ACL_gpDesign->components))
  ACL_gpP("design->comps" ACL_gpDesign->comps)
  ACL_gpP("design->pins" ACL_gpDesign->pins)
  ACL_gpP("design->vias" ACL_gpDesign->vias)
  ACL_gpP("design->ratTs" ACL_gpDesign->ratTs)
  ACL_gpP("design->nets" length(ACL_gpDesign->nets))
  ACL_gpP("design->?" ACL_gpDesign->?)
  ACL_gpP("selcount PINS" ACL_gpKindCount("PINS"))
  ACL_gpP("selcount VIAS" ACL_gpKindCount("VIAS"))
  ACL_gpP("selcount CLINES" ACL_gpKindCount("CLINES"))
  ACL_gpP("selcount SHAPES" ACL_gpKindCount("SHAPES"))
  ACL_gpP("selcount SYMBOLS" ACL_gpKindCount("SYMBOLS"))
  ACL_gpP("selcount TEXTS" ACL_gpKindCount("TEXTS"))
  ACL_gpPX("selcount FIGURES" 'ACL_gpT_g9a)
)

defun(ACL_gpT_g10a () axlLayerGet("TOP"))
defun(ACL_gpT_g10b () axlDBGetLayerType("TOP"))
defun(ACL_gpT_g10c () axlDBGetLayerType("ETCH"))
defun(ACL_gpT_g10d () axlDBGetLayerType("BOARD GEOMETRY"))
defun(ACL_gpT_g10e () axlIsLayer("ETCH/TOP"))
defun(ACL_gpT_g10f () axlIsLayer("PIN/TOP"))
defun(ACL_gpT_g10g () axlIsLayer("BOARD GEOMETRY/OUTLINE"))
defun(ACL_gpT_g10h () axlLayerGet("ETCH/TOP"))
defun(ACL_gpT_g10i () axlLayerGet("PIN/TOP"))
defun(ACL_gpT_g10j () axlLayerGet("BOARD GEOMETRY/OUTLINE"))
defun(ACL_gpT_g10k () axlDBGetLayerType("OUTLINE"))
defun(ACL_gpT_g10l () axlDBGetLayerType("SILKSCREEN_TOP"))
defun(ACL_gpT_g10m ()
  let( (lg)
    lg = axlLayerGet("ETCH/TOP")
    when(lg lg->?)
  )
)

defun(ACL_gpGate10 ()
  let( (lg)
    ACL_gpP("axlLayerGet(BOARD GEOMETRY)" axlLayerGet("BOARD GEOMETRY"))
    ACL_gpP("axlLayerGet(ETCH)" axlLayerGet("ETCH"))
    ACL_gpPX("axlLayerGet(TOP)" 'ACL_gpT_g10a)
    ACL_gpP("axlIsLayer(ETCH)" axlIsLayer("ETCH"))
    ACL_gpP("axlIsLayer(TOP)" axlIsLayer("TOP"))
    ACL_gpP("axlIsLayer(PIN)" axlIsLayer("PIN"))
    ACL_gpP("axlIsLayer(BOARD GEOMETRY)" axlIsLayer("BOARD GEOMETRY"))
    ACL_gpP("axlXSectionLayerTypes()" axlXSectionLayerTypes())
    ACL_gpPX("axlDBGetLayerType(TOP)" 'ACL_gpT_g10b)
    ACL_gpPX("axlDBGetLayerType(ETCH)" 'ACL_gpT_g10c)
    ACL_gpPX("axlDBGetLayerType(BOARD GEOMETRY)" 'ACL_gpT_g10d)
    ACL_gpPX("axlIsLayer(ETCH/TOP)" 'ACL_gpT_g10e)
    ACL_gpPX("axlIsLayer(PIN/TOP)" 'ACL_gpT_g10f)
    ACL_gpPX("axlIsLayer(BOARD GEOMETRY/OUTLINE)" 'ACL_gpT_g10g)
    ACL_gpPX("axlLayerGet(ETCH/TOP)" 'ACL_gpT_g10h)
    ACL_gpPX("axlLayerGet(PIN/TOP)" 'ACL_gpT_g10i)
    ACL_gpPX("axlLayerGet(BOARD GEOMETRY/OUTLINE)" 'ACL_gpT_g10j)
    ACL_gpPX("axlDBGetLayerType(OUTLINE)" 'ACL_gpT_g10k)
    ACL_gpPX("axlDBGetLayerType(SILKSCREEN_TOP)" 'ACL_gpT_g10l)
    ACL_gpPX("subclass ETCH/TOP ->?" 'ACL_gpT_g10m)
    lg = axlLayerGet("ETCH")
    when(lg
      ACL_gpP("class ETCH ->?" lg->?)
      ACL_gpP("class ETCH ->name" lg->name)
      ACL_gpP("class ETCH ->subclasses" lg->subclasses)
    )
  )
)

defun(ACL_gpGate11 ()
  when(ACL_gpShapeA && ACL_gpClineA
    ACL_gpP("airgap(shapeA clineA)" axlAirGap(ACL_gpShapeA ACL_gpClineA))
    ACL_gpP("airgap(shapeA clineA nil)" axlAirGap(ACL_gpShapeA ACL_gpClineA nil))
    ACL_gpP("airgap(shapeA clineA TOP)" axlAirGap(ACL_gpShapeA ACL_gpClineA "TOP"))
    ACL_gpP("airgap(shapeA clineA 'enhanced)" axlAirGap(ACL_gpShapeA ACL_gpClineA 'enhanced))
    ACL_gpP("airgap(shapeA clineA 'overlap)" axlAirGap(ACL_gpShapeA ACL_gpClineA 'overlap))
  )
  unless(ACL_gpShapeA && ACL_gpClineA
    ACL_gpP("samples" "shapeA/clineA missing")
  )
)

defun(ACL_gpGate12 ()
  when(ACL_gpViaA
    ACL_gpP("viaA->?" ACL_gpViaA->?)
    ACL_gpP("viaA->name" ACL_gpViaA->name)
    ACL_gpP("viaA->layer" ACL_gpViaA->layer)
    ACL_gpP("viaA->bBox" ACL_gpViaA->bBox)
  )
  when(ACL_gpViaB
    ACL_gpP("viaB->layer" ACL_gpViaB->layer)
  )
  when(ACL_gpPinA
    ACL_gpP("pinA->layer" ACL_gpPinA->layer)
  )
  when(ACL_gpShapeA
    ACL_gpP("shapeA->layer" ACL_gpShapeA->layer)
  )
)

defun(ACL_gpT_g13a () axlDBControl("teardrop"))
defun(ACL_gpT_g13b () ACL_gpViaA->testPoint)
defun(ACL_gpT_g13c () ACL_gpPinA->testPoint)

defun(ACL_gpGate13 ()
  when(ACL_gpViaA
    ACL_gpP("viaA->isTestpoint" ACL_gpViaA->isTestpoint)
    ACL_gpP("viaA->isTestPoint" ACL_gpViaA->isTestPoint)
    ACL_gpP("viaA->isFillet" ACL_gpViaA->isFillet)
    ACL_gpP("viaA->isTeardrop" ACL_gpViaA->isTeardrop)
    ACL_gpP("viaA->objType" ACL_gpViaA->objType)
    ACL_gpPX("viaA->testPoint" 'ACL_gpT_g13b)
  )
  when(ACL_gpPinA
    ACL_gpP("pinA->isTestpoint" ACL_gpPinA->isTestpoint)
    ACL_gpP("pinA->isTestPoint" ACL_gpPinA->isTestPoint)
    ACL_gpP("pinA->isFillet" ACL_gpPinA->isFillet)
    ACL_gpPX("pinA->testPoint" 'ACL_gpT_g13c)
  )
  ACL_gpPX("axlDBControl(teardrop)" 'ACL_gpT_g13a)
)

defun(ACL_gpT_g14a () axlCNSGetSpacing(nil nil nil))
defun(ACL_gpT_g14b () axlCNSGetSpacing("DEFAULT" "TOP" "line_line"))
defun(ACL_gpT_g14c () axlCNSGetSpacing("default" "TOP" "line_line"))
defun(ACL_gpT_g14d () axlCNSGetSpacing('DEFAULT "TOP" "line_line"))
defun(ACL_gpT_g14e () axlCNSDesignModeGet(nil))

defun(ACL_gpGate14 ()
  ACL_gpPX("axlCNSGetSpacing(nil nil nil)" 'ACL_gpT_g14a)
  ACL_gpPX("axlCNSGetSpacing(DEFAULT TOP line_line)" 'ACL_gpT_g14b)
  ACL_gpPX("axlCNSGetSpacing(default TOP line_line)" 'ACL_gpT_g14c)
  ACL_gpPX("axlCNSGetSpacing('DEFAULT TOP line_line)" 'ACL_gpT_g14d)
  ACL_gpPX("axlCNSDesignModeGet(nil)" 'ACL_gpT_g14e)
)

defun(ACL_gpT_g15a ()
  let( (o)
    o = errset(when(ACL_gpTextA axlTextOrientationCopy(ACL_gpTextA)))
    when(o o = car(o))
    ACL_gpTmpObj = axlDBCreateText("ACL_PROBE_TMP" ACL_gpTmpPt o "BOARD GEOMETRY/OUTLINE")
  )
)
defun(ACL_gpT_g15b ()
  let( (o)
    o = errset(when(ACL_gpTextA axlTextOrientationCopy(ACL_gpTextA)))
    when(o o = car(o))
    ACL_gpTmpObj = axlDBCreateText("ACL_PROBE_TMP" ACL_gpTmpPt o "BOARD GEOMETRY/SILKSCREEN_TOP")
  )
)
defun(ACL_gpT_g15c ()
  ACL_gpTmpObj = axlDBCreateText("ACL_PROBE_TMP" ACL_gpTmpPt 0 "BOARD GEOMETRY/OUTLINE")
)
defun(ACL_gpT_g15e ()
  ACL_gpTmpObj = axlDBCreateText("ACL_PROBE_TMP" ACL_gpTmpPt 1 "BOARD GEOMETRY/OUTLINE")
)
defun(ACL_gpT_g15d ()
  let( (del)
    del = nil
    when(ACL_gpTmpObj
      if(listp(ACL_gpTmpObj)
        then
          foreach(o ACL_gpTmpObj
            when(axlDeleteObject(o) del = t)
          )
        else
          when(axlDeleteObject(ACL_gpTmpObj) del = t)
      )
    )
    del
  )
)

defun(ACL_gpGate15 ()
  let( (r0 r1 bb)
    ACL_gpP("design->rev" ACL_gpDesign->rev)
    ACL_gpP("design->revCount" ACL_gpDesign->revCount)
    ACL_gpP("design->changeCount" ACL_gpDesign->changeCount)
    bb = ACL_gpDesign->bBox
    ACL_gpP("design->bBox" bb)
    when(bb && listp(bb) && length(bb) >= 2
      ACL_gpTmpPt = list(xCoord(car(bb)) + 100 yCoord(car(bb)) + 100)
      r0 = ACL_gpDesign->revCount
      ACL_gpPX("createText orientCopy OUTLINE" 'ACL_gpT_g15a)
      r1 = ACL_gpDesign->revCount
      when(numberp(r0) && numberp(r1)
        ACL_gpP("revCount delta after create" r1 - r0)
      )
      unless(numberp(r0) && numberp(r1)
        ACL_gpP("revCount delta after create" "revCount not numeric")
      )
      ACL_gpPX("delete tmp obj" 'ACL_gpT_g15d)
      r1 = ACL_gpDesign->revCount
      when(numberp(r0) && numberp(r1)
        ACL_gpP("revCount delta after delete" r1 - r0)
      )
      ACL_gpPX("createText orientCopy SILKSCREEN_TOP" 'ACL_gpT_g15b)
      ACL_gpPX("delete tmp obj" 'ACL_gpT_g15d)
      ACL_gpPX("createText orient-0-numeric OUTLINE" 'ACL_gpT_g15c)
      ACL_gpPX("delete tmp obj" 'ACL_gpT_g15d)
      ACL_gpPX("createText textblock-1 OUTLINE" 'ACL_gpT_g15e)
      ACL_gpPX("delete tmp obj" 'ACL_gpT_g15d)
    )
  )
)

defun(ACL_gpGate16 ()
  let( (mT mNil mOther mErr res v)
    mT = 0
    mNil = 0
    mOther = 0
    mErr = 0
    foreach(c ACL_gpFirstN(ACL_gpDesign->components 800)
      res = errset(c->isMirrored)
      if(res
        then
          v = car(res)
          cond(
            (v == t mT = mT + 1)
            (v == nil mNil = mNil + 1)
            (t mOther = mOther + 1)
          )
        else
          mErr = mErr + 1
      )
    )
    ACL_gpPS("gate16 skeleton bytes" "pending - requires ACL_geoBuildEnvelope")
    ACL_gpP("isMirrored t/nil/other/err first 800" list(mT mNil mOther mErr))
    ACL_gpP("design->bBox" ACL_gpDesign->bBox)
    when(ACL_gpCompA
      ACL_gpP("compA->?" ACL_gpCompA->?)
      ACL_gpP("compA->isMirrored" ACL_gpCompA->isMirrored)
      ACL_gpP("compA->bBox" ACL_gpCompA->bBox)
      ACL_gpP("compA->xy" ACL_gpCompA->xy)
      ACL_gpP("compA->objType" ACL_gpCompA->objType)
      ACL_gpP("compA->rotation" ACL_gpCompA->rotation)
      ACL_gpP("compA->mirrorType" ACL_gpCompA->mirrorType)
      ACL_gpP("compA->refdes" ACL_gpCompA->refdes)
      ACL_gpP("compA->type" ACL_gpCompA->type)
      ACL_gpP("compA->name" ACL_gpCompA->name)
    )
  )
)

defun(ACL_gpT_g17a ()
  let( (br1)
    br1 = nil
    when(ACL_gpNetA && ACL_gpNetA->branches br1 = car(ACL_gpNetA->branches))
    when(br1 list(br1->? br1->objType br1->children))
  )
)

defun(ACL_gpGate17 ()
  let( (multiNet br1 rt pins)
    ACL_gpPS("gate17 skeleton bytes" "pending - requires ACL_geoBuildEnvelope")
    multiNet = nil
    foreach(n ACL_gpDesign->nets
      unless(multiNet
        when(n->branches && length(n->branches) > 1
          multiNet = n
        )
      )
    )
    unless(multiNet
      ACL_gpP("multiBranch net" "none in all nets")
    )
    when(multiNet
      ACL_gpP("multiNet->name" multiNet->name)
      ACL_gpP("multiNet->branches first 4" ACL_gpFirstN(multiNet->branches 4))
      br1 = car(multiNet->branches)
      when(br1
        ACL_gpP("branch->?" br1->?)
        ACL_gpP("branch->objType" br1->objType)
        ACL_gpP("branch->children" br1->children)
        ACL_gpP("branch->net->name" br1->net->name)
        when(br1->children
          ACL_gpP("child1->objType" car(br1->children)->objType)
          ACL_gpP("child1->?" car(br1->children)->?)
        )
      )
      pins = axlPinsOfNet(multiNet nil)
      ACL_gpP("axlPinsOfNet(multiNet nil) count" length(pins))
      ACL_gpP("axlPinsOfNet(multiNet nil) objTypes" ACL_gpObjTypes(pins))
      rt = nil
      foreach(x pins
        unless(rt
          when(x->objType && (x->objType == "rat" || x->objType == "ratT")
            rt = x
          )
        )
      )
      when(rt
        ACL_gpP("rat->objType" rt->objType)
        ACL_gpP("rat->?" rt->?)
        ACL_gpP("rat->net" rt->net)
        ACL_gpP("rat->net->name" rt->net->name)
      )
      unless(rt
        ACL_gpP("rat in pinsOfNet" "none found")
      )
    )
    when(ACL_gpNetA && ACL_gpNetA->branches
      ACL_gpP("NetA->branches count" length(ACL_gpNetA->branches))
      ACL_gpPX("NetA branch1 ->?/objType/children" 'ACL_gpT_g17a)
    )
    ACL_gpP("selcount RATSNESTS" ACL_gpKindCount("RATSNESTS"))
  )
)

defun(ACL_gpGate18 ()
  let( (tb bb2 bbB sel w1 w1w2 w2 t0 t1 c0 c1 i has)
    bb2 = nil
    when(ACL_gpPinA bb2 = ACL_gpPinA->bBox)
    ACL_gpP("pinA->bBox" bb2)
    tb = ACL_gpExpand(bb2 20)
    when(tb
      foreach(k '("PINS" "VIAS" "CLINES" "SHAPES" "TEXT")
        axlClearSelSet()
        axlSetFindFilter(?enabled list("NOALL" k) ?onButtons list(k))
        axlAddSelectBox(tb)
        sel = axlGetSelSet()
        ACL_gpP(strcat("window " k " count") length(sel))
        ACL_gpP(strcat("window " k " objTypes") ACL_gpObjTypes(sel))
        when(k == "PINS"
          has = nil
          foreach(x sel
            when(x == ACL_gpPinA has = t)
          )
          ACL_gpP("pinA in window sel" has)
        )
      )
      bbB = nil
      when(ACL_gpPinB bbB = ACL_gpExpand(ACL_gpPinB->bBox 20))
      when(bbB
        axlClearSelSet()
        axlSetFindFilter(?enabled list("NOALL" "PINS") ?onButtons list("PINS"))
        axlAddSelectBox(tb)
        w1 = length(axlGetSelSet())
        axlAddSelectBox(bbB)
        w1w2 = length(axlGetSelSet())
        axlClearSelSet()
        axlAddSelectBox(bbB)
        w2 = length(axlGetSelSet())
        ACL_gpP("accum w1 (pinA win)" w1)
        ACL_gpP("accum w1+w2 no clear" w1w2)
        ACL_gpP("accum w2 (pinB win)" w2)
        ACL_gpP("accum w1+w2 computed sum" w1 + w2)
      )
      i = 0
      t0 = stringToTime(getCurrentTime())
      c0 = cputime()
      while(i < 200
        axlClearSelSet()
        axlAddSelectBox(tb)
        i = i + 1
      )
      c1 = cputime()
      t1 = stringToTime(getCurrentTime())
      ACL_gpP("timing 200x small-win cputime s" c1 - c0)
      ACL_gpP("timing 200x small-win wall s" t1 - t0)
      i = 0
      t0 = stringToTime(getCurrentTime())
      c0 = cputime()
      while(i < 20
        axlClearSelSet()
        axlAddSelectBox(ACL_gpDesign->bBox)
        i = i + 1
      )
      c1 = cputime()
      t1 = stringToTime(getCurrentTime())
      ACL_gpP("timing 20x designBBox cputime s" c1 - c0)
      ACL_gpP("timing 20x designBBox wall s" t1 - t0)
    )
    unless(tb
      ACL_gpP("pinA bbox" "missing - window tests skipped")
    )
  )
)

defun(ACL_gpGate19 ()
  let( (s0 s1 s2 s3 ok res savedOn savedEnabled)
    ACL_gpP("axlGetFindFilter()" axlGetFindFilter())
    ACL_gpP("axlGetFindFilter(t)" axlGetFindFilter(t))
    when(ACL_gpPinA
      axlClearSelSet()
      axlSetFindFilter(?enabled list("NOALL" "PINS") ?onButtons list("PINS"))
      axlAddSelectBox(ACL_gpExpand(ACL_gpPinA->bBox 20))
      s0 = axlGetSelSet()
      ACL_gpP("s0 count" length(s0))
      savedOn = axlGetFindFilter(t)
      savedEnabled = axlGetFindFilter()
      axlClearSelSet()
      axlSetFindFilter(?enabled list("NOALL" "VIAS") ?onButtons list("VIAS"))
      axlAddSelectAll()
      s1 = axlGetSelSet()
      ACL_gpP("disturbed via selcount" length(s1))
      axlClearSelSet()
      axlAddSelectObject(s0)
      s2 = axlGetSelSet()
      ACL_gpP("restored count" length(s2))
      ok = t
      unless(length(s2) == length(s0) ok = nil)
      foreach(x s0
        unless(member(x s2) ok = nil)
      )
      ACL_gpP("restore set equality" ok)
      axlClearSelSet()
      axlAddSelectObject(s0)
      res = errset(car(5))
      ACL_gpP("errset(car(5)) result" res)
      s3 = axlGetSelSet()
      ACL_gpP("sel count after trapped error" length(s3))
      ACL_gpP("sel preserved after trapped error" length(s3) == length(s0))
      axlSetFindFilter(?enabled savedEnabled ?onButtons savedOn)
      ACL_gpP("filter after restore" axlGetFindFilter())
      ACL_gpP("filter on after restore" axlGetFindFilter(t))
    )
  )
)

defun(ACL_gpGate20 ()
  when(ACL_gpPinA
    ACL_gpP("airgap(pinA pinA)" axlAirGap(ACL_gpPinA ACL_gpPinA))
  )
  when(ACL_gpSameNetP1 && ACL_gpSameNetP2
    ACL_gpP("airgap(sameNetP1 sameNetP2)" axlAirGap(ACL_gpSameNetP1 ACL_gpSameNetP2))
    ACL_gpP("airgap(sameNetP1 sameNetP2 nil)" axlAirGap(ACL_gpSameNetP1 ACL_gpSameNetP2 nil))
    ACL_gpP("airgap(sameNetP1 sameNetP2 'enhanced)" axlAirGap(ACL_gpSameNetP1 ACL_gpSameNetP2 'enhanced))
    ACL_gpP("airgap(sameNetP1 sameNetP2 'overlap)" axlAirGap(ACL_gpSameNetP1 ACL_gpSameNetP2 'overlap))
  )
  when(ACL_gpPinA && ACL_gpCompA
    ACL_gpP("airgap(pinA compA container)" axlAirGap(ACL_gpPinA ACL_gpCompA))
  )
  when(ACL_gpShapeA
    ACL_gpP("shapeA->?" ACL_gpShapeA->?)
    ACL_gpP("shapeA->fill" ACL_gpShapeA->fill)
    ACL_gpP("shapeA->fillType" ACL_gpShapeA->fillType)
    ACL_gpP("shapeA->objType" ACL_gpShapeA->objType)
  )
  when(ACL_gpPinA && ACL_gpPinFar
    ACL_gpP("airgap(pinA pinFar)" axlAirGap(ACL_gpPinA ACL_gpPinFar))
    ACL_gpP("airgap(pinA pinFar 'overlap)" axlAirGap(ACL_gpPinA ACL_gpPinFar 'overlap))
  )
)

defun(ACL_gpT_g21a () axlAirGap(nil nil))
defun(ACL_gpT_g21b () axlAirGap(ACL_gpPinA nil))
defun(ACL_gpT_g21c () axlAirGap(ACL_gpPinA ACL_gpCompA))
defun(ACL_gpT_g21d () axlAirGap(ACL_gpPinA ACL_gpTextA))
defun(ACL_gpT_g21e () axlAirGap(ACL_gpPinA ACL_gpNetA))

defun(ACL_gpGate21 ()
  ACL_gpPX("airgap(nil nil)" 'ACL_gpT_g21a)
  when(ACL_gpPinA
    ACL_gpPX("airgap(pinA nil)" 'ACL_gpT_g21b)
    ACL_gpPX("airgap(pinA compA)" 'ACL_gpT_g21c)
    ACL_gpPX("airgap(pinA textA)" 'ACL_gpT_g21d)
    ACL_gpPX("airgap(pinA netA)" 'ACL_gpT_g21e)
  )
)

defun(ACL_gpMain ()
  ACL_gpTimeStart = getCurrentTime()
  ACL_gpDesign = axlDBGetDesign()
  ACL_gpDesignName = "no-design"
  ACL_gpUnitsRaw = "no-design"
  when(ACL_gpDesign
    ACL_gpDesignName = sprintf(nil "%L" ACL_gpDesign->name)
    ACL_gpUnitsRaw = ACL_gpEsc(sprintf(nil "%L" axlDBGetDesignUnits()))
    ACL_gpCollect()
  )
  ACL_gpPP("esc selftest" ACL_gpEsc(strcat("a" "\"" "b" "\\" "c" "\n" "d")))
  ACL_gpRunGate(1 "axlAirGap_modes" 'ACL_gpGate1)
  ACL_gpRunGate(2 "design_units" 'ACL_gpGate2)
  ACL_gpRunGate(3 "mks_converters" 'ACL_gpGate3)
  ACL_gpRunGate(4 "pinsOfNet" 'ACL_gpGate4)
  ACL_gpRunGate(5 "rotation_scan" 'ACL_gpGate5)
  ACL_gpRunGate(6 "box_overlap" 'ACL_gpGate6)
  ACL_gpRunGate(7 "timing" 'ACL_gpGate7)
  ACL_gpRunGate(8 "geoGetBBox" 'ACL_gpGate8)
  ACL_gpRunGate(9 "design_accessors" 'ACL_gpGate9)
  ACL_gpRunGate(10 "layers" 'ACL_gpGate10)
  ACL_gpRunGate(11 "airgap_shape_cline" 'ACL_gpGate11)
  ACL_gpRunGate(12 "cross_layer_via" 'ACL_gpGate12)
  ACL_gpRunGate(13 "testpoint_props" 'ACL_gpGate13)
  ACL_gpRunGate(14 "cns_spacing" 'ACL_gpGate14)
  ACL_gpRunGate(15 "rev_counters_write" 'ACL_gpGate15)
  ACL_gpRunGate(16 "isMirrored_flip" 'ACL_gpGate16)
  ACL_gpRunGate(17 "rats_branches" 'ACL_gpGate17)
  ACL_gpRunGate(18 "window_selection" 'ACL_gpGate18)
  ACL_gpRunGate(19 "find_filter_restore" 'ACL_gpGate19)
  ACL_gpRunGate(20 "airgap_edge_cases" 'ACL_gpGate20)
  ACL_gpRunGate(21 "airgap_invalid_args" 'ACL_gpGate21)
  ACL_gpEmitReport()
)

let( (res)
  res = errset(ACL_gpMain())
  unless(res
    errset(ACL_gpEmitReport())
  )
)
