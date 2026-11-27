-- preserve-paste.yazi — paste yanked files with `rsync -a` semantics.
--
-- Why: Yazi's built-in copy already preserves file mtime/atime and mode, but
-- `rsync -a` additionally preserves directory timestamps, ownership (as root),
-- symlinks/specials/devices, and can preserve ACLs/xattrs with -A/-X.
--
-- Paste semantics mirror the built-in `p` / `P`:
--   - `p`       -> never overwrite: on a name clash pick `name_1`, `name_2`, ...
--   - `P`       -> `--force`: overwrite files, merge directories, skip same path
--   - `x` + `p` -> try rename() first (same filesystem), fall back to rsync + rm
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
--   run = "plugin preserve-paste -- --force"         -- like `P`: overwrite/merge
--   run = "plugin preserve-paste -- --xattrs"        -- also preserve ACL/xattr (-AX)
--   run = "plugin preserve-paste -- --no-progress"   -- disable the header progress
--   run = "plugin preserve-paste -- --bwlimit=5000"  -- rsync bandwidth limit, KB/s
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
	local items, remote = {}, nil

	for _, file in pairs(yanked) do
		local url = file.url
		local raw = tostring(url)
		if raw:match("^%a[%w+.-]*://") then
			remote = raw
			break
		end

		local src = raw
		if src ~= "/" then
			src = src:gsub("/+$", "")
		end

		items[#items + 1] = {
			url = src,
			name = url.name,
			stem = url.stem,
			ext = url.ext,
			is_dir = file.cha.is_dir,
		}
	end

	-- Always paste into the current directory, never into the hovered one.
	local dest = tostring(cx.active.current.cwd)
	if dest ~= "/" then
		dest = dest:gsub("/+$", "")
	end

	return { items = items, cut = yanked.is_cut, dest = dest, remote = remote }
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

local function target_for(item, dest)
	return Url(dest):join(item.name)
end

-- Mirrors yazi-vfs `unique_file()`: `a_1.txt`, `dir_1`, `foo.tar_1.gz`,
-- `A.B_1` for directories, and so on.
local function unique_target(item, dest)
	local base = Url(dest)
	local stem = item.stem or item.name
	local ext = item.ext

	for i = 0, 1000000 do
		local name
		if i == 0 then
			name = item.name
		elseif item.is_dir then
			name = ext and (stem .. "." .. ext .. "_" .. i) or (stem .. "_" .. i)
		else
			name = ext and (stem .. "_" .. i .. "." .. ext) or (stem .. "_" .. i)
		end

		local target = base:join(name)
		local cha, err = fs.cha(target)
		if not cha then
			if err and err.kind ~= "NotFound" then
				return nil, err
			end
			return target
		end
	end

	return nil, "cannot find a unique destination name"
end

local function rsync_command(flags, src, target, progress)
	if not progress then
		return Command("rsync"):arg(flags):arg(src):arg(target)
	end

	-- rsync separates progress updates with `\r`, while Yazi's read_line() waits
	-- for `\n`. Turn CR into LF and let bash flush each line to the pipe.
	local script = [[rsync "$@" | while IFS= read -r -d $'\r' line; do printf '%s\n' "$line"; done]]
	return Command("bash"):arg({ "-o", "pipefail", "-c", script, "--" }):arg(flags):arg(src):arg(target)
end

local function run_rsync(cmd, label, progress)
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
				set_progress((" %s %s%% "):format(label, pct))
			end
		end
	end

	local status, werr = child:wait()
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
	if #st.items == 0 then
		notify("Nothing is yanked", "warn", 3)
		return
	end

	for _, item in ipairs(st.items) do
		if within(st.dest, item.url) then
			-- rsync would recurse into the destination, and cut would then rm the source
			notify(("Refusing to %s %s into itself"):format(st.cut and "move" or "copy", item.url), "error", 8)
			return
		end
	end

	local force = job.args.force == true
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
	local total = #st.items
	notify(("%s %d item(s) -> %s ..."):format(action, total, st.dest), "info", 4)

	busy = true

	local done, failed, skipped = 0, 0, 0
	local last_err, last_target

	for i, item in ipairs(st.items) do
		if not item.name then
			failed = failed + 1
			last_err = "cannot determine the name of " .. item.url
		else
			local target, terr
			if force then
				target = target_for(item, st.dest)
			else
				target, terr = unique_target(item, st.dest)
			end

			if not target then
				failed = failed + 1
				last_err = tostring(terr)
			else
				local target_s = tostring(target)

				-- `P` on the source itself is a no-op, exactly like built-in paste
				if force and item.url == target_s then
					skipped = skipped + 1
				else
					local label = total > 1 and ("%s %d/%d"):format(action, i, total) or action
					if progress then
						set_progress((" %s… "):format(label))
					end

					local ok, err

					-- Same filesystem: rename() keeps everything (hardlinks, owner, xattrs)
					if st.cut then
						ok, err = fs.rename(Url(item.url), target)
					end

					-- Cross-device move, or a copy: rsync into the chosen path.
					-- A trailing slash tells rsync "copy the directory contents into
					-- the target", so the target itself stays the directory name.
					if not ok then
						ok = nil -- rename() failed, not a final error: try rsync
						local src_arg = item.is_dir and (item.url .. "/") or item.url

						if force then
							local tcha = fs.cha(target)
							if tcha then
								if tcha.is_link then
									-- built-in paste unlinks a symlink at the target
									local removed, rerr = fs.remove("file", target)
									if not removed then
										ok, err = false, rerr
									end
								elseif tcha.is_dir ~= item.is_dir then
									ok, err = false,
										tcha.is_dir and "cannot overwrite a directory with a file"
										or "cannot overwrite a file with a directory"
								end
							end
						end

						if ok ~= false then
							ok, err = run_rsync(
								rsync_command(flags, src_arg, target_s, progress),
								label,
								progress
							)

							if ok and st.cut then
								local rm, rm_err =
									Command("rm"):arg({ "-rf", "--" }):arg(item.url):status()
								if not rm or not rm.success then
									ok, err = false,
										"copied, but failed to remove the source: " .. tostring(rm_err)
								end
							end
						end
					end

					if ok then
						done = done + 1
						last_target = target_s
					else
						failed = failed + 1
						last_err = tostring(err)
					end
				end
			end
		end
	end

	if st.cut then
		ya.emit("unyank", {})
	end

	busy = false
	if progress then
		set_progress("")
	end

	ya.emit("refresh", {})
	if last_target then
		-- built-in paste hovers the pasted item after the operation
		ya.emit("reveal", { last_target })
	end

	if failed > 0 then
		notify(
			("%s: %d done, %d failed%s"):format(
				action,
				done,
				failed,
				last_err and (": " .. last_err) or ""
			),
			"error",
			10
		)
	elseif done == 0 and skipped > 0 then
		notify(("Nothing to do: %d source(s) already in place"):format(skipped), "info", 4)
	else
		notify(("%s done: %d item(s) -> %s"):format(action, done, st.dest), "info", 4)
	end
end

return { entry = entry }
