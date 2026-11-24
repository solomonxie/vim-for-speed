-- SQL buffers, no language server: a small parser finds what each name refers to (CTE, table
-- alias, column). Cursor on a name highlights every use of the same thing; gd jumps to it.
-- Jinja ({{ }}, {% %}, {# #}) is blanked first, keeping every character's position.

local M = {}
local NS = vim.api.nvim_create_namespace('sql_names')
local DEBOUNCE_MS = 120

-- never a name: ends a FROM item, starts a clause, or is a type
local KEYWORDS = {}
for word in ([[
select from where join left right inner outer full cross natural lateral on using as and or not in is
null group by order having limit offset fetch with recursive union intersect except all distinct case
when then else end cast over partition rows range between preceding following current unbounded like
ilike exists true false asc desc nulls insert into values update set delete merge matched create replace
table temp temporary view if begin declare qualify window interval struct array returning
string int64 float64 numeric bignumeric bool boolean bytes json int integer bigint smallint varchar char
float double real decimal
]]):gmatch('%S+') do
    KEYWORDS[word] = true
end

local function kw(t, word)
    return t and t.t == 'name' and not t.q and t.v == word
end

local function punct(t, c)
    return t and t.t == 'punct' and t.v == c
end

-- a name that can refer to something: not a keyword, a Jinja blank, or a function call
local function is_name(P, i)
    local t = P.toks[i]
    return t and t.t == 'name' and not t.ph and (t.q or not KEYWORDS[t.v]) and not punct(P.toks[i + 1], '(')
end

---------------------------------------------------------------------------------------------------
-- Parse
---------------------------------------------------------------------------------------------------

-- Jinja out, same length: {{ x }} becomes a name of underscores, {% %} and {# #} spaces.
local function mask(text)
    local function blank(fill)
        return function(m)
            return (m:gsub('[^\n]', fill))
        end
    end
    return (text:gsub('{{.-}}', blank('_')):gsub('{%%.-%%}', blank(' ')):gsub('{#.-#}', blank(' ')))
end

-- tokens: { t = 'name' | 'punct', v = lowercased text, s, e = byte offsets }
local function tokenize(s)
    local toks, i, n = {}, 1, #s
    while i <= n do
        local c, two = s:sub(i, i), s:sub(i, i + 1)
        if c:match('%s') then
            i = i + 1
        elseif two == '--' or c == '#' then
            i = (s:find('\n', i, true) or n) + 1
        elseif two == '/*' then
            local _, e = s:find('*/', i + 2, true)
            i = (e or n) + 1
        elseif c == "'" then
            local j = i + 1
            while j <= n and s:sub(j, j) ~= "'" do
                j = j + (s:sub(j, j) == '\\' and 2 or 1)
            end
            i = j + 1
        elseif c == '`' or c == '"' then
            -- `project.dataset.table`: one name, known by its last part
            local e = s:find(c, i + 1, true) or n
            local inner = s:sub(i + 1, e - 1)
            toks[#toks + 1] = { t = 'name', v = inner:match('[^.]*$'):lower(), s = i, e = e, q = true,
                dotted = inner:find('.', 1, true) ~= nil }
            i = e + 1
        elseif c:match('[%a_@]') then
            local w = s:match('^[%a_@][%w_$]*', i)
            toks[#toks + 1] = { t = 'name', v = w:lower(), s = i, e = i + #w - 1, ph = w:match('^_+$') ~= nil }
            i = i + #w
        elseif c:match('%d') then
            i = i + #s:match('^%d[%w.]*', i)
        else
            toks[#toks + 1] = { t = 'punct', v = c, s = i, e = i }
            i = i + 1
        end
    end
    return toks
end

-- The block (a `(SELECT ...)` / `(WITH ...)`, or 0 for the file) that token i sits in.
local function block_of(P, i)
    local b = P.toks[i].parent
    while b ~= 0 and not P.blocks[b] do
        b = P.toks[b].parent
    end
    return b
end

-- One FROM / JOIN item starting at level index k; returns the index after it.
local function parse_source(P, block, L, k)
    local toks = P.toks
    local t = toks[L[k]]
    local src = {}
    if punct(t, '(') then
        src.sub = P.blocks[L[k]] and L[k]
        k = k + 1  -- the subquery's own tokens aren't on this level
    elseif t and t.t == 'name' and punct(toks[L[k + 1]], '(') then
        k = k + 2  -- UNNEST(...) and other table functions
    elseif t and t.t == 'name' then
        local qualified = t.dotted
        while punct(toks[L[k + 1]], '.') and toks[L[k + 2]] and toks[L[k + 2]].t == 'name' do
            P.srcname[L[k]] = src
            qualified = true
            k = k + 2
        end
        src.name = L[k]
        P.srcname[L[k]] = src
        src.cte = not qualified and P.ctes[toks[L[k]].v] or nil
        k = k + 1
    else
        return k
    end
    if kw(toks[L[k]], 'as') then
        k = k + 1
    end
    local a = toks[L[k]]
    if a and a.t == 'name' and not a.ph and (a.q or not KEYWORDS[a.v]) then
        src.alias = L[k]
        P.defs[L[k]] = true
        k = k + 1
    end
    local key = src.alias or src.name
    if key then
        src.key = toks[key].v
        src.def = src.alias or (src.cte and src.cte.tok) or src.name
        table.insert(block.sources, src)
    end
    return k
end

-- The first SELECT's output columns: `expr AS x` / `expr x` (P.defs) or a bare `t.x` / `x` (P.pass).
local function parse_columns(P, block, L)
    local toks = P.toks
    local k = 1
    while L[k] and not kw(toks[L[k]], 'select') do
        k = k + 1
    end
    local item = {}
    local function flush()
        while item[1] and (kw(toks[item[1]], 'distinct') or kw(toks[item[1]], 'all')) do
            table.remove(item, 1)
        end
        local n, last = #item, item[#item]
        if last and is_name(P, last) then
            if n == 1 or punct(toks[item[n - 1]], '.') then
                P.pass[last] = true
            else
                P.defs[last] = true
            end
            block.cols[toks[last].v] = block.cols[toks[last].v] or last
        end
        item = {}
    end
    for j = k + 1, #L do
        local t = toks[L[j]]
        if punct(t, ',') then
            flush()
        elseif punct(t, ')') or punct(t, ';') or kw(t, 'from') or kw(t, 'where') or kw(t, 'group')
                or kw(t, 'order') or kw(t, 'limit') or kw(t, 'having') or kw(t, 'qualify')
                or kw(t, 'window') or kw(t, 'union') or kw(t, 'into') then
            break
        else
            item[#item + 1] = L[j]
        end
    end
    flush()
end

function M.parse(lines)
    local text = table.concat(lines, '\n')
    local P = { toks = tokenize(mask(text)), blocks = {}, ctes = {}, defs = {}, pass = {}, srcname = {}, starts = {} }
    local toks = P.toks
    local off = 1
    for k, l in ipairs(lines) do
        P.starts[k] = off
        off = off + #l + 1
    end

    local stack = {}
    for i, t in ipairs(toks) do
        t.parent = stack[#stack] or 0
        if punct(t, '(') then
            stack[#stack + 1] = i
        elseif punct(t, ')') and #stack > 0 then
            stack[#stack] = nil
        end
    end
    P.blocks[0] = { level = {}, sources = {}, cols = {} }
    for i, t in ipairs(toks) do
        if punct(t, '(') and (kw(toks[i + 1], 'select') or kw(toks[i + 1], 'with')) then
            P.blocks[i] = { level = {}, sources = {}, cols = {} }
        end
    end
    for i, t in ipairs(toks) do
        local b = P.blocks[t.parent]
        if b then
            b.level[#b.level + 1] = i
        end
    end

    -- CTEs first (`, name AS (`, `WITH name AS (`, `TABLE x.name AS (`): FROM items look them up
    for _, block in pairs(P.blocks) do
        local L = block.level
        for k, i in ipairs(L) do
            if toks[i].t == 'name' and kw(toks[L[k + 1]], 'as') and punct(toks[L[k + 2]], '(') then
                local j = k - 1
                while punct(toks[L[j]], '.') and toks[L[j - 1]] and toks[L[j - 1]].t == 'name' do
                    j = j - 2
                end
                local before = toks[L[j]]
                if punct(before, ',') or kw(before, 'with') or kw(before, 'recursive') or kw(before, 'table')
                        or kw(before, 'view') or kw(before, 'exists') then
                    P.ctes[toks[i].v] = P.ctes[toks[i].v] or { tok = i, body = L[k + 2] }
                    P.defs[i] = true
                end
            end
        end
    end
    for _, block in pairs(P.blocks) do
        local L = block.level
        local k = 1
        while L[k] do
            if kw(toks[L[k]], 'from') or kw(toks[L[k]], 'join') then
                k = parse_source(P, block, L, k + 1)
                while punct(toks[L[k]], ',') do  -- FROM a, UNNEST(a.list) AS x
                    k = parse_source(P, block, L, k + 1)
                end
            else
                k = k + 1
            end
        end
        parse_columns(P, block, L)
    end
    return P
end

---------------------------------------------------------------------------------------------------
-- Resolve
---------------------------------------------------------------------------------------------------

local function find_source(P, b, key)
    while true do
        for _, s in ipairs(P.blocks[b].sources) do
            if s.key == key then
                return s
            end
        end
        if b == 0 then
            return nil
        end
        b = block_of(P, b)
    end
end

local function source_cols(P, s)
    local body = s.sub or (s.cte and s.cte.body)
    return body and P.blocks[body] and P.blocks[body].cols
end

-- Where token i is defined, one step: itself for a definition, nil when unknown (a real table).
function M.resolve(P, i)
    local toks = P.toks
    local t = toks[i]
    if P.defs[i] then
        return i
    end
    local src = P.srcname[i]
    if src then
        return src.name == i and src.cte and src.cte.tok or nil
    end
    local b = block_of(P, i)
    if punct(toks[i + 1], '.') then  -- `b` in b.amount
        local s = find_source(P, b, t.v)
        return s and s.def
    end
    if punct(toks[i - 1], '.') then  -- `amount` in b.amount
        local q = toks[i - 2]
        local s = q and q.t == 'name' and find_source(P, b, q.v)
        local cols = s and source_cols(P, s)
        local c = cols and cols[t.v]
        return c ~= i and c or nil
    end
    if P.ctes[t.v] then
        return P.ctes[t.v].tok
    end
    local s = find_source(P, b, t.v)
    if s then
        return s.def
    end
    -- a bare column: from a CTE or subquery this SELECT reads, else one of its own columns
    for _, src2 in ipairs(P.blocks[b].sources) do
        local cols = source_cols(P, src2)
        local c = cols and cols[t.v]
        if c and c ~= i then
            return c
        end
    end
    local own = P.blocks[b].cols[t.v]
    return own ~= i and own or nil
end

-- Same key = same thing: the definition at the end of the chain, else the name itself.
local function key(P, i)
    P.keys = P.keys or {}
    if P.keys[i] then
        return P.keys[i]
    end
    local r, seen = i, {}
    while not seen[r] do
        seen[r] = true
        local nxt = M.resolve(P, r)
        if not nxt or nxt == r then
            break
        end
        r = nxt
    end
    local k = (r ~= i or P.defs[i] or P.pass[i]) and ('d' .. r) or ('t' .. P.toks[i].v)
    P.keys[i] = k
    return k
end

---------------------------------------------------------------------------------------------------
-- Buffer side
---------------------------------------------------------------------------------------------------

local cache = {}

local function get(buf)
    local tick = vim.api.nvim_buf_get_changedtick(buf)
    local c = cache[buf]
    if not (c and c.tick == tick) then
        c = { tick = tick, P = M.parse(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) }
        cache[buf] = c
    end
    return c.P
end

-- 1-based byte offset -> 0-based row, col
local function to_pos(P, off)
    local lo, hi = 1, #P.starts
    while lo < hi do
        local mid = math.floor((lo + hi + 1) / 2)
        if P.starts[mid] <= off then
            lo = mid
        else
            hi = mid - 1
        end
    end
    return lo - 1, off - P.starts[lo]
end

local function name_at_cursor(P)
    local row, col = unpack(vim.api.nvim_win_get_cursor(0))
    local off = (P.starts[row] or 1) + col
    local lo, hi = 1, #P.toks
    while lo < hi do
        local mid = math.floor((lo + hi + 1) / 2)
        if P.toks[mid].s <= off then
            lo = mid
        else
            hi = mid - 1
        end
    end
    local t = P.toks[lo]
    if t and t.s <= off and off <= t.e and is_name(P, lo) then
        return lo
    end
end

local function jump(P, i)
    vim.cmd("normal! m'")
    local row, col = to_pos(P, P.toks[i].s)
    vim.api.nvim_win_set_cursor(0, { row + 1, col })
end

function M.highlight(buf)
    vim.api.nvim_buf_clear_namespace(buf, NS, 0, -1)
    if vim.bo[buf].filetype ~= 'sql' then
        return
    end
    local P = get(buf)
    local i = name_at_cursor(P)
    if not i then
        return
    end
    local k = key(P, i)
    for j = 1, #P.toks do
        if is_name(P, j) and key(P, j) == k then
            local row, col = to_pos(P, P.toks[j].s)
            local erow, ecol = to_pos(P, P.toks[j].e)
            vim.api.nvim_buf_set_extmark(buf, NS, row, col,
                { end_row = erow, end_col = ecol + 1, hl_group = 'LspReferenceText' })
        end
    end
end

function M.goto_definition()
    local P = get(vim.api.nvim_get_current_buf())
    local i = name_at_cursor(P)
    if not i then
        return
    end
    local r = M.resolve(P, i)
    if r then
        if r ~= i then
            jump(P, r)
        end
        return
    end
    -- not in this file: a CTE from another .sql file in the folder (a Jinja include)
    local name, here = P.toks[i].v, vim.fn.expand('%:p')
    for _, file in ipairs(vim.fn.glob(vim.fn.expand('%:p:h') .. '/*.sql', false, true)) do
        if file ~= here then
            local Q = M.parse(vim.fn.readfile(file))
            if Q.ctes[name] then
                vim.cmd("normal! m'")
                vim.cmd('edit ' .. vim.fn.fnameescape(file))
                jump(Q, Q.ctes[name].tok)
                return
            end
        end
    end
    vim.notify('No definition of ' .. name .. ' found', vim.log.levels.INFO)
end

local timer = nil
local group = vim.api.nvim_create_augroup('SqlNames', { clear = true })

vim.api.nvim_create_autocmd('FileType', {
    group = group,
    pattern = 'sql',
    callback = function(ev)
        for _, lhs in ipairs({ 'gd', '<Leader>d' }) do
            vim.keymap.set('n', lhs, M.goto_definition, { buffer = ev.buf, silent = true, desc = 'SQL: go to definition' })
        end
        vim.api.nvim_create_autocmd({ 'CursorMoved', 'CursorMovedI' }, {
            group = group,
            buffer = ev.buf,
            callback = function()
                vim.api.nvim_buf_clear_namespace(ev.buf, NS, 0, -1)
                if timer then
                    timer:stop()
                    timer:close()
                end
                timer = vim.uv.new_timer()
                timer:start(DEBOUNCE_MS, 0, vim.schedule_wrap(function()
                    timer = nil
                    if vim.api.nvim_buf_is_valid(ev.buf) and vim.api.nvim_get_current_buf() == ev.buf then
                        M.highlight(ev.buf)
                    end
                end))
            end,
        })
        vim.api.nvim_create_autocmd('BufLeave', {
            group = group,
            buffer = ev.buf,
            callback = function()
                vim.api.nvim_buf_clear_namespace(ev.buf, NS, 0, -1)
            end,
        })
        vim.api.nvim_create_autocmd('BufWipeout', {
            group = group,
            buffer = ev.buf,
            callback = function()
                cache[ev.buf] = nil
            end,
        })
    end,
})

_G.SqlNames = M
return M
