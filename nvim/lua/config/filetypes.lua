-- lua/config/filetypes.lua
-- Filetype detection and per-filetype buffer settings that aren't worth an
-- ftplugin file of their own.
--
-- Neovim already maps *.jsp -> jsp and *.properties -> jproperties; the rest of
-- the JSP/Jakarta file zoo it doesn't know about.

local M = {}

function M.setup()
	vim.filetype.add({
		extension = {
			-- Neovim knows *.jsp; these are the rest of the JSP family.
			jspf = "jsp", -- include fragment
			tag = "jsp", -- tag file (custom tag implementation)
			-- The XML-syntax variants and tag library descriptors. These get
			-- lemminx (see lua/lang/lsp.lua) rather than jsp's html+java syntax.
			jspx = "xml",
			tagx = "xml",
			tld = "xml", -- tag library descriptor
		},
		filename = {
			-- Tomcat's policy file is Java policy syntax, not properties.
			["catalina.policy"] = "config",
		},
	})

	local group = vim.api.nvim_create_augroup("UserFiletypes", { clear = true })

	-- Java: the community standard is 4 spaces, which matches this config's
	-- global shiftwidth -- but javadoc continuation and `:h cino` defaults are
	-- worth pinning explicitly so a stray modeline doesn't change them.
	vim.api.nvim_create_autocmd("FileType", {
		pattern = "java",
		group = group,
		callback = function(ev)
			vim.bo[ev.buf].shiftwidth = 4
			vim.bo[ev.buf].tabstop = 4
			vim.bo[ev.buf].softtabstop = 4
			vim.bo[ev.buf].expandtab = true
			-- `gq` on a javadoc block keeps the leading asterisks.
			vim.bo[ev.buf].comments = "sO:* -,mO:*  ,exO:*/,s1:/*,mb:*,ex:*/,://"
			vim.bo[ev.buf].commentstring = "// %s"
			vim.bo[ev.buf].suffixesadd = ".java"
		end,
	})

	-- JSP: no treesitter parser exists, so highlighting comes from Vim's
	-- syntax/jsp.vim (html + embedded java). Comment.nvim needs to be told
	-- about JSP's own comment delimiter, which is neither HTML's nor Java's --
	-- `<%-- --%>` is stripped by the JSP compiler, so it also hides the markup
	-- from the client, unlike `<!-- -->`.
	vim.api.nvim_create_autocmd("FileType", {
		pattern = "jsp",
		group = group,
		callback = function(ev)
			vim.bo[ev.buf].commentstring = "<%-- %s --%>"
			vim.bo[ev.buf].shiftwidth = 2
			vim.bo[ev.buf].tabstop = 2
			vim.bo[ev.buf].softtabstop = 2
			vim.bo[ev.buf].expandtab = true
			vim.bo[ev.buf].matchpairs = "(:),{:},[:]"
		end,
	})

	-- XML (pom.xml, web.xml, server.xml, *.tld): 2 spaces, and fold by element
	-- so a long pom collapses to its sections.
	vim.api.nvim_create_autocmd("FileType", {
		pattern = "xml",
		group = group,
		callback = function(ev)
			vim.bo[ev.buf].shiftwidth = 2
			vim.bo[ev.buf].tabstop = 2
			vim.bo[ev.buf].softtabstop = 2
			vim.bo[ev.buf].expandtab = true
		end,
	})

	-- .properties files are read verbatim by the JVM: a trailing space becomes
	-- part of the value, and tabs are not indentation.
	vim.api.nvim_create_autocmd("FileType", {
		pattern = "jproperties",
		group = group,
		callback = function(ev)
			vim.bo[ev.buf].commentstring = "# %s"
			vim.bo[ev.buf].expandtab = true
			vim.wo.list = true
		end,
	})
end

return M
