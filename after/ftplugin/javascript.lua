-- ]] / [[ jump through the entries of the tagbar's symbols view (nvim-lsp-tagbar), bar open or
-- not: functions, classes, methods, types, interfaces and enums, no inner functions or callbacks.
-- ][ / [] jump to their ends. Without a language server: top-level declarations from treesitter
-- (`const Foo = () => ...` counts as a function, other consts don't).
-- typescript / typescriptreact / javascriptreact load this file too.
-- Set here (not deferred) so the global treesitter.lua ]] / [[ skips this buffer.

local DECLS = {
    function_declaration = true,
    generator_function_declaration = true,
    class_declaration = true,
    abstract_class_declaration = true,
    interface_declaration = true,
    type_alias_declaration = true,
    enum_declaration = true,
}
local FUNC_VALUES = { arrow_function = true, ['function'] = true, function_expression = true, class = true }

local function is_decl(node)
    if node:type() == 'export_statement' then
        local inner = node:field('declaration')[1]
        if not inner then
            return false
        end
        node = inner
    end
    if DECLS[node:type()] then
        return true
    end
    if node:type() == 'lexical_declaration' or node:type() == 'variable_declaration' then
        for child in node:iter_children() do
            if child:type() == 'variable_declarator' then
                local value = child:field('value')[1]
                -- also `const Foo = memo(() => ...)` / `forwardRef(...)`
                if value and value:type() == 'call_expression' then
                    local args = value:field('arguments')[1]
                    value = args and args:named_child(0)
                end
                if value and FUNC_VALUES[value:type()] then
                    return true
                end
            end
        end
    end
    return false
end

-- { {start_row, end_row}, ... } of the top-level declarations, 0-based
local function ts_decls(buf)
    local ok, parser = pcall(vim.treesitter.get_parser, buf)
    if not ok or not parser then
        return {}
    end
    local root = parser:parse()[1]:root()
    local list = {}
    for node in root:iter_children() do
        if is_decl(node) then
            local srow, _, erow = node:range()
            table.insert(list, { srow, erow })
        end
    end
    return list
end

local function decls(buf)
    local ok, tagbar = pcall(require, 'nvim-lsp-tagbar')
    if ok and tagbar.symbol_lines and next(vim.lsp.get_clients({ bufnr = buf, method = 'textDocument/documentSymbol' })) then
        local list = {}
        for _, s in ipairs(tagbar.symbol_lines(buf)) do
            table.insert(list, { s.line, s.end_line })
        end
        if #list > 0 then
            return list
        end
    end
    return ts_decls(buf)
end

local function jump(forward, to_end)
    return function()
        local buf = vim.api.nvim_get_current_buf()
        local row = vim.api.nvim_win_get_cursor(0)[1] - 1
        local rows = {}
        for _, d in ipairs(decls(buf)) do
            table.insert(rows, to_end and d[2] or d[1])
        end
        table.sort(rows)
        local target = row
        for _ = 1, vim.v.count1 do
            local found
            if forward then
                for _, r in ipairs(rows) do
                    if r > target then found = r break end
                end
            else
                for i = #rows, 1, -1 do
                    if rows[i] < target then found = rows[i] break end
                end
            end
            if not found then break end
            target = found
        end
        if target ~= row then
            vim.cmd("normal! m'")
            vim.api.nvim_win_set_cursor(0, { target + 1, 0 })
            vim.cmd('normal! ^')
        end
    end
end

local opts = { buffer = true, silent = true }
vim.keymap.set({ 'n', 'x', 'o' }, ']]', jump(true, false), opts)
vim.keymap.set({ 'n', 'x', 'o' }, '[[', jump(false, false), opts)
vim.keymap.set({ 'n', 'x', 'o' }, '][', jump(true, true), opts)
vim.keymap.set({ 'n', 'x', 'o' }, '[]', jump(false, true), opts)
