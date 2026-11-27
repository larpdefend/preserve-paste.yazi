-- preserve-paste.yazi — paste yanked files with `rsync -a` semantics.
--
-- Why: Yazi's built-in copy already preserves file mtime/atime and mode, but
-- `rsync -a` additionally preserves directory timestamps, ownership (as root),
-- symlinks/specials/devices, and can preserve ACLs/xattrs with -A/-X.
--
-- Requirements: Yazi >= 26.8.15 (cx.yanked yields File objects) and rsync >= 3.1
-- in PATH (3.1+ is needed for --info=progress2).
--
-- Keymap:
--   [[mgr.prepend_keymap]]
--   on = "p"
--   run = "plugin preserve-paste"
--   desc = "Paste with rsync -a"
--
-- Optional:
--   run = "plugin preserve-paste -- --xattrs"        -- also preserve ACL/xattr (-AX)
--   run = "plugin preserve-paste -- --no-progress"  -- disable the header progress
--   run = "plugin preserve-paste -- --bwlimit=5000" -- rsync bandwidth limit, KB/s
--
-- Only local files are supported. For remote sources use WayneKent/rsync-paste
-- or GianniBYoung/rsync.

local busy = false

-- Adds (once) a header component and redraws it.
local set_progress = ya.sync(function(_, text)
	Header._preserve_paste_text = text
	if not Header._preserve_paste_id then
		Header._preserve_paste_id = Header:children_add(function()
			local t = Header._preserve_paste_text
			if not t or t == "" then
				return ""
			end
			return ui.Span(t):fg("yellow")
		end, 1500, Header.RIGHT)
	end
	ui.render()
end)

local snapshot = ya.sync(function()
	local yanked = cx.yanked
	local sources, remote = {}, nil

	for _, file in pairs(yanked) do
		local url = tostring(file.url)
		if url:match("^%a[%w+.-]*://") then
			remote = url
			break
		end
		if url ~= "/" then
			url = url:gsub("/+$", "")
		end
		sources[#sources + 1] = url
	end

	local dest = tostring(cx.active.current.cwd)
	if dest ~= "/" then
		dest = dest:gsub("/+$", "")
	end

	-- smart-paste behaviour: paste into the hovered directory
	local hovered = cx.active.current.hovered
	if hovered and hovered.cha.is_dir then
		dest = tostring(hovered.url):gsub("/+$", "")
	end

	return { sources = sources, cut = yanked.is_cut, dest = dest, remote = remote }
end)

local function notify(content, level, timeout)
	ya.notify {
		title = "preserve-paste",
		content = content,
		timeout = timeout or 5,
		level = level or "info",
	}
end

-- Is `path` equal to `parent` or inside it?
local function within(path, parent)
	return path == parent or path:sub(1, #parent + 1) == parent .. "/"
end

local function rsync_command(flags, sources, dest, progress)
	if not progress then
		return Command("rsync"):arg(flags):arg(sources):arg(dest)
	end

	-- rsync separates progress updates with `\r`, while Yazi's read_line() waits
	-- for `\n`. Turn CR into LF and let bash flush each line to the pipe.
	local script = [[rsync "$@" | while IFS= read -r -d $'\r' line; do printf '%s\n' "$line"; done]]
	return Command("bash"):arg({ "-o", "pipefail", "-c", script, "--" }):arg(flags):arg(sources):arg(dest)
end

local function run_rsync(cmd, action, progress)
	if not progress then
		local status, err = cmd:status()
		if not status then
			return false, "Cannot start rsync: " .. tostring(err)
		end
		if not status.success then
			return false, ("rsync exited with code %s"):format(tostring(status.code))
		end
		return true
	end

	local child, err = cmd:stdout(Command.PIPED):stderr(Command.PIPED):spawn()
	if not child then
		return false, "Cannot start rsync: " .. tostring(err)
	end

	local errbuf, last = "", nil
	while true do
		local line, event = child:read_line()
		if event == 2 then
			break
		elseif not line then
			break
		elseif event == 1 then
			errbuf = (errbuf .. line):sub(-4096)
		else
			local pct = line:match("(%d+)%%")
			if pct and pct ~= last then
				last = pct
				set_progress((" %s %s%% "):format(action, pct))
			end
		end
	end

	local status, werr = child:wait()
	set_progress("")

	if not status then
		return false, "rsync wait failed: " .. tostring(werr)
	end
	if not status.success then
		local msg = ("rsync exited with code %s"):format(tostring(status.code))
		if errbuf ~= "" then
			msg = msg .. ": " .. errbuf:gsub("%s+$", "")
		end
		return false, msg
	end
	return true
end

local entry = function(self, job)
	if busy then
		notify("Already running", "warn", 3)
		return
	end

	local st = snapshot()
	if st.remote then
		notify("Only local files are supported: " .. st.remote, "warn", 6)
		return
	end
	if #st.sources == 0 then
		notify("Nothing is yanked", "warn", 3)
		return
	end

	for _, src in ipairs(st.sources) do
		if within(st.dest, src) then
			-- rsync would recurse into the destination, and cut would then rm the source
			notify(("Refusing to %s %s into itself"):format(st.cut and "move" or "copy", src), "error", 8)
			return
		end
	end

	local progress = job.args["no-progress"] ~= true and ya.target_family() == "unix"
	local flags = { "-a" }
	if job.args.xattrs then
		flags[#flags + 1] = "-AX" -- ACLs + extended attributes
	end
	if progress then
		flags[#flags + 1] = "--info=progress2"
		flags[#flags + 1] = "--no-inc-recursive" -- makes progress2 report a single total
	end
	if job.args.bwlimit then
		flags[#flags + 1] = "--bwlimit=" .. tostring(job.args.bwlimit)
	end
	flags[#flags + 1] = "--"

	local action = st.cut and "Moving" or "Copying"
	notify(("%s %d item(s) -> %s ..."):format(action, #st.sources, st.dest), "info", 4)

	busy = true
	if progress then
		set_progress((" %s… "):format(action))
	end

	local ok, err = run_rsync(rsync_command(flags, st.sources, st.dest, progress), action, progress)
	if not ok then
		busy = false
		if progress then
			set_progress("")
		end
		notify(err, "error", 8)
		return
	end

	if st.cut then
		if progress then
			set_progress(" Removing sources… ")
		end
		local rm, rm_err = Command("rm"):arg({ "-rf", "--" }):arg(st.sources):status()
		if not rm or not rm.success then
			busy = false
			if progress then
				set_progress("")
			end
			notify("Copied, but failed to remove the source: " .. tostring(rm_err), "error", 8)
			ya.emit("refresh", {})
			return
		end
		ya.emit("unyank", {})
	end

	busy = false
	if progress then
		set_progress("")
	end

	ya.emit("refresh", {})
	notify(("%s done: %d item(s) -> %s"):format(action, #st.sources, st.dest), "info", 4)
end

return { entry = entry }
