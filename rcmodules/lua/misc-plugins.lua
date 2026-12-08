
-- Src: vim/rcmodules/hop.vim
if string.find(vim.o['runtimepath'], 'hop') then
    require('hop').setup()
end


-- Src: vim/rcmodules/blankline.vim
if string.find(vim.o['runtimepath'], 'indent%-blankline') then
    require('ibl').setup({
        -- REF: `:help ibl.config`
        indent = {
            char = "▏",
            -- tab_char = { "a", "b", "c" },
            -- highlight = { "Function", "Label" },
            smart_indent_cap = true,
            priority = 2,
            repeat_linebreak = false,
        },
        whitespace = {
            remove_blankline_trail = false,
        },
        scope = { enabled = false },  -- highlight current scope
        -- show_trailing_blankline_indent = true,
    })
    local hooks = require("ibl.hooks")
    hooks.register(
        hooks.type.WHITESPACE,
        hooks.builtin.hide_first_space_indent_level
    )
end


-- Src: vim/rcmodules/gitsigns.vim
if string.find(vim.o['runtimepath'], 'gitsigns') then
    require('gitsigns').setup({
        signs_staged_enable = true,
        signcolumn = true,  -- Toggle with `:Gitsigns toggle_signs`
        numhl = false, -- Toggle with `:Gitsigns toggle_numhl`
        linehl = false, -- Toggle with `:Gitsigns toggle_linehl`
        word_diff = false, -- Toggle with `:Gitsigns toggle_word_diff`
        watch_gitdir = {
            interval = 100,
            follow_files = true
        },
        auto_attach = true,
        attach_to_untracked = true,
        current_line_blame = false, -- Toggle with `:Gitsigns toggle_current_line_blame`
        current_line_blame_opts = {
            virt_text = true,
            virt_text_pos = 'eol', -- 'eol' | 'overlay' | 'right_align'
            delay = 1000,
            ignore_whitespace = false,
            virt_text_priority = 100,
        },
        current_line_blame_formatter = '<author>, <author_time:%R> - <summary>',
        sign_priority = 6,
        update_debounce = 1000,
        status_formatter = nil, -- Use default
        max_file_length = 10000,
        preview_config = {
            -- Options passed to nvim_open_win
            border = 'single',
            style = 'minimal',
            relative = 'cursor',
            row = 0,
            col = 1
        },
    })
end



-- Src: vim/rcmodules/misc.vim
if string.find(vim.o['runtimepath'], 'nvim%-marks') then
    -- Marks folder: g:nvim_marks_dir in ~/.vimrc-local.vim
    require('nvim-marks').setup()
end

if string.find(vim.o['runtimepath'], 'nvim%-repo%-browser') then
    require('repo-browser').setup()
end

if string.find(vim.o['runtimepath'], 'nvim%-git%-flow') then
    require('nvim-git-flow').setup({
        base = 'HEAD',  -- :ChangeGitDiffBase switches it (no arg = where the branch forked from main)
    })
    -- No keys from the plugin: same as gitgutter plus gD (diff tab), tb (blame); :GitHunkStage/:GitHunkUndo.
    local gitsigns = require('nvim-git-flow.signs')
    local map = function(key, rhs, desc) vim.keymap.set('n', key, rhs, { silent = true, desc = desc }) end
    map('gn', gitsigns.next_hunk, 'Git: next hunk')
    map('gp', gitsigns.prev_hunk, 'Git: previous hunk')
    map('gP', gitsigns.preview_hunk, 'Git: preview hunk')
    map('gz', gitsigns.toggle_fold, 'Git: fold all but hunks')
    map('gD', '<Cmd>DiffSplit<CR>', 'Git: diff tab vs base')
    map('tb', '<Cmd>GitBlameToggle<CR>', 'Git: toggle line blame')
end

if string.find(vim.o['runtimepath'], 'nvim%-lsp%-tagbar') then
    require('nvim-lsp-tagbar').setup({
        -- left sidebar, as wide as NERDTree; j/k shows each symbol in the source window
        position = 'left',
        width = 50,
        auto_preview = true,
        -- emmylua_ls emits no symbol for anonymous functions, so command
        -- and autocmd handlers are matched by name here instead.
        queries = {
            lua = {
                { label = '[U]', query = [[
                    ((function_call
                       name: (_) @fn
                       (#eq? @fn "vim.api.nvim_create_user_command")
                       arguments: (arguments (string content: (string_content) @name))) @scope)
                ]] },
                { label = '[A]', query = [[
                    ((function_call
                       name: (_) @fn
                       (#eq? @fn "vim.api.nvim_create_autocmd")
                       arguments: (arguments . (_) @name)) @scope)
                ]] },
            },
        },
    })
    -- ff: open the bar on the current file, or jump into it; ! in the bar locks it open.
    vim.keymap.set('n', 'ff', require('nvim-lsp-tagbar').find, { desc = 'File tree, current file revealed' })
    -- `vim some/folder/`: work in that folder, an empty buffer and the file tree instead of netrw's
    -- listing (`:e folder/` later still opens netrw)
    vim.api.nvim_create_autocmd('VimEnter', {
        nested = true,
        callback = function()
            local dir = vim.fn.argc() == 1 and vim.fn.argv(0) or ''
            if dir == '' or vim.fn.isdirectory(dir) == 0 then
                return
            end
            vim.cmd.cd(vim.fn.fnameescape(dir))
            local listing = vim.api.nvim_get_current_buf()
            vim.cmd.enew()
            if vim.api.nvim_buf_is_valid(listing) and listing ~= vim.api.nvim_get_current_buf() then
                vim.api.nvim_buf_delete(listing, { force = true })
            end
            vim.cmd.argdelete('*')
            require('nvim-lsp-tagbar').find()
        end,
    })
end
