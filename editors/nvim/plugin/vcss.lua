if vim.g.loaded_vcss then
  return
end
vim.g.loaded_vcss = 1

local function root_dir()
  local markers = { ".git", "v.mod", "SPEC.md" }
  local found = vim.fs.find(markers, { upward = true })[1]
  return found and vim.fs.dirname(found) or vim.fn.getcwd()
end

vim.api.nvim_create_autocmd("FileType", {
  pattern = "vcss",
  callback = function()
    vim.lsp.start({
      name = "vcss-lsp",
      cmd = { "vcss-lsp" },
      root_dir = root_dir(),
    })
  end,
})
