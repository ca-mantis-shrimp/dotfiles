vim.pack.add({ "https://github.com/echasnovski/mini.nvim" })

require("mini.ai").setup({ n_lines = 500 })
require("mini.surround").setup()
-- The default statusline, plus what the model has ready or is working on (plugins/ask).
require("mini.statusline").setup({
  content = {
    active = function()
      local line, ask = MiniStatusline, package.loaded["plugins.ask"]
      local mode, mode_hl = line.section_mode({ trunc_width = 120 })
      return line.combine_groups({
        { hl = mode_hl, strings = { mode } },
        {
          hl = "MiniStatuslineDevinfo",
          strings = {
            line.section_git({ trunc_width = 40 }),
            line.section_diff({ trunc_width = 75 }),
            line.section_diagnostics({ trunc_width = 75 }),
            line.section_lsp({ trunc_width = 75 }),
          },
        },
        "%<",
        { hl = "MiniStatuslineFilename", strings = { line.section_filename({ trunc_width = 140 }) } },
        "%=",
        { hl = "MiniStatuslineFilename", strings = { ask and ask.status and ask.status() or "" } },
        { hl = "MiniStatuslineFileinfo", strings = { line.section_fileinfo({ trunc_width = 120 }) } },
        {
          hl = mode_hl,
          strings = { line.section_searchcount({ trunc_width = 75 }), line.section_location({ trunc_width = 75 }) },
        },
      })
    end,
  },
})
require("mini.tabline").setup()
