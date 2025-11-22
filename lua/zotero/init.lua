local finders = require 'telescope.finders'
local pickers = require 'telescope.pickers'
local entry_display = require 'telescope.pickers.entry_display'
local previewers = require 'telescope.previewers'
local conf = require('telescope.config').values
local action_state = require 'telescope.actions.state'
local actions = require 'telescope.actions'

local bib = require 'zotero.bib'
-- local database = require 'zotero.database'

local conform = require 'conform'

local M = {}

---@class Zotero.Configuration
---@field library string File path to Zotero library as CSL JSON
---@field zotero_db_path string File path to Zotero SQLite database
---@field better_bibtex_db_path string File path to BetterBibTeX SQLite database
---@field zotero_storage_path string File path to Zotero's Storage directory
---@field pdf_opener string|nil Program to use for opening PDFs
---@field picker Zotero.Picker.Configuration Configuration for the picker
---@field ft Zotero.FileType[] Table with filetype configuration
---@field collection string? Table with filetype configuration
---@field library_type string?

---@class Zotero.Picker.Configuration
---@field with_icons boolean Whether the picker uses NerdFont icons
---@field hlgroups Zotero.Picker.Highlights Highlight groups for picker elements
---
---@class Zotero.Picker.Highlights
---@field icons string Higlight groups used for icons
---@field author_year string Higlight groups used for author and publishing year
---@field title string Higlight groups used for title

---@class Zotero.FileType
---@field insert_key_formatted function Function that formats the entry to insert
---@field locate_bib string|function File path or function that locates reference bib file

---@type Zotero.Configuration
local default_opts = {
  library = '~/Zotero/library.json',
  zotero_db_path = '~/Zotero/zotero.sqlite',
  better_bibtex_db_path = '~/Zotero/better-bibtex.sqlite',
  zotero_storage_path = '~/Zotero/storage',
  pdf_opener = nil,
  collection = nil,
  library_type = nil,
  picker = {
    with_icons = true,
    hlgroups = {
      icons = 'SpecialChar',
      author_year = 'Comment',
      title = 'Title',
    },
  },
  ft = {
    quarto = {
      insert_key_formatter = function(citekey)
        return '@' .. citekey
      end,
      locate_bib = bib.locate_quarto_bib,
    },
    tex = {
      insert_key_formatter = function(citekey)
        return '\\cite{' .. citekey .. '}'
      end,
      locate_bib = bib.locate_tex_bib,
    },
    plaintex = {
      insert_key_formatter = function(citekey)
        return '\\cite{' .. citekey .. '}'
      end,
      locate_bib = bib.locate_tex_bib,
    },
    asciidoc = {
      insert_key_formatter = function(citekey)
        return 'cite:[' .. citekey .. ']'
      end,
      locate_bib = bib.locate_asciidoc_bib,
    },
    typst = {
      insert_key_formatter = function(citekey)
        return '@' .. citekey
      end,
      locate_bib = bib.locate_typst_bib,
    },
    org = {
      insert_key_formatter = function(citekey)
        return '[cite:@' .. citekey .. ']'
      end,
      locate_bib = bib.locate_org_bib,
    },
    default = {
      insert_key_formatter = function(citekey)
        return '@' .. citekey
      end,
      locate_bib = bib.locate_quarto_bib,
    },
  },
}

M.config = default_opts

---@param opts Zotero.Configuration User configuration
M.setup = function(opts)
  M.config = vim.tbl_deep_extend('force', default_opts, opts or {})
end

---Gets available attachments for Zotero biliography item
---@param item table Zotero bilbiography item
local function get_attachment_options(item)
  local options = {}
  -- Add option to open PDF...
  if item.attachment and item.attachment.path then
    table.insert(options, {
      type = 'pdf',
      path = item.attachment.path,
      link_mode = item.attachment.link_mode,
    })
  end
  -- DOI...
  if item.DOI then
    table.insert(options, { type = 'doi', url = 'https://doi.org/' .. item.DOI })
  end
  -- and option to open entry in Zotero.
  table.insert(options, { type = 'zotero', key = item.key })
  return options
end

