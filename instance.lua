---One window one instance of oil
---But under same oil class to
---keep track of ids

---@class instance
---@field oil oil
---@field cwd string
---@field original_file string
---@field window vis.window
---@field directory_lines integer
---@field message? string
instance = {}
instance.__index = instance

---@param ls_out string Output of `ls -laQ`
---@param cwd string Current working directory
---@return Entry[]
function instance:parse_ls(ls_out, cwd)
  local _, header_end = ls_out:find("^total %d+\n")
  ls_out = ls_out:sub(header_end + 1, #ls_out - 1)

  local entries = {}

  local entry_lines = ls_out:gmatch("[^\n]+")

  for line in entry_lines do
    ---@type string[]
    local params = {}
    for param in line:gmatch("[^ ]+") do
      params[#params + 1] = param
    end

    local name = line:match('".*')
    local is_dir = name:sub(-1) == "/"
    if is_dir then
      name = name:sub(1, #name - 1)
    end
    name = name:sub(2, #name - 1)
    name = name:gsub('%" %-%> %"', " -> ")
    name = name:gsub("\\(.)", "%1")

    local no_name = line:gsub('".*', "")
    local permission_bits = params[1]:sub(2, -1)
    local owner_user = params[3]
    local owner_group = params[4]
    local type = params[1]:sub(1, 1)
    local id = self.oil:make_entry_id()

    local list = {}
    for v in no_name:gmatch("[^ ]+") do
      list[#list + 1] = v
    end
    local date = tonumber(list[#list]) or 0
    local size = tonumber(list[#list - 1]) or 0

    local entry = Entry.new(
      type,
      permission_bits,
      owner_user,
      owner_group,
      size,
      date,
      name,
      cwd,
      is_dir,
      id
    )

    entries[#entries + 1] = entry
  end
  return entries
end

---@param cwd? string
---@return Entry[]
function instance:get_entries(cwd)
  if not cwd then
    cwd = self.cwd
  end

  local range = self.oil.entry_cache[cwd]
  local list = {}

  if range then
    ---@type Entry[]
    self.oil:log("Using cache entries")
    for i = range.start, range.finish, 1 do
      list[#list + 1] = self.oil.entry_cache[i]
    end
    return list
  end

  self.oil:log("Grabbing fresh entries")
  local ls_out = Shell.get_ls(self.cwd)
  list = self:parse_ls(ls_out, self.cwd)
  table.move(list, 1, #list, #self.oil.entry_cache + 1, self.oil.entry_cache)
  self.oil.entry_cache[cwd] = { start = list[1].id, finish = list[#list].id }
  return list
end

function instance:get_buffer_content(cwd)
  if cwd == nil then
    cwd = self.cwd
  end
  if self.oil.buffer_cache[cwd] then
    self.oil:log("Using buffer cache")
    return self.oil.buffer_cache[cwd]
  end
  self.oil:log("Using new data")

  local entries = self:get_entries()
  Utils.sort_entries(entries, self.oil.options.sort)

  local buffer_content = ""
  local directory_lines = 0

  for _, entry in ipairs(entries) do
    ---@cast entry Entry

    if entry["display_name"] == "./" then
      goto continue
    end

    if entry["is_hidden"] and not self.oil.options.show_hidden then
      goto continue
    end

    local id = Utils.int_to_id(entry.id)
    local format = function(s)
      return string.format("%6s %s", s, self.oil.options.separator)
    end
    local attr_str = Utils.parse_attr_list(entry, self.oil.options.attributes, format)

    local name = id ..
        self.oil.options.separator .. attr_str .. entry["display_name"] .. "\n"
    if entry["is_dir"] then
      directory_lines = directory_lines + #name
    end

    buffer_content = buffer_content .. name
    ::continue::
  end
  return BufferCache.new(buffer_content,
                         directory_lines,
                         self.oil.options.show_hidden)
end

function instance:render_entries()
  self.window.file:delete({ start = 0, finish = self.window.file.size })
  local buffer_cache = self:get_buffer_content()

  self.window.file:insert(0, buffer_cache.content)
  self.directory_lines = buffer_cache.dir_highlight
  self.window:draw()
  vis:feedkeys("gg")

  if tostring(self.original_file):gsub("[^/]+$", "") == self.cwd then
    local select_cursor = 0
    local orig_filename = self.original_file:match("[^/]+$")
    for entry in buffer_cache.content:gmatch("[^\n]+") do
      select_cursor = select_cursor + 1
      if entry:gsub(self.oil.const.ID_GSUB, "") == orig_filename then
        break
      end
    end
    if select_cursor > 1 then
      vis:feedkeys(tostring(select_cursor) .. "G")
    end
  end

  local info_colm_len = Utils.utf8_len(buffer_cache.content:match(self.oil.const.ID_GSUB ..
    "%.%.%/"))

  vis:feedkeys(tostring(info_colm_len - 3) .. "l")

  self.window.file.modified = false
end

function instance:end_instance()
  if self.window == nil then
    return
  end
  self.window:unmap(vis.modes.NORMAL, self.oil.keybinds.goto_parent)
  self.window:unmap(vis.modes.NORMAL, self.oil.keybinds.interact)
  self.window:unmap(vis.modes.NORMAL, self.oil.keybinds.quit)
  self.window:unmap(vis.modes.NORMAL, self.oil.keybinds.print_cwd)
  self.window.oil = nil
  self = nil
end

---@param force? boolean
function instance:clear_data(force)
  if force ~= true then
    for window in vis:windows() do
      ---@cast window vis.window
      if tostring(window.file.name):find("^Oil %d+$") then
        return
      end
    end
  end
  self.oil.window_ids = 0
  self.oil.entry_ids = 0
  self.oil.entry_cache = {}
  self.oil.buffer_cache = {}
end

function instance:cache_buffer(window)
  if window == nil then
    window = self.window
  end
  self.oil.buffer_cache[window.oil.cwd] = BufferCache.new(
    window.file:content(0, window.file.size),
    window.oil.directory_lines,
    self.oil.options.show_hidden
  )
  self.oil:log("Cached buffer for " ..
    window.oil.cwd .. "; Show hidden: " .. tostring(self.oil.options.show_hidden))
end

function instance:get_cursor_entry()
  local y = self.window.selection.line
  local x = self.window.selection.col
  vis:feedkeys("V")
  local selection = self.window.selection
  local range = selection.range
  vis:feedkeys("<Escape>")
  self.window.selection:to(y, x)
  local name = self.window.file:content(range)
  name = name:sub(1, #name - 1)
  return name
end

function instance:interact_entry()
  local cursor_content = self:get_cursor_entry()
  cursor_content = cursor_content:match(self.oil.const.ENTRY_STRUCT)
  if not cursor_content then
    self.message = "Invalid path"
    return
  end
  local id = cursor_content:match(self.oil.const.ID_MATCH)
  id = tonumber(id, 16)
  local entry = self.oil.entry_cache[id]
  if entry == nil then
    self.message = "Not a valid path"
    return
  end

  local cwd = Utils.normalize_path(self.cwd .. entry.name)
  local can_access = Shell.can_access_path(cwd)
  if not can_access then
    self.message = "No permission to access this path"
    return
  end

  if entry.name ~= "../" then
    if entry.type:find("[-dl]") == nil then
      self.message = "Not an editable ascii file"
      return
    end
  end

  if entry.is_dir then
    if cwd:sub(-1) ~= "/" then
      cwd = cwd .. "/"
    end
    if Shell.can_access_path(cwd) then
      self:cache_buffer()
      self.cwd = Utils.normalize_path(cwd)
      self:render_entries()
    end
  else
    self:end_instance()
    self.window.file = cwd
    vis.events.emit(vis.events.WIN_OPEN, self.window)
    self:clear_data()
  end
end

function instance:goto_parent()
  local cwd = Utils.normalize_path(self.cwd .. "../")
  if Shell.can_access_path(cwd) then
    self:cache_buffer()
    self.cwd = cwd
    self:render_entries()
    return
  end
  self.message = "No permission to access this path"
end

function instance:init()
  self.window:map(vis.modes.NORMAL, self.oil.keybinds.goto_parent, function()
    self:goto_parent()
  end)

  self.window:map(vis.modes.NORMAL, self.oil.keybinds.quit, function()
    if not self.window then
      return
    end

    -- Restore original file
    if self.original_file then
      self:end_instance()
      self.window.file = self.original_file
      vis.events.emit(vis.events.WIN_OPEN, self.window)
      self:clear_data()
      return
    end

    -- Empty buffer
    self.window.file = ""
    self.window.file:delete({ start = 0, finish = self.window.file.size })
    self.window.file.modified = false
    self.window:draw()
    self:end_instance()
    self:clear_data()
  end)

  self.window:map(vis.modes.NORMAL, self.oil.keybinds.interact, function()
    self:interact_entry()
  end)

  self.window:map(vis.modes.NORMAL, self.oil.keybinds.print_cwd, function()
    self.message = self.cwd
  end)
end

---@param oil oil Main class
---@param window vis.window A designated window to start a new instance
---@param cwd string Start a new instance at a given working directory
---@param original_file? string Path to original file if available
function instance.new(oil, window, cwd, original_file)
  local new = {
    oil = oil,
    cwd = cwd,
    original_file = original_file,
    window = window,
    directory_lines = 0,
    message = "",
  }
  setmetatable(new, instance)

  new:init()

  return new
end

return instance
