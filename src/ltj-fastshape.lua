--
-- ltj-fastshape.lua
--
luatexja.load_module 'base';      local ltjb = luatexja.base
luatexja.load_module 'jfont';     local ltjf = luatexja.jfont
luatexja.load_module 'pretreat';  local ltjp = luatexja.pretreat

local to_direct = node.direct.todirect
local node_new = node.direct.new
local node_free = node.direct.flush_list
local getnext = node.direct.getnext
local getid = node.direct.getid
local getchar = node.direct.getchar
local setchar = node.direct.setchar
local setfont = node.direct.setfont
local getoffsets = node.direct.getoffsets
local getdisc = node.direct.getdisc
local traverse_char = node.direct.traverse_char
local traverse_id = node.direct.traverse_id
local id_glyph = node.id 'glyph'
local id_disc = node.id 'disc'
local props = node.direct.get_properties_table()

local font_metric_table = ltjf.font_metric_table
local identifiers = fonts.hashes.identifiers
local otf_dataset = fonts.handlers.otf.dataset
local registered = fonts.handlers.otf.features.processors.node
local ccc = require 'luaotfload-unicode'.ccc

local NOOP = { function (head) return head end }

-- luaotfloadが既定で組み込む処理．これ以外があるフォントは対象外
local known_process = {
   szss = true, normalize = true, amtra = true, analyze = true,
   features = true, notdef = true, invisible = true,
}
local known_stepless = { marked_push = true, marked_pop = true }

local function is_known(procs, ds)
   local used = {}
   for i = 1, #procs do
      local name
      for j = 1, #registered do
         if registered[j].action==procs[i] then name = registered[j].name; break end
      end
      if not known_process[name] then return false end
      used[name] = true
   end
   for i = 1, #ds do
      local seq = ds[i][3]
      if not seq.steps and not known_stepless[seq.type] then return false end
   end
   return true, used.normalize, used.normalize or used.amtra
end

-- 前後の文字によって結果が変わりうる文字かどうか
-- 異体字セレクタ（luaotfloadが直前の文字を置き換える）
local function is_varsel(c)
   return (c>=0xFE00 and c<=0xFE0F) or (c>=0xE0100 and c<=0xE01EF)
end
-- 結合クラスが0で，直前の文字と合成されうる文字を含む範囲（normalize）
local function may_compose(c)
   return (c>=0x300 and c<0x370) or (c>=0x500 and c<0x2000)
      or (c>=0x10000 and (c<0x20000 or c>=0x40000))
end

-- 合字の2文字目以降に現れる文字の集合（合字の系列ごと）
local lig_rest = setmetatable({}, {__mode = 'k', __index = function (t, seq)
   local s = {}
   local function walk(tree)
      for k, v in pairs(tree) do
         if type(k)=='number' then
            s[k] = true
            if type(v)=='table' then walk(v) end
         end
      end
   end
   local steps = seq.steps
   for j = 1, #steps do
      local cov = steps[j].coverage
      if cov then
         for _, tree in pairs(cov) do
            if type(tree)=='table' then walk(tree) end
         end
      end
   end
   t[seq] = s
   return s
end})

-- 1対1の置き換え以外の機能に関わりうるか
local function feature_contextual(st, c)
   local ds = st.dataset
   for i = 1, #ds do
      local e = ds[i]
      local seq = e[3]
      local steps = seq.steps
      if steps then
         if seq.type=='gsub_single' and not e[2] then
            for j = 1, #steps do
               local cov = steps[j].coverage
               local r = cov and cov[c]
               if r then
                  if type(r)~='number' then return true end
                  c = r; break
               end
            end
         elseif seq.type=='gsub_ligature' then
            if lig_rest[seq][c] then return true end
         else
            for j = 1, #steps do
               local cov = steps[j].coverage
               if cov and cov[c] then return true end
            end
         end
      end
   end
   return false, c
end

-- 文字cを1つだけ含むリストにluaotfloadの処理を実行し，結果を調べる
local function classify(st, f, c)
   -- 結合クラスが0でない文字は，normalize，amtraが並べ替える
   if is_varsel(c) or (st.reorder and ccc[c])
      or (st.normalize and may_compose(c)) then
      return false
   end
   local ctx, expect = feature_contextual(st, c)
   if ctx then return false end
   local g = node_new(id_glyph, 0)
   setfont(g, f, c)
   local head = g
   local procs = st.processes
   for i = 1, #procs do
      head = procs[i](head, f, 0, nil, 1) or head
   end
   local r = false
   if head==g and not getnext(g) and getid(g)==id_glyph then
      local xo, yo = getoffsets(g)
      local pr = props[g]
      if xo==0 and yo==0 and not (pr and pr.injections) then
         r = getchar(g)
         if r~=expect then r = false end
      end
   end
   if head then node_free(head) end
   return r