---Opens URL of Zotero item
---@param url string The URL to open
---@param filetype string|nil Filetype of URL to open (defaults to system's opener program)
local function open_url(url, filetype)
  local open_cmd
  if filetype == 'pdf' and M.config.pdf_opener then
    -- Use the custom PDF opener if specified
    vim.notify(
      '[zotero] Opening PDF with: ' .. M.config.pdf_opener .. ' ' .. vim.fn.shellescape(url),
      vim.log.levels.INFO
    )
    vim.fn.jobstart({ M.config.pdf_opener, url }, { detach = true })
  elseif vim.fn.has 'win32' == 1 then
    open_cmd = 'start'
  elseif vim.fn.has 'macunix' == 1 then
    open_cmd = 'open'
  else -- Assume Unix
    open_cmd = 'xdg-open'
  end
  vim.notify('[zotero] Opening URL with: ' .. open_cmd .. ' ' .. vim.fn.shellescape(url), vim.log.levels.INFO)
  vim.fn.jobstart({ open_cmd, url }, { detach = true })
end

---Opens item in Zotero
---@param item_key table The key of the Zotero bibliography item to open
local function open_in_zotero(item_key)
  local zotero_url = 'zotero://select/library/items/' .. item_key
  open_url(zotero_url)
end

---Opens attachments for a Zotero bibliography item
---@param item table The Zotero bibliography item containing attachment information
local function open_attachment(item)
  local options = get_attachment_options(item)

  local function execute_option(choice)
    if choice.type == 'pdf' then
      local file_path = choice.path
      if choice.link_mode == 1 then -- 1 typically means stored file
        local zotero_storage = vim.fn.expand(M.config.zotero_storage_path)
        -- Remove the ':storage' prefix from the path
        file_path = file_path:gsub('^storage:', '')
        -- Use a wildcard to search for the PDF file in subdirectories
        local search_path = zotero_storage .. '/*/' .. file_path
        local matches = vim.fn.glob(search_path, true, true) -- Returns a list of matching files
        if #matches > 0 then
          file_path = matches[1] -- Use the first match
        else
          vim.notify('[zotero] File not found: ' .. search_path, vim.log.levels.ERROR)
          return
        end
      end
      -- Debug: Print the full path
      vim.notify('[zotero] Attempting to open PDF: ' .. file_path, vim.log.levels.INFO)
      if file_path ~= 0 then
        open_url(file_path, 'pdf')
      else
        vim.notify('[zotero] File not found: ' .. file_path, vim.log.levels.ERROR)
      end
    elseif choice.type == 'doi' then
      vim.ui.open(choice.url)
    elseif choice.type == 'zotero' then
      open_in_zotero(choice.key)
    end
  end

  if #options == 1 then
    -- If there's only one option, execute it immediately
    execute_option(options[1])
  elseif #options > 1 then
    -- If there are multiple options, use ui.select

    vim.ui.select(options, {
      prompt = 'Choose action:',
      format_item = function(option)
        if option.type == 'pdf' then
          return 'Open PDF'
        elseif option.type == 'doi' then
          return 'Open DOI link'
        elseif option.type == 'zotero' then
          return 'Open in Zotero'
        end
      end,
    }, execute_option)
  else
    -- If there are no options, notify the user
    vim.notify('[zotero] No attachments or links available for this item', vim.log.levels.INFO)
  end
end

---Gets items from database
---@return table items Zotero bilbiography item
local get_items = function(library)
  library = vim.fs.abspath(library)
  local file = io.open(library, 'r')
  if file then
    local lib_content = file:read '*all'
    file:close()

    local ok, items = pcall(vim.json.decode, lib_content)

    if ok then
      return items
    else
      vim.notify('[zotero] could not decode JSON.', vim.log.levels.ERROR)
    end
  else
    vim.notify('[zotero] Could not open ' .. library .. ' for reading', vim.log.levels.ERROR)
  end
end

---
---Insert entry into references file
---@param entry table Citation entry to insert
---@param insert_key_fn function Function that formats citation entry
---@param locate_bib_fn function Function that locate references CSL JSON file
local insert_entry = function(entry, insert_key_fn, locate_bib_fn)
  -- Insert selected citation in file
  local citekey = entry.value['citation-key']
  local insert_key = insert_key_fn(citekey)
  vim.api.nvim_put({ insert_key }, '', false, true)

  -- Get bib file path
  local bib_path = nil
  if type(locate_bib_fn) == 'string' then
    bib_path = locate_bib_fn
  elseif type(locate_bib_fn) == 'function' then
    bib_path = locate_bib_fn()
  end
  if bib_path == nil then
    vim.notify_once('[zotero] Could not find a bibliography file', vim.log.levels.WARN)
    return
  end
  bib_path = vim.fn.expand(bib_path)

  -- Check if bib file exists at bib_path
  local file = io.open(bib_path, 'r')
  local bib_content = nil
  local bib_items = {}
  if file then
    bib_content = file:read '*all'
    file:close()
    bib_items = vim.json.decode(bib_content)
  else
    if vim.fn.confirm("Bibliography file missing. Create '" .. bib_path .. "'?", '&Yes\n&No', 1) == 1 then
      vim.fn.writefile({}, bib_path) -- Create the file if it doesn't exist; don't need to open it now though, since we do below
    end
  end

  -- Check if citation has already been placed in bib file at bib_path
  for i = 1, table.maxn(bib_items) do
    if bib_items[i]['citation-key'] == citekey then
      return
    end
  end

  -- Otherwise, append the entry to the bib file at bib_path
  table.insert(bib_items, entry.value)
  local file = io.open(bib_path, 'w')
  if file == nil then
    vim.notify('[zotero] Could not open ' .. bib_path .. ' for appending', vim.log.levels.ERROR)
    return
  end
  bib_content = vim.json.encode(bib_items)
  file:write(bib_content)
  file:close()
  vim.print('wrote ' .. citekey .. ' to ' .. bib_path)
end

-- ...Then we just need to get cmp-pandoc-references working, which might actually require my rewriting it as well...
---Extract year for date entry
---@param date string Date to parse
---@return string year Year of date entry or ' ¿? ' is not found
local function extract_year(date)
  local year = date:match '(%d%d%d%d)'
  if year ~= nil then
    return year
  else
    return ' ¿? '
  end
end

local function make_entry(pre_entry)
  -- Process entry
  local authors = pre_entry.author or {}
  local first_auth = authors[1] or {}
  local family_name = first_auth.family or 'NA'
  local year = pre_entry.issued
  if year then
    year = year['date-parts'][1][1]
  else
    year = 'NA'
  end

  -- Set icon by item type
  -- NOTE: I want to add the icons back, corresponding to Zotero item types
  -- rather than attachment types (since we're not really handling attachments
  -- the same way now), but it's going to take more time than I want to spend now.

  -- Create display maker
  local displayer = entry_display.create {
    separator = ' ',
    items = {
      -- { width = 3 },
      { width = 24, right_justify = true },
      { remaining = true },
    },
  }

  local function make_display(_)
    return displayer {
      -- { icon, M.config.picker.hlgroups.icons },
      { family_name .. ', ' .. year, M.config.picker.hlgroups.author_year },
      { pre_entry.title, M.config.picker.hlgroups.title },
    }
  end

  -- Return entry maker
  local ordinal = string.format('%s %s %s', family_name, year, pre_entry.title)
  return {
    value = pre_entry,
    display = make_display,
    ordinal = ordinal,
    preview_command = function(entry, bufnr)
      local bib_entry = vim.json.encode(entry.value, { indent = '  ' })
      -- Note indexing "value" here; I guess preview_command will be called on...the rest of the table? rather than pre_entry
      -- Not 100% that the indent opt exists

      -- local lines = vim.split(bib_entry, '\n')
      -- vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
      vim.api.nvim_set_option_value('filetype', 'json', { buf = bufnr })
      vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { bib_entry })
      conform.format { bufnr = bufnr, quiet = true } -- could specify formatters to not rely on ft
    end,
  }
end
---Main entry point of the picker
---@param opts Zotero.Configuration User configuration
M.picker = function(opts)
  opts = opts or {}
  local ft_options = M.config.ft[vim.bo.filetype] or M.config.ft.default --[[@as Zotero.FileType]]
  pickers
    .new(opts, {
      prompt_title = 'Zotero library',
      finder = finders.new_table {
        results = get_items(M.config.library),
        entry_maker = make_entry,
      },
      sorter = conf.generic_sorter(opts),
      previewer = previewers.display_content.new(opts),
      attach_mappings = function(prompt_bufnr, map)
        actions.select_default:replace(function()
          actions.close(prompt_bufnr)
          local entry = action_state.get_selected_entry()
          insert_entry(entry, ft_options.insert_key_formatter, ft_options.locate_bib)
        end)
        -- Update the mapping to open PDF or DOI
        -- I've deleted the code to do this, since I'm not dealing with PDF
        -- attachments; however, this reminds me that we could be using this
        -- to open follow a DOI number (or URL) if present.
        return true
      end,
    })
    :find()
end

return M
