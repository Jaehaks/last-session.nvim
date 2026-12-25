local config = require('last-session.config')
local utils = require('last-session.utils')

local M = {}

-- change separator depends on OS
local isWin = vim.fn.has('win32')
local sep1, sep2 = '\\', '/'
if isWin == 1 then
	sep1, sep2 = '/', '\\'
end

---@class LastSession.BufferData
---@field bufnr number buffer number, updated to the new one when session is loaded
---@field lnum number last cursor line
---@field path string absolute file path with unified separator

---@class LastSession.CursorData
---@field line number cursor line (1-based)
---@field col number cursor column (0-based)

---@class LastSession.WindowData
---@field winid number window id when session is saved
---@field winnum number window number, used to find the window when session is loaded
---@field bufnr number buffer number when session is saved
---@field bufidx number|nil index in LastSession.SessionData.buffers
---@field focused number 1 if the window was focused, otherwise 0
---@field cursor LastSession.CursorData
---@field topline number first visible line of the window

---@class LastSession.SessionData
---@field buffers LastSession.BufferData[] opened buffer data
---@field windows LastSession.WindowData[] window data
---@field layout table result of vim.fn.winlayout()

-- loaded data, empty table until session is loaded
---@type LastSession.SessionData|{}
local loaded_session_data = {}

-- Save current opened buffer list
M.save_session = function()
	local options = config.get_config()

	-- check session_file is existed and make it if not
	local session_dir = vim.fs.dirname(options.path)
	local session_file = options.path
	utils.check_dir(session_dir)

	-- delete ignored buffer
	local buffers = {}
	local buflist = vim.api.nvim_list_bufs()             -- get all buffer number list
	for _, bufnr in pairs(buflist) do
		local file_path = utils.filter_ignored(bufnr)
		if not file_path then
			vim.api.nvim_buf_delete(bufnr, {unload = true})
		elseif file_path == "" then
			-- if file name doesn't exist like dashboard, it is ignored to insert save table
		else
			table.insert(buffers, bufnr)
		end
	end

	-- if table is empty, don't save session file
	if #buffers == 0 then
		return
	end

	-- get list of opened buffers
	local session_data = {                               -- total file_data list of opened buffer
		buffers = {},                                    -- opened buffer data
		windows = {},                                    -- window data
		layout = vim.fn.winlayout()                      -- row/col Hierarchy
	}

	-- Find file data of the loaded session by file path
	---@param filepath string absolute file path with unified separator
	---@return LastSession.BufferData? file_data matched item, nil if session isn't loaded or there is no match
	local function get_filedata(filepath)
		if not loaded_session_data.buffers then
			return nil
		end
		for _, file in ipairs(loaded_session_data.buffers) do
			if file.path == filepath then
				return file
			end
		end
		return nil
	end
	for _, bufnr in ipairs(buffers) do -- get buffer number
		local file_path = vim.api.nvim_buf_get_name(bufnr) -- get absolute path
		file_path = file_path:gsub(sep1, sep2) -- unify the separator
		local bufinfo = vim.fn.getbufinfo(bufnr)[1]
		local loaded_file_data = get_filedata(file_path)
		local lnum = bufinfo.loaded == 1 and bufinfo.lnum or (loaded_file_data and loaded_file_data.lnum or 1)
		local lc = vim.api.nvim_buf_line_count(bufnr)
		lnum = (lnum < 1 or lc < lnum) and 1 or lnum
		-- save buffer information
		local file_data = {
			bufnr   = bufnr,
			lnum    = lnum,
			path    = file_path,
		}
		table.insert(session_data.buffers, file_data)
	end

	-- get current window layout
	local has_focused = false
	local focused_winid = vim.api.nvim_get_current_win() -- get focused winid
	local wins = vim.api.nvim_list_wins() -- get all winid
	for _, winid in ipairs(wins) do
		local bufnr = vim.api.nvim_win_get_buf(winid)
		local winnum = vim.api.nvim_win_get_number(winid)
		local curosr = vim.api.nvim_win_get_cursor(winid)
		local topline = vim.fn.line('w0', winid)
		local bufidx = utils.get_bufidx(bufnr, session_data.buffers)
		local is_float = vim.api.nvim_win_get_config(winid).relative ~= ''
		local win_data = {
			winid = winid,
			winnum = winnum,
			bufnr = bufnr,
			bufidx = bufidx,
			focused = winid == focused_winid and 1 or 0,
			cursor = {
				line = curosr[1],
				col = curosr[2],
			},
			topline = topline,
		}

		-- check win_data is valid.
		-- Sometimes nvim_list_wins() includes invisible [SCRATCH] buffer and floating window
		if bufidx and not is_float then
			table.insert(session_data.windows, win_data)
			if win_data.focused == 1 then
				has_focused = true
			end
		end
	end

	-- if there is no focused file, first file is focused
	if not has_focused and #session_data.windows > 0 then
		session_data.windows[1].focused = 1
	end

	-- save session
	local success = pcall(function()
		vim.fn.writefile({vim.json.encode(session_data)}, session_file)
	end)

	if success then
		vim.notify('Session saved to ' .. session_file, vim.log.levels.INFO )
	else
		vim.api.nvim_echo({{'Error: Could not write to session file'}}, false, {err = true})
	end
end