end

local st_by_shared, foreign = {}, {}
local jfast = setmetatable({}, {__index = function (t, f)
   local st = false
   local d = identifiers[f]
   local sh = d and d.shared
   if sh then
      if font_metric_table[f] then
         st = st_by_shared[sh]
         if st==nil then
            st = false
            local pr, procs = d.properties, sh.processes
            if not foreign[sh] and pr and pr.mode=='node'
               and not (sh.dynamics and next(sh.dynamics))
               and type(procs)=='table' and #procs>0 then
               local ds = otf_dataset(d, f, 0)
               local ok, normalize, reorder = is_known(procs, ds)
               if ok then
                  st = { shared = sh, processes = procs, dataset = ds, map = {},
                         normalize = normalize, reorder = reorder,
                         stamp = 0, dirty = false, off = false }
               end
            end
            st_by_shared[sh] = st
         end
      else
         -- 和文フォントとsharedを共有する欧文フォント
         foreign[sh] = true
         local s = st_by_shared[sh]
         if s then s.off = true; s.dirty = true end
      end
   end
   t[f] = st
   return st
end})

local stamp, nswap = 0, 0
local seen, swapped, pend_n, pend_c, pend_st = {}, {}, {}, {}, {}

local function restore()
   for i = 1, nswap do
      local st = swapped[i]
      local sh = st.shared
      if sh.processes==NOOP then sh.processes = st.processes end
      swapped[i] = nil
   end
   nswap = 0
end

-- discretionaryの中に和文フォントのグリフがあれば，そのフォントは省略しない
local function mark_disc(l, nseen)
   for p, c, f in traverse_char(l) do
      local st = jfast[f]
      if st then
         if st.stamp~=stamp then
            st.stamp = stamp
            nseen = nseen + 1; seen[nseen] = st
         end
         st.dirty = true
      end
   end
   return nseen
end

local function fastshape(head)
   if not ltjp.ja_glyph_found then return end
   stamp = stamp + 1
   local nseen, npend = 0, 0
   local h = to_direct(head)
   for p, c, f in traverse_char(h) do
      local st = jfast[f]
      if st then
         if st.stamp~=stamp then
            st.stamp = stamp
            st.dirty = st.off or st.shared.processes~=st.processes
            nseen = nseen + 1; seen[nseen] = st
         end
         if not st.dirty then
            local map = st.map
            local r = map[c]
            if r==nil then
               map[c] = false
               r = classify(st, f, c); map[c] = r
            end
            if r==false then
               st.dirty = true
            elseif r~=c then
               npend = npend + 1
               pend_n[npend], pend_c[npend], pend_st[npend] = p, r, st
            end
         end
      end
   end
   if nseen==0 then return end
   for d in traverse_id(id_disc, h) do
      local pre, post, rep = getdisc(d)
      if pre then nseen = mark_disc(pre, nseen) end
      if post then nseen = mark_disc(post, nseen) end
      if rep then nseen = mark_disc(rep, nseen) end
   end
   for i = 1, nseen do
      local st = seen[i]
      if not st.dirty then
         st.shared.processes = NOOP
         nswap = nswap + 1; swapped[nswap] = st
      end
      seen[i] = nil
   end
   for i = 1, npend do
      if not pend_st[i].dirty then setchar(pend_n[i], pend_c[i]) end
      pend_n[i], pend_st[i] = nil, nil
   end
end

if not luatexja_nofastshape then
   for _, n in ipairs { 'pre_linebreak_filter', 'hpack_filter' } do
      local name = 'luaotfload.node_processor'
      local pr = luatexbase.priority_in_callback(n, name)
      if pr then
         local f = luatexbase.remove_from_callback(n, name)
         ltjb.add_to_callback(n, function (head, ...)
            if nswap>0 then restore() end
            fastshape(head)
            head = f(head, ...)
            if nswap>0 then restore() end
            return head
         end, name, pr)
      end
   end
end
