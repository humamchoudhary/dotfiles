-- lua/plugins/java.lua
-- Java / Jakarta EE / Tomcat. Settings live in lua/lang/java.lua.

return {
	{
		"mfussenegger/nvim-jdtls",
		ft = { "java" },
		dependencies = {
			"mfussenegger/nvim-dap", -- jdtls.setup_dap registers the `java` adapter
			"mason-org/mason.nvim", -- jdtls + the debug/test bundles come from Mason
		},
		config = function()
			local java = require("lang.java")

			vim.api.nvim_create_autocmd("FileType", {
				pattern = "java",
				group = vim.api.nvim_create_augroup("JdtlsStart", { clear = true }),
				callback = function()
					java.start()
				end,
			})

			-- lazy.nvim loaded this plugin *because* a java buffer appeared, so
			-- that buffer's FileType event has already fired and the autocmd
			-- above missed it. Catch up on anything already open.
			for _, buf in ipairs(vim.api.nvim_list_bufs()) do
				if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].filetype == "java" then
					vim.api.nvim_buf_call(buf, java.start)
				end
			end
		end,
	},
}