-- Restore last session
M.load_session = function()
	local options = config.get_config()
	local session_file = options.path

	-- check if session file is exists
	if vim.fn.filereadable(session_file) ~= 1 then
		vim.api.nvim_echo({{'Error: No session file found at ' .. session_file}}, false, {err = true})
		return
	end

	-- check if session file contents is empty
	local lines = vim.fn.readfile(session_file)
	if not lines and #lines == 0 then
		vim.api.nvim_echo({{'Error: Could not read session file'}}, false, {err = true})
		return
	end

	-- decode session file contents
	local ok, session_data = pcall(vim.json.decode, lines[1])
	if not ok then
		vim.api.nvim_echo({{'Error: Invalid session file format'}}, false, {err = true})
		return
	end
	loaded_session_data = session_data -- update session data

	-- get current opened buffer list to close them
	local buffers = vim.api.nvim_list_bufs() -- get opened buffer before load session
	local buffers_fordelete = {}
	for _, bufnr in ipairs(buffers) do -- get buffer number
		local file_path = utils.filter_ignored(bufnr)
		if file_path and file_path ~= "" then
			local file_data = {
				bufnr   = bufnr,
				path    = file_path:gsub(sep1, sep2), -- unify the separator
			}
			table.insert(buffers_fordelete, file_data)
		end
	end

	-- check duplicate items between buffers_fordelete and session_data.buffers
	local hash = {}
	for _, buffer in ipairs(loaded_session_data.buffers) do
		hash[buffer.path] = true -- loaded_session_data.buffers are always valid
	end

	for i = #buffers_fordelete, 1, -1 do -- reverse order to prevent changing index when item is removed in table
		local item = buffers_fordelete[i]
		if hash[item.path] then
			table.remove(buffers_fordelete, i)
		end
	end


	-- load buffers
	vim.api.nvim_create_augroup('LastSession_BufWinEnter', {clear = true})
	for i, file_data in ipairs(loaded_session_data.buffers) do
		if vim.fn.filereadable(file_data.path) == 1 then
			-- add all session buffers with unload state
			local bufnr = vim.fn.bufadd(file_data.path)
			vim.api.nvim_set_option_value('buflisted', true, {buf = bufnr})
			loaded_session_data.buffers[i].bufnr = bufnr

			-- reload cursor location of all buffer
			vim.api.nvim_create_autocmd({'BufWinEnter'}, {
				group = 'LastSession_BufWinEnter',
				buffer = bufnr,
				once = true,
				callback = function ()
					vim.api.nvim_win_set_cursor(0, {file_data.lnum, 0})
				end
			})
		end
	end

	-- check the session data is valid
	if #loaded_session_data.buffers == 0 then
		vim.notify('Last-session : There are no saved session', vim.log.levels.WARN )
		return
	end

	-- set layout
	local function create_layout(layout)
		if layout[1] == 'row' or layout[1] == 'col' then
			local split_cmd = layout[1] == 'row' and 'vsplit' or 'split'
			local child = layout[2]

			create_layout(child[1])
			for i = 2, #child do
				vim.cmd(split_cmd)
				create_layout(child[i])
			end
		end
	end
	create_layout(loaded_session_data.layout)

	-- open visible buffer
	local focused_winid = 0
	for _, win_data in ipairs(loaded_session_data.windows) do
		local winid = vim.fn.win_getid(win_data.winnum)
		local bufnr = loaded_session_data.buffers[win_data.bufidx].bufnr
		vim.api.nvim_win_set_buf(winid, bufnr)
		vim.api.nvim_win_set_cursor(winid, {win_data.cursor.line, win_data.cursor.col})
		vim.api.nvim_set_current_win(winid)
		vim.fn.winrestview({topline = win_data.topline}) -- winrestview needs to set current win
		if win_data.focused == 1 then
			focused_winid = winid
		end
		-- vim.print({winid, bufnr, win_data.cursor, win_data.topline})
	end
	vim.api.nvim_set_current_win(focused_winid)

	-- delete current session
	for _, buffer in pairs(buffers_fordelete) do
		vim.api.nvim_buf_delete(buffer.bufnr, {unload = false}) -- wipe buffer
	end
end

-- View last-session file
M.view_session = function ()
	local options = config.get_config()
    local session_file = options.path

    -- Check whether session_file exists
    if vim.fn.filereadable(session_file) ~= 1 then
        vim.api.nvim_echo({{'Error: No session file: ' .. session_file}}, false, {err = true})
        return
    end

    -- Check whether 'jq' is installed
    if not vim.fn.executable('jq') then
        vim.api.nvim_echo({{'Error: jq not installed'}}, false, {err = true})
        return
    end

    -- read output of jq
    local output = vim.fn.systemlist('jq . ' .. vim.fn.shellescape(session_file))
    if vim.v.shell_error ~= 0 then
        vim.api.nvim_echo({{'Error: jq failed to read ' .. session_file}}, false, {err = true})
        return
    end

	-- remove carriage return
	for i, line in ipairs(output) do
		output[i] = line:gsub('\r', '')
	end

    -- create new buffer
	vim.cmd('tabnew') -- [No Name] buffer is created after new tab
	local winid = vim.api.nvim_get_current_win()
	local old_bufnr = vim.api.nvim_get_current_buf()
    local bufnr = vim.api.nvim_create_buf(false, true) -- scratched buffer, nobuflisted
    vim.api.nvim_buf_set_name(bufnr, '[View] ' .. vim.fn.fnamemodify(session_file, ':~'))
	vim.api.nvim_win_set_buf(winid, bufnr)
	vim.api.nvim_buf_delete(old_bufnr, {force = true})

    -- write the contents to buffer
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, output)
	vim.api.nvim_set_option_value('filetype', 'json', { buf = bufnr })
	vim.api.nvim_set_option_value('buftype', 'nofile', { buf = bufnr })
	vim.api.nvim_set_option_value('bufhidden', 'wipe', { buf = bufnr })
	vim.api.nvim_set_current_buf(bufnr)
	vim.api.nvim_set_option_value('modifiable', false, { buf = bufnr })

    -- set new keymap for current buffer
    vim.keymap.set('n', 'q', ':tabclose<CR>', { buffer = bufnr, noremap = true, silent = true })
end


return M
