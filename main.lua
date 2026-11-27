-- preserve-paste.yazi — paste yanked files with `rsync -a` semantics.
--
-- Why: Yazi's built-in copy already preserves file mtime/atime and mode, but
-- `rsync -a` additionally preserves directory timestamps, ownership (as root),
-- symlinks/specials/devices, and can preserve ACLs/xattrs with -A/-X.
--
-- Requirements: Yazi >= 26.8.15 (cx.yanked yields File objects) and rsync in PATH.
--
-- Keymap:
--   [[mgr.prepend_keymap]]
--   on = "p"
--   run = "plugin preserve-paste"
--   desc = "Paste with rsync -a"
--
-- Optional ACL/xattr preservation (rsync -a does NOT include them by default):
--   run = "plugin preserve-paste -- --xattrs"
--
-- Only local files are supported. For remote sources use WayneKent/rsync-paste
-- or GianniBYoung/rsync.

local busy = false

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

	local flags = { "-a" }
	if job.args.xattrs then
		flags[#flags + 1] = "-AX" -- ACLs + extended attributes
	end
	flags[#flags + 1] = "--"

	local action = st.cut and "Moving" or "Copying"
	notify(("%s %d item(s) -> %s ..."):format(action, #st.sources, st.dest), "info", 4)

	busy = true

	local status, err = Command("rsync"):arg(flags):arg(st.sources):arg(st.dest):status()
	if not status then
		busy = false
		notify("Cannot start rsync: " .. tostring(err), "error", 8)
		return
	end
	if not status.success then
		busy = false
		notify(("rsync exited with code %s"):format(tostring(status.code)), "error", 8)
		return
	end

	if st.cut then
		local rm, rm_err = Command("rm"):arg({ "-rf", "--" }):arg(st.sources):status()
		if not rm or not rm.success then
			busy = false
			notify("Copied, but failed to remove the source: " .. tostring(rm_err), "error", 8)
			ya.emit("refresh", {})
			return
		end
		ya.emit("unyank", {})
	end

	busy = false

	ya.emit("refresh", {})
	notify(("%s done: %d item(s) -> %s"):format(action, #st.sources, st.dest), "info", 4)
end

return { entry = entry }
