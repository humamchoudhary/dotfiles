-- lua/lang/tomcat.lua
-- Tomcat from inside the editor: start/stop the server, tail its log, build and
-- drop a WAR into webapps, and attach the debugger to a running instance.
--
-- Anything that touches CATALINA_HOME or systemd runs in a terminal split
-- rather than through vim.fn.system(), because /opt/tomcat* is usually
-- root-owned and sudo needs a tty to prompt for the password. When nvim is
-- already running as root the sudo prefix is dropped -- see sudo() below.
--
-- Overridable before this module is set up:
--   vim.g.tomcat_home        CATALINA_HOME (default: autodetected)
--   vim.g.tomcat_service     systemd unit  (default: autodetected)
--   vim.g.tomcat_port        HTTP port     (default: 8080)
--   vim.g.tomcat_debug_port  JDWP port     (default: 8000)

local M = {}

local uv = vim.uv or vim.loop

local function exists(path)
	return path ~= nil and path ~= "" and uv.fs_stat(path) ~= nil
end

--- Are we already root? (`sudo nvim`, or root's own shell.)
local function is_root()
	return uv.getuid ~= nil and uv.getuid() == 0
end

--- "sudo " for a normal user, "" when we already are root.
--- Prefixing sudo as root mostly works, but it is noise in every command the
--- user sees, it needs sudo installed, and root is not always in sudoers.
local function sudo()
	return is_root() and "" or "sudo "
end

M.is_root = is_root

-- ── Discovery ──────────────────────────────────────────────────────────────

local home_cache = nil

--- Is this directory a Tomcat install?
local function looks_like_catalina_home(dir)
	if not exists(dir) then
		return false
	end
	if exists(dir .. "/webapps") and (exists(dir .. "/bin/catalina.sh") or exists(dir .. "/conf")) then
		return true
	end
	-- A packaged Tomcat is root:tomcat 0750, so a user outside the tomcat group
	-- can stat the directory but nothing inside it -- every check above comes
	-- back EACCES. Take the name as proof in that case rather than reporting no
	-- Tomcat at all.
	if uv.fs_scandir(dir) == nil then
		return vim.fs.basename(dir):match("^[Tt]omcat") ~= nil
	end
	return false
end

--- CATALINA_HOME, or nil if no Tomcat install can be found.
---@return string|nil
function M.home()
	if vim.g.tomcat_home then
		return vim.g.tomcat_home
	end
	if home_cache ~= nil then
		return home_cache ~= false and home_cache or nil
	end

	local candidates = {}
	if vim.env.CATALINA_HOME then
		table.insert(candidates, vim.env.CATALINA_HOME)
	end
	-- Newest first, so /opt/tomcat11 beats /opt/tomcat10.
	for _, pattern in ipairs({ "/opt/tomcat*", "/usr/share/tomcat*", "/usr/local/tomcat*", "/srv/tomcat*" }) do
		local matches = vim.split(vim.fn.glob(pattern, true), "\n", { trimempty = true })
		table.sort(matches, function(a, b)
			return a > b
		end)
		vim.list_extend(candidates, matches)
	end

	for _, dir in ipairs(candidates) do
		if looks_like_catalina_home(dir) then
			home_cache = dir
			return dir
		end
	end

	home_cache = false
	return nil
end

--- Can this user read CATALINA_HOME at all?
--- A packaged Tomcat is usually root:tomcat 750, which means every path under
--- it is invisible until you're in the tomcat group -- so deploying, reading
--- logs and opening conf/ all need sudo. See M.permission_hint().
function M.readable()
	local home = M.home()
	return home ~= nil and uv.fs_scandir(home) ~= nil
end

--- The one-liner that makes the above unnecessary.
function M.permission_hint()
	local home = M.home()
	-- Nothing to fix as root: it can already read everything, and adding root
	-- to the tomcat group would be nonsense.
	if not home or is_root() or M.readable() then
		return nil
	end
	local group = "tomcat"
	local stat = uv.fs_stat(home)
	if stat then
		local gname = vim.fn.systemlist({ "stat", "-c", "%G", home })[1]
		if gname and gname ~= "" and gname ~= "UNKNOWN" then
			group = gname
		end
	end
	return ("sudo usermod -aG %s %s   # then log out and back in"):format(group, vim.env.USER or "$USER")
end

local service_cache = nil

--- The systemd unit that runs Tomcat, or nil if it isn't managed by systemd.
---@return string|nil
function M.service()
	if vim.g.tomcat_service then
		return vim.g.tomcat_service
	end
	if service_cache ~= nil then
		return service_cache ~= false and service_cache or nil
	end

	local units = vim.fn.systemlist({ "systemctl", "list-unit-files", "--type=service", "--no-legend", "--no-pager" })
	local found = {}
	for _, line in ipairs(units) do
		local unit = line:match("^(tomcat[%w%-%.]*%.service)")
		if unit then
			table.insert(found, unit)
		end
	end

	if #found == 0 then
		service_cache = false
		return nil
	end

	-- Match the unit to the install we found, so tomcat11.service is picked
	-- over a leftover tomcat10.service.
	local home = M.home()
	if home then
		local suffix = vim.fs.basename(home):match("tomcat(%d*)")
		if suffix and suffix ~= "" then
			for _, unit in ipairs(found) do
				if unit == "tomcat" .. suffix .. ".service" then
					service_cache = unit
					return unit
				end
			end
		end
	end

	table.sort(found, function(a, b)
		return a > b
	end)
	service_cache = found[1]
	return found[1]
end

function M.port()
	return vim.g.tomcat_port or 8080
end

function M.debug_port()
	return vim.g.tomcat_debug_port or 8000
end

local function port_listening(port)
	if vim.fn.executable("ss") == 1 then
		local out = vim.fn.systemlist({ "ss", "-H", "-ltn", "sport", "=", ":" .. port })
		return #out > 0 and out[1] ~= ""
	end
	-- No ss: fall back to an actual connect attempt.
	local ok = false
	local client = uv.new_tcp()
	if client then
		client:connect("127.0.0.1", tonumber(port), function(err)
			ok = err == nil
		end)
		vim.wait(300, function()
			return ok
		end, 20)
		client:close()
	end
	return ok
end

--- Is Tomcat up? Checked by its HTTP port, not by systemd, so a manually
--- started catalina.sh counts too.
function M.is_running()
	return port_listening(M.port())
end

--- Is Tomcat listening for a debugger (JDWP)?
function M.debug_listening()
	return port_listening(M.debug_port())
end

-- ── Running commands ───────────────────────────────────────────────────────

--- Run a shell command in a terminal split, so sudo can prompt for a password.
--- jobstart() rather than :terminal, because :terminal expands cmdline
--- specials (% and #) in the command line and these commands carry real paths.
---@param cmd string
---@param opts? { size?: integer }
local function term(cmd, opts)
	opts = opts or {}
	vim.cmd("botright " .. (opts.size or 15) .. "new")
	local buf = vim.api.nvim_get_current_buf()
	vim.fn.jobstart(cmd, { term = true })
	vim.bo[buf].buflisted = false
	-- q closes the split; the job keeps running until the buffer is wiped.
	vim.keymap.set("n", "q", "<cmd>close<CR>", { buffer = buf, nowait = true, desc = "Close" })
	vim.cmd("startinsert")
	return buf
end

--- systemctl against the Tomcat unit. Read-only verbs skip sudo.
local function systemctl(verb, opts)
	local unit = M.service()
	if not unit then
		vim.notify(
			"No Tomcat systemd unit found. Set vim.g.tomcat_service, or use CATALINA_HOME/bin/catalina.sh directly.",
			vim.log.levels.ERROR
		)
		return
	end
	local needs_root = not vim.tbl_contains({ "status", "is-active", "show", "cat" }, verb)
	local cmd = (needs_root and sudo() or "") .. "systemctl " .. verb .. " " .. unit
	if not needs_root then
		cmd = cmd .. " --no-pager"
	end
	term(cmd, opts)
end

-- ── Deploying ──────────────────────────────────────────────────────────────

--- The project root for build purposes (where pom.xml / build.gradle lives).
local function project_root()
	return vim.fs.root(0, { "pom.xml", "build.gradle", "build.gradle.kts", "settings.gradle", "build.xml", ".git" })
		or vim.fn.getcwd()
end

--- Shell command that builds a WAR in this project.
--- A ./mvnw or ./gradlew wrapper is preferred: it pins the build tool's version
--- and needs nothing installed system-wide.
---@return string|nil cmd, string|nil war_glob, string|nil missing_tool
local function build_command(root)
	local function tool(wrapper, binary)
		if exists(root .. "/" .. wrapper) then
			return "./" .. wrapper, nil
		end
		if vim.fn.executable(binary) == 1 then
			return binary, nil
		end
		return nil, binary
	end

	if exists(root .. "/pom.xml") then
		local mvn, missing = tool("mvnw", "mvn")
		return mvn and (mvn .. " -q package -DskipTests") or nil, root .. "/target/*.war", missing
	end
	if exists(root .. "/build.gradle") or exists(root .. "/build.gradle.kts") then
		local gradle, missing = tool("gradlew", "gradle")
		return gradle and (gradle .. " war -x test") or nil, root .. "/build/libs/*.war", missing
	end
	if exists(root .. "/build.xml") then
		local ant, missing = tool("antw", "ant")
		return ant and "ant dist" or nil, root .. "/dist/*.war", missing
	end
	return nil, nil, nil
end

--- Build the project and copy the resulting WAR into CATALINA_HOME/webapps.
--- Tomcat's autoDeploy picks it up; no restart needed.
function M.deploy()
	local home = M.home()
	if not home then
		vim.notify("CATALINA_HOME not found -- set vim.g.tomcat_home", vim.log.levels.ERROR)
		return
	end

	local root = project_root()
	local build, war_glob, missing = build_command(root)
	if missing then
		vim.notify(
			("%s is not installed, and this project has no wrapper script.\n    " .. sudo() .. "pacman -S %s"):format(
				missing,
				missing == "mvn" and "maven" or missing
			),
			vim.log.levels.ERROR,
			{ title = "Tomcat deploy" }
		)
		return
	end
	if not build then
		vim.notify(
			"No pom.xml, build.gradle or build.xml under " .. root .. " -- nothing to build.",
			vim.log.levels.ERROR
		)
		return
	end

	require("lang.java").ensure_java_home()

	-- One shell line so the terminal shows the build and the copy together, and
	-- the copy is skipped when the build fails.
	local cmd = table.concat({
		"cd " .. vim.fn.shellescape(root),
		build,
		sudo() .. "cp -v " .. war_glob .. " " .. vim.fn.shellescape(home .. "/webapps/"),
		"echo '-- deployed to " .. home .. "/webapps --'",
	}, " && ")

	term(cmd, { size = 18 })
end

--- Remove an app from webapps (both the WAR and the exploded directory).
function M.undeploy(name)
	local home = M.home()
	if not home then
		vim.notify("CATALINA_HOME not found -- set vim.g.tomcat_home", vim.log.levels.ERROR)
		return
	end
	if not name or name == "" then
		vim.notify("Usage: :TomcatUndeploy <app-name>", vim.log.levels.ERROR)
		return
	end
	local base = home .. "/webapps/" .. name
	term((sudo() .. "rm -rfv %s.war %s"):format(vim.fn.shellescape(base), vim.fn.shellescape(base)))
end

--- Apps currently in webapps, for command completion.
function M.deployed()
	local home = M.home()
	if not home then
		return {}
	end
	local names, seen = {}, {}
	-- webapps is often 0750 root:tomcat, so glob() can come back empty; sudo ls
	-- is not an option in a completion function. Best effort.
	for _, path in ipairs(vim.split(vim.fn.glob(home .. "/webapps/*", true), "\n", { trimempty = true })) do
		local name = vim.fs.basename(path):gsub("%.war$", "")
		if not seen[name] then
			seen[name] = true
			table.insert(names, name)
		end
	end
	return names
end

-- ── Commands ───────────────────────────────────────────────────────────────

function M.setup()
	local cmd = vim.api.nvim_create_user_command

	cmd("TomcatStart", function()
		systemctl("start")
	end, { desc = "Tomcat: start the service" })

	cmd("TomcatStop", function()
		systemctl("stop")
	end, { desc = "Tomcat: stop the service" })

	cmd("TomcatRestart", function()
		systemctl("restart")
	end, { desc = "Tomcat: restart the service" })

	cmd("TomcatStatus", function()
		systemctl("status", { size = 20 })
	end, { desc = "Tomcat: systemctl status" })

	cmd("TomcatLog", function()
		local unit = M.service()
		if unit then
			term(sudo() .. "journalctl -u " .. unit .. " -f -n 200", { size = 20 })
		else
			M.logfile()
		end
	end, { desc = "Tomcat: follow the journal" })

	cmd("TomcatLogFile", function()
		M.logfile()
	end, { desc = "Tomcat: tail catalina.out" })

	cmd("TomcatDeploy", function()
		M.deploy()
	end, { desc = "Tomcat: build a WAR and copy it into webapps" })

	cmd("TomcatUndeploy", function(o)
		M.undeploy(o.args)
	end, {
		nargs = "?",
		complete = function()
			return M.deployed()
		end,
		desc = "Tomcat: remove an app from webapps",
	})

	cmd("TomcatOpen", function(o)
		local path = o.args or ""
		if path ~= "" and not path:match("^/") then
			path = "/" .. path
		end
		local url = ("http://localhost:%d%s"):format(M.port(), path)
		local opener = vim.fn.executable("xdg-open") == 1 and "xdg-open" or "open"
		vim.fn.jobstart({ opener, url }, { detach = true })
		vim.notify("Opening " .. url)
	end, { nargs = "?", desc = "Tomcat: open the app in a browser" })

	cmd("TomcatInfo", function()
		M.info()
	end, { desc = "Tomcat: show the resolved paths and state" })

	cmd("TomcatDebugSetup", function()
		M.debug_setup()
	end, { desc = "Tomcat: how to enable remote debugging (JDWP)" })

	cmd("TomcatConf", function(o)
		local home = M.home()
		if not home then
			vim.notify("CATALINA_HOME not found -- set vim.g.tomcat_home", vim.log.levels.ERROR)
			return
		end
		local file = home .. "/conf/" .. (o.args ~= "" and o.args or "server.xml")
		if vim.fn.filereadable(file) == 1 then
			vim.cmd("edit " .. vim.fn.fnameescape(file))
			return
		end
		if is_root() then
			-- Unreadable even as root means it genuinely is not there.
			vim.notify("No such file: " .. file, vim.log.levels.ERROR)
			return
		end
		-- conf/ is root-only on a packaged install. sudoedit copies the file to
		-- a temp path, opens $EDITOR on it, and writes it back as root -- which
		-- means a nested nvim in the terminal split. :TomcatInfo prints the
		-- group-membership fix if you would rather not go through sudo at all.
		term("EDITOR=${EDITOR:-nvim} sudoedit " .. vim.fn.shellescape(file), { size = 30 })
	end, {
		nargs = "?",
		complete = function()
			return {
				"server.xml",
				"web.xml",
				"context.xml",
				"tomcat-users.xml",
				"catalina.properties",
				"logging.properties",
			}
		end,
		desc = "Tomcat: edit a file in conf/ (default server.xml)",
	})
end

function M.logfile()
	local home = M.home()
	if not home then
		vim.notify("CATALINA_HOME not found -- set vim.g.tomcat_home", vim.log.levels.ERROR)
		return
	end
	term(sudo() .. "tail -f -n 200 " .. vim.fn.shellescape(home .. "/logs/catalina.out"), { size = 20 })
end

function M.info()
	local lines = {
		"CATALINA_HOME   " .. (M.home() or "not found"),
		"readable        " .. (M.readable() and "yes" or "no (root-owned; sudo is used)"),
		"systemd unit    " .. (M.service() or "none"),
		"JAVA_HOME       " .. (vim.env.JAVA_HOME or "unset"),
		("HTTP :%d        %s"):format(M.port(), M.is_running() and "listening" or "down"),
		("JDWP :%d        %s"):format(
			M.debug_port(),
			M.debug_listening() and "listening" or "closed (:TomcatDebugSetup)"
		),
	}
	local hint = M.permission_hint()
	if hint then
		table.insert(lines, "")
		table.insert(lines, "To drop the sudo prompts:")
		table.insert(lines, "  " .. hint)
	end
	vim.notify(table.concat(lines, "\n"), vim.log.levels.INFO, { title = "Tomcat" })
end

--- Print the exact systemd drop-in needed to make Tomcat accept a debugger.
--- There is no way to do this from the editor: it changes how the service is
--- launched, so it has to be written once by hand.
function M.debug_setup()
	local unit = M.service() or "tomcat.service"
	local port = M.debug_port()
	local lines = {
		"Remote debugging a service-managed Tomcat",
		"",
		"Tomcat only listens for a debugger if the JVM is started with the JDWP",
		"agent. Add it once as a systemd drop-in:",
		"",
		"  " .. sudo() .. "systemctl edit " .. unit,
		"",
		"and put this in the editor that opens:",
		"",
		"  [Service]",
		'  Environment="CATALINA_OPTS=-agentlib:jdwp=transport=dt_socket,address=127.0.0.1:'
			.. port
			.. ',server=y,suspend=n"',
		"",
		"then:",
		"",
		"  " .. sudo() .. "systemctl daemon-reload && " .. sudo() .. "systemctl restart " .. unit,
		"",
		"Bind to 127.0.0.1, never *: an open JDWP port is remote code execution.",
		"",
		"Once it's up, <leader>bc (or F5) in a Java buffer and pick",
		'"Attach to Tomcat (JDWP :' .. port .. ')". Breakpoints in servlet and',
		"JSP-backing code will then hit on the next request.",
		"",
		"Running Tomcat by hand instead? Use:",
		"",
		"  CATALINA_HOME/bin/catalina.sh jpda start      # JDWP on 8000",
		"",
		"press q to close",
	}

	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].modifiable = false
	vim.bo[buf].filetype = "markdown"
	local width = 0
	for _, l in ipairs(lines) do
		width = math.max(width, #l)
	end
	width = math.min(width + 4, vim.o.columns - 4)
	vim.api.nvim_open_win(buf, true, {
		relative = "editor",
		width = width,
		height = math.min(#lines + 1, vim.o.lines - 6),
		row = 2,
		col = math.floor((vim.o.columns - width) / 2),
		style = "minimal",
		border = "rounded",
		title = " :TomcatDebugSetup ",
	})
	vim.keymap.set("n", "q", "<cmd>close<CR>", { buffer = buf, nowait = true })
	vim.keymap.set("n", "<Esc>", "<cmd>close<CR>", { buffer = buf, nowait = true })
end

return M
