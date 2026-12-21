-- Rex's configuration (https://www.superlogical.com/rex/docs/customize/config.md).

-- Resume each project's nvim with its session after Rex restarts; nvim's config.workspace reports the command.
-- -S runs the file as a script, so only session files in nvim's own state directory are trusted.
rex.set("resume.trust.nvim", {
  command = { "nvim", "-S", rex.match.under("~/.local/state/nvim/sessions") },
})
