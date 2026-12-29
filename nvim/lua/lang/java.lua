-- lua/lang/java.lua
-- Java language support: eclipse.jdt.ls (jdtls) via nvim-jdtls.
--
-- jdtls can't be driven by vim.lsp.enable() like the other servers: it needs a
-- per-project data directory, a non-standard launcher, and extra client
-- capabilities before it will hand out code actions, tests or debug configs.
-- nvim-jdtls does all of that, so lua/lang/lsp.lua keeps `jdtls` out of
-- mason-lspconfig's automatic_enable (same deal as rust_analyzer).
--
-- Everything here is driven off Mason's install tree:
--   mason/bin/jdtls                                   launcher (python wrapper)
--   mason/packages/jdtls/lombok.jar                   -javaagent for Lombok
--   mason/packages/java-debug-adapter/extension/...   DAP bundle
--   mason/packages/java-test/extension/...            JUnit/TestNG bundles

local M = {}

local uv = vim.uv or vim.loop

local function mason(...)
	return table.concat({ vim.fn.stdpath("data"), "mason", ... }, "/")
end

local function exists(path)
	return path ~= nil and path ~= "" and uv.fs_stat(path) ~= nil
end

local function glob(pattern)
	return vim.split(vim.fn.glob(pattern, true), "\n", { trimempty = true })
end

-- Markers that define "the project".
local build_markers = {
	"pom.xml",
	"settings.gradle",
	"settings.gradle.kts",
	"build.gradle",
	"build.gradle.kts",
}

-- Tried in order if there's no build file at all: an imported Eclipse project,
-- then a wrapper script, then the repo.
local fallback_markers = { { ".classpath", ".project" }, { "mvnw", "gradlew" }, ".git" }

--- The directory jdtls should treat as the project root.
---
--- vim.fs.root() stops at the *nearest* ancestor holding a marker, which for a
--- multi-module build is the module -- and a module imported on its own can't
--- see its siblings or the dependencyManagement in the parent pom. So after
--- finding the nearest build file we keep climbing while each parent is also
--- part of the same build, stopping at the repository root.
---@param bufnr? integer
---@return string|nil
function M.root_dir(bufnr)
	bufnr = bufnr or 0

	local function has_marker(dir)
		for _, marker in ipairs(build_markers) do
			if exists(dir .. "/" .. marker) then
				return true
			end
		end
		return false
	end

	local dir = vim.fs.root(bufnr, build_markers)
	if dir then
		while not exists(dir .. "/.git") do
			local parent = vim.fs.dirname(dir)
			if not parent or parent == dir or parent == vim.env.HOME or not has_marker(parent) then
				break
			end
			dir = parent
		end
		return dir
	end

	return vim.fs.root(bufnr, fallback_markers)
end

-- ── JDK discovery ──────────────────────────────────────────────────────────
-- jdtls itself runs on whatever `java` is on PATH (it needs 21+), but a project
-- can target an older release. `java.configuration.runtimes` is how you tell
-- jdtls where those JDKs live; without it, anything not matching the running
-- JVM gets flagged as an unresolved execution environment.

local jvm_dirs = {
	"/usr/lib/jvm",
	"/usr/lib64/jvm",
	"/usr/java",
	(vim.env.HOME or "") .. "/.sdkman/candidates/java",
	(vim.env.HOME or "") .. "/.jdks",
}

-- "java-27-openjdk" -> 27, "jdk-17.0.9" -> 17, "java-1.8.0-openjdk" -> 8
local function major_version(dirname)
	local a, b = dirname:match("(%d+)%.(%d+)")
	if a == "1" and b then
		return tonumber(b)
	end
	local n = dirname:match("(%d+)")
	return n and tonumber(n) or nil
end

--- Every JDK (not JRE) on this machine, as jdtls execution environments.
---@return table[] runtimes
function M.runtimes()
	local found, by_major = {}, {}

	for _, dir in ipairs(jvm_dirs) do
		if exists(dir) then
			for name, kind in vim.fs.dir(dir) do
				local path = dir .. "/" .. name
				-- Skip the distro's "default" / "default-runtime" symlinks: they
				-- point at a JDK we already list, and a duplicate path makes
				-- jdtls drop the whole runtimes list.
				local real = uv.fs_realpath(path) or path
				if (kind == "directory" or kind == "link") and exists(real .. "/bin/javac") then
					local major = major_version(name) or major_version(vim.fs.basename(real))
					if major and not found[real] then
						found[real] = true
						-- Prefer the longest (most explicit) name per version.
						local prev = by_major[major]
						if not prev or #real > #prev then
							by_major[major] = real
						end
					end
				end
			end
		end
	end

	-- JAVA_HOME wins if it's a JDK we somehow missed.
	local java_home = M.java_home()
	if java_home then
		local real = uv.fs_realpath(java_home) or java_home
		local major = major_version(vim.fs.basename(real))
		if major then
			by_major[major] = by_major[major] or real
		end
	end

	local majors = vim.tbl_keys(by_major)
	table.sort(majors)

	local runtimes = {}
	for _, major in ipairs(majors) do
		table.insert(runtimes, {
			-- Eclipse spells Java 8 "JavaSE-1.8" and everything after it "JavaSE-NN".
			name = major <= 8 and ("JavaSE-1." .. major) or ("JavaSE-" .. major),
			path = by_major[major],
		})
	end
	-- Newest JDK is the default for projects that don't pin a release.
	if #runtimes > 0 then
		runtimes[#runtimes].default = true
	end
	return runtimes
end

--- $JAVA_HOME, but only if it actually points at a JDK.
---
--- The empty-string case matters: Arch leaves JAVA_HOME unset, and
--- ("" .. "/bin/javac") is "/bin/javac", which exists on any machine with a
--- JDK installed -- so a naive check reports success and then hands back nil.
---@return string|nil
function M.java_home()
	local home = vim.env.JAVA_HOME
	if home and home ~= "" and exists(home .. "/bin/javac") then
		return home
	end
	return nil
end

--- Point JAVA_HOME at a JDK for child processes (mvn, gradle, :TomcatDeploy).
--- Arch leaves it unset, which Maven and Gradle both dislike.
function M.ensure_java_home()
	local home = M.java_home()
	if home then
		return home
	end
	local runtimes = M.runtimes()
	if #runtimes > 0 then
		vim.env.JAVA_HOME = runtimes[#runtimes].path
		return vim.env.JAVA_HOME
	end
	return nil
end

-- ── DAP / test bundles ─────────────────────────────────────────────────────

--- java-debug-adapter + java-test jars, passed to jdtls as OSGi bundles.
---@return string[]
function M.bundles()
	local bundles = {}

	-- Debugger. Mason symlinks a version-less name into share/, but fall back
	-- to the versioned jar in the package tree if that's missing.
	local debug_jar = mason("share", "java-debug-adapter", "com.microsoft.java.debug.plugin.jar")
	if exists(debug_jar) then
		table.insert(bundles, debug_jar)
	else
		vim.list_extend(
			bundles,
			glob(
				mason("packages", "java-debug-adapter", "extension", "server", "com.microsoft.java.debug.plugin-*.jar")
			)
		)
	end

	-- Test runner. Every jar in extension/server is a bundle except the
	-- standalone runner (a shaded fat jar jdtls launches as a process, which
	-- blows up OSGi resolution if you register it) and jacoco's agents.
	for _, jar in ipairs(glob(mason("packages", "java-test", "extension", "server", "*.jar"))) do
		local name = vim.fs.basename(jar)
		if
			not name:match("^com%.microsoft%.java%.test%.runner%-jar%-with%-dependencies") and not name:match("^jacoco")
		then
			table.insert(bundles, jar)
		end
	end

	return bundles
end

-- ── jdtls config ───────────────────────────────────────────────────────────

function M.config(root_dir)
	local launcher = mason("bin", "jdtls")

	-- One workspace per project. jdtls stores the resolved classpath and index
	-- here; sharing one across projects corrupts both.
	local workspace = vim.fn.stdpath("cache")
		.. "/jdtls/"
		.. (vim.fs.basename(root_dir) or "default")
		.. "-"
		.. vim.fn.sha256(root_dir):sub(1, 8)

	local cmd = { launcher }

	-- Lombok's annotation processor has to be woven in at JVM start, before
	-- jdtls compiles anything, or every @Getter/@Builder field reads as missing.
	local lombok = mason("packages", "jdtls", "lombok.jar")
	if vim.g.jdtls_lombok ~= false and exists(lombok) then
		table.insert(cmd, "--jvm-arg=-javaagent:" .. lombok)
	end

	-- jdtls's own tuning recommendation; the launcher sets no heap limits, and
	-- the default is small for a servlet project with its dependency tree.
	vim.list_extend(cmd, {
		"--jvm-arg=-XX:+UseParallelGC",
		"--jvm-arg=-XX:GCTimeRatio=4",
		"--jvm-arg=-XX:AdaptiveSizePolicyWeight=90",
		"--jvm-arg=-Xms128m",
		"--jvm-arg=-Xmx" .. (vim.g.jdtls_max_heap or "2G"),
	})

	vim.list_extend(cmd, { "-data", workspace })

	local ok_cmp, cmp_lsp = pcall(require, "cmp_nvim_lsp")
	local capabilities = vim.lsp.protocol.make_client_capabilities()
	if ok_cmp then
		capabilities = vim.tbl_deep_extend("force", capabilities, cmp_lsp.default_capabilities())
	end
	-- nvim-ufo asks the server for fold ranges (see lua/lang/lsp.lua).
	capabilities.textDocument.foldingRange = { dynamicRegistration = false, lineFoldingOnly = true }

	return {
		cmd = cmd,
		root_dir = root_dir,
		capabilities = capabilities,
		init_options = {
			bundles = M.bundles(),
			-- Without these, "Organize imports", the test lenses and the
			-- resolve-main-class request all silently do nothing.
			extendedClientCapabilities = vim.tbl_deep_extend("force", require("jdtls").extendedClientCapabilities, {
				resolveAdditionalTextEditsSupport = true,
				progressReportProvider = true,
				classFileContentsSupport = true,
				generateToStringPromptSupport = true,
				hashCodeEqualsPromptSupport = true,
				advancedExtractRefactoringSupport = true,
				advancedOrganizeImportsSupport = true,
				generateConstructorsPromptSupport = true,
				generateDelegateMethodsPromptSupport = true,
				moveRefactoringSupport = true,
				overrideMethodsPromptSupport = true,
			}),
		},
		settings = {
			java = {
				signatureHelp = { enabled = true, description = { enabled = true } },
				-- Decompile library classes you jump into instead of showing an
				-- empty buffer -- the usual case when stepping through
				-- jakarta.servlet or a Tomcat internal.
				contentProvider = { preferred = "fernflower" },
				eclipse = { downloadSources = true },
				maven = { downloadSources = true, updateSnapshots = false },
				implementationsCodeLens = { enabled = true },
				referencesCodeLens = { enabled = true },
				references = { includeDecompiledSources = true },
				inlayHints = { parameterNames = { enabled = "all" } },

				configuration = {
					-- "interactive": jdtls asks before re-resolving the classpath
					-- after a pom.xml/build.gradle edit, rather than stalling the
					-- editor on every keystroke. <leader>ju forces it.
					updateBuildConfiguration = "interactive",
					runtimes = M.runtimes(),
				},

				completion = {
					-- jakarta first: Tomcat 10+ dropped the javax.* namespace, and
					-- importing javax.servlet in a Tomcat 11 app compiles but 404s
					-- at runtime, which is a miserable bug to chase.
					importOrder = { "java", "jakarta", "javax", "com", "org", "" },
					favoriteStaticMembers = {
						"org.junit.jupiter.api.Assertions.*",
						"org.junit.jupiter.api.Assumptions.*",
						"org.junit.Assert.*",
						"org.mockito.Mockito.*",
						"org.mockito.ArgumentMatchers.*",
						"org.hamcrest.MatcherAssert.assertThat",
						"org.hamcrest.Matchers.*",
						"java.util.Objects.requireNonNull",
						"java.util.Objects.requireNonNullElse",
					},
					filteredTypes = {
						"com.sun.*",
						"io.micrometer.shaded.*",
						"java.awt.*",
						"jdk.*",
						"sun.*",
					},
				},

				sources = {
					-- Never collapse imports into `import java.util.*` -- servlet
					-- code reads far better with the explicit list.
					organizeImports = { starThreshold = 9999, staticStarThreshold = 9999 },
				},

				codeGeneration = {
					generateComments = false,
					useBlocks = true,
					hashCodeEquals = { useJava7Objects = true },
					toString = {
						template = "${object.className}{${member.name()}=${member.value}, ${otherMembers}}",
					},
				},

				-- The Eclipse formatter. conform has no explicit java formatter,
				-- so <leader>f falls through to this (see lua/plugins/format.lua);
				-- it honours the buffer's shiftwidth/expandtab.
				format = { enabled = true },

				-- Imports are organized on demand (<leader>jo), not on save --
				-- matching the rest of this config, where nothing reformats
				-- behind your back.
				saveActions = { organizeImports = false },
			},
		},

		on_attach = function(client, bufnr)
			local jdtls = require("jdtls")

			-- Debugging. setup_dap registers the `java` adapter; the main-class
			-- lookup is a server request, so it only resolves once the project
			-- has been built at least once.
			if #M.bundles() > 0 then
				pcall(jdtls.setup_dap, { hotcodereplace = "auto", config_overrides = {} })
				pcall(function()
					require("jdtls.dap").setup_dap_main_class_configs()
				end)
			end
			-- Re-add the Tomcat attach configs: the main-class lookup above
			-- rewrites dap.configurations.java.
			pcall(function()
				require("lang.dap").ensure_java_configs()
			end)

			-- The implementation/reference lenses enabled in settings.java.
			-- codelens.enable() owns the refresh cycle itself in 0.12;
			-- codelens.refresh() is deprecated and needed its own autocmd.
			if client:supports_method("textDocument/codeLens") then
				vim.lsp.codelens.enable(true, { bufnr = bufnr })
			end

			require("config.keymaps").java_keymaps(bufnr)
		end,
	}
end

--- Start (or attach to) jdtls for the current buffer.
function M.start()
	if vim.bo.filetype ~= "java" then
		return
	end

	local ok, jdtls = pcall(require, "jdtls")
	if not ok then
		return
	end

	if not exists(mason("bin", "jdtls")) then
		vim.notify("jdtls is not installed yet -- run :Mason or :MasonInstall jdtls", vim.log.levels.WARN)
		return
	end

	M.ensure_java_home()

	-- Single-file mode when there's no project: jdtls still gives syntax-level
	-- diagnostics and completion against the JDK, just no project classpath.
	local root_dir = M.root_dir(0) or vim.fn.expand("%:p:h")

	jdtls.start_or_attach(M.config(root_dir))
end

-- ── :JavaHealth ────────────────────────────────────────────────────────────

local function check(label, ok, detail)
	local icon = ok and "OK  " or "--  "
	return string.format("%s%-22s %s", icon, label, detail or "")
end

--- Report whether everything Java/Tomcat work needs is actually present.
function M.health()
	local lines = { "Java / Tomcat toolchain", "" }

	local java = vim.fn.exepath("java")
	-- `java -version` writes to stderr (which systemlist() drops); the
	-- double-dash form has gone to stdout since Java 9.
	local version = java ~= "" and (vim.fn.systemlist({ "java", "--version" })[1] or "?") or "not found"
	table.insert(lines, check("java", java ~= "", version))
	table.insert(lines, check("javac", vim.fn.executable("javac") == 1, vim.fn.exepath("javac")))
	table.insert(lines, check("JAVA_HOME", (vim.env.JAVA_HOME or "") ~= "", vim.env.JAVA_HOME or "unset"))

	local runtimes = M.runtimes()
	local names = {}
	for _, rt in ipairs(runtimes) do
		table.insert(names, rt.name .. (rt.default and "*" or ""))
	end
	table.insert(lines, check("JDKs for jdtls", #runtimes > 0, table.concat(names, ", ")))

	table.insert(lines, "")
	table.insert(lines, check("jdtls", exists(mason("bin", "jdtls")), mason("bin", "jdtls")))
	table.insert(lines, check("lemminx (XML)", exists(mason("bin", "lemminx")), "pom.xml / web.xml completion"))
	local bundles = M.bundles()
	table.insert(lines, check("debug + test bundles", #bundles > 0, #bundles .. " jar(s)"))
	table.insert(
		lines,
		check(
			"lombok agent",
			exists(mason("packages", "jdtls", "lombok.jar")),
			"set vim.g.jdtls_lombok = false to skip"
		)
	)

	table.insert(lines, "")
	for _, tool in ipairs({ "mvn", "gradle", "ant" }) do
		table.insert(lines, check(tool, vim.fn.executable(tool) == 1, vim.fn.exepath(tool)))
	end
	table.insert(lines, "")

	local tomcat = require("lang.tomcat")
	table.insert(lines, check("running as", true, tomcat.is_root() and "root" or (vim.env.USER or "?")))
	table.insert(lines, check("CATALINA_HOME", tomcat.home() ~= nil, tomcat.home() or "not found"))
	table.insert(
		lines,
		check("  readable", tomcat.readable(), tomcat.readable() and "" or "root-owned -- sudo needed to deploy/log")
	)
	table.insert(lines, check("tomcat service", tomcat.service() ~= nil, tomcat.service() or "no systemd unit"))
	table.insert(lines, check("tomcat running", tomcat.is_running(), tomcat.is_running() and "" or ":TomcatStart"))
	table.insert(lines, check("JDWP :" .. tomcat.debug_port(), tomcat.debug_listening(), "see :TomcatDebugSetup"))

	local hint = tomcat.permission_hint()
	if hint then
		table.insert(lines, "")
		table.insert(lines, "! CATALINA_HOME is not readable by this user, so :TomcatDeploy,")
		table.insert(lines, "  :TomcatLogFile and :TomcatConf all go through sudo. To stop that:")
		table.insert(lines, "      " .. hint)
	end

	if vim.fn.executable("mvn") == 0 and vim.fn.executable("gradle") == 0 then
		local sudo = tomcat.is_root() and "" or "sudo "
		table.insert(lines, "")
		table.insert(lines, "! No Maven or Gradle on PATH.")
		table.insert(lines, "  jdtls does not need them -- it embeds m2e and the Gradle")
		table.insert(lines, "  tooling API, so completion for jakarta.servlet.* resolves")
		table.insert(lines, "  from pom.xml either way. But :TomcatDeploy builds the WAR")
		table.insert(lines, "  with the real thing, so install one to deploy:")
		table.insert(lines, "      " .. sudo .. "pacman -S maven        # or: gradle")
		table.insert(lines, "  (a project with ./mvnw or ./gradlew needs neither)")
	end

	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].modifiable = false
	vim.bo[buf].filetype = "javahealth"
	local width = 0
	for _, l in ipairs(lines) do
		width = math.max(width, #l)
	end
	vim.api.nvim_open_win(buf, true, {
		relative = "editor",
		width = math.min(width + 4, vim.o.columns - 4),
		height = math.min(#lines + 1, vim.o.lines - 6),
		row = 2,
		col = math.floor((vim.o.columns - math.min(width + 4, vim.o.columns - 4)) / 2),
		style = "minimal",
		border = "rounded",
		title = " :JavaHealth ",
	})
	vim.keymap.set("n", "q", "<cmd>close<CR>", { buffer = buf, nowait = true })
	vim.keymap.set("n", "<Esc>", "<cmd>close<CR>", { buffer = buf, nowait = true })
end

function M.setup()
	M.ensure_java_home()
	vim.api.nvim_create_user_command("JavaHealth", function()
		M.health()
	end, { desc = "Report the state of the Java/Tomcat toolchain" })
end

return M
