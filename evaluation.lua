M = {}

function M:string_to_entry(content)
  local entries = {
    [0] = {},
  }
  for line in content:gmatch("[^\n]+") do
    ---@cast line string
    if line:find(self.oil.const.ENTRY_STRUCT) then
      local is_dir = line:sub(-1) == "/"
      local id = line:match(self.oil.const.ID_MATCH)
      id = tonumber(id, 16)
      local entry = self.oil.entry_cache[id]
      if not entry then
        vis:message("no entry for " .. tostring(id))
      end
      local display_name = line:gsub(oil.const.ID_GSUB, "")
      local name = display_name:gsub(" %-> .*", "")
      entries[#entries + 1] = {
        name = name,
        display_name = display_name,
        path = entry.path,
        id = entry.id,
        is_dir = is_dir,
      }
    else
      entries[0][#entries[0] + 1] = line
    end
  end
  return entries
end

function M:evaluate_changes(cwd)
  if not self.oil then
    return
  end
  local user_entries = self:string_to_entry(self.oil.buffer_cache[cwd].content)
  local cwd_range = self.oil.entry_cache[cwd]
  local show_hidden = self.oil.buffer_cache[cwd].show_hidden
  local id_check = {}
  local id_delete = {}
  ---@type Actions
  local actions = Actions.new()

  -- Record all remaining id
  for _, user_entry in ipairs(user_entries) do
    if user_entry.name == self.oil.entry_cache[user_entry.id].name then
      id_check[user_entry.id] = true
    end
  end

  for _, user_entry in ipairs(user_entries) do
    local orig_entry = self.oil.entry_cache[user_entry.id]
    if orig_entry.name == "../" then
      goto continue
    end
    -- Identify copy from other directory
    if user_entry.id > cwd_range.finish or user_entry.id < cwd_range.start then
      actions.copy[#actions.copy + 1] = SourceDestination.new(
        orig_entry.path .. orig_entry.name,
        cwd .. user_entry.name
      )
      -- Identify rename
    elseif user_entry.name ~= orig_entry.name and not id_check[user_entry.id] and #user_entry.name > 0 then
      id_check[user_entry.id] = true
      actions.move[#actions.move + 1] = SourceDestination.new(
        orig_entry.path .. orig_entry.name,
        cwd .. user_entry.name
      )
      --Identify copy from cwd
    elseif user_entry.name ~= orig_entry.name and id_check[user_entry.id] then
      actions.copy[#actions.copy + 1] = SourceDestination.new(
        orig_entry.path .. orig_entry.name,
        user_entry.path .. user_entry.name
      )
    end
    ::continue::
  end

  -- Identify deleted
  for i = cwd_range.start, cwd_range.finish do
    if id_check[i] then
      goto continue
    end
    if self.oil.entry_cache[i].name == "./" then
      goto continue
    end
    if self.oil.entry_cache[i].name == "../" then
      goto continue
    end
    if
        self.oil.entry_cache[i].is_hidden and not show_hidden
    then
      goto continue
    end
    id_delete[#id_delete + 1] = i
    actions.delete[#actions.delete + 1] = self.oil.entry_cache[i].path ..
        self.oil.entry_cache[i].name
    ::continue::
  end

  -- Identify new
  for _, name in ipairs(user_entries[0]) do
    ---@cast name string
    if #name <= 0 then
      goto continue
    end

    local file_name = name:match("[^/]+$") or ""
    local dir_path = name:match(".*/") or ""

    if #dir_path > 0 then
      actions.dir[#actions.dir + 1] = cwd .. dir_path
    end

    if #file_name > 0 then
      actions.file[#actions.file + 1] = cwd .. name
    end

    ::continue::
  end
  return actions
end

---@param actions_list Actions[]
---@return Actions
function M:evaluate_cross_cwd_diff(actions_list)
  if not self.oil then
    return {}
  end
  local actions = Actions.new()
  for _, value in ipairs(actions_list) do
    actions = actions .. value
  end

  if #actions.delete <= 0 then
    return actions
  end

  local copy_set = {}
  local new_move = {}
  local new_delete = {}
  local copy_to_del_index = {}
  ---@cast actions Actions
  for index, value in ipairs(actions.copy) do
    copy_set[value.source] = index
  end

  for _, del_path in ipairs(actions.delete) do
    local copy_index = copy_set[del_path]
    if copy_index then
      new_move[#new_move + 1] = actions.copy[copy_index]
      copy_to_del_index[#copy_to_del_index + 1] = copy_index
      copy_index = nil
    else
      new_delete[#new_delete + 1] = del_path
    end
  end

  table.sort(copy_to_del_index)
  for index, value in ipairs(copy_to_del_index) do
    actions.copy[value - index + 1] = nil
  end

  actions.delete = new_delete
  table.move(new_move, 1, #new_move, #actions.move + 1, actions.move)
  return actions
end

function M:pre_write_action(...)
  if not self.oil then
    return
  end
  local file = select(1, ...)

  if file.name:find("^Oil %d$") == nil then
    return
  end

  self.oil:log("Executing write action")

  for window in vis:windows() do
    if window.oil then
      if window.file.modified then
        window.oil:cache_buffer(window)
      end
    end
  end

  local actions_list = {}
  for cwd, _ in pairs(self.oil.buffer_cache) do
    actions_list[#actions_list + 1] = self:evaluate_changes(cwd)
  end
  local actions = self:evaluate_cross_cwd_diff(actions_list)

  if #tostring(actions) <= 0 then
    vis.events.emit("OILINFO", "No changes")
    return false
  end

  vis:message(tostring(actions))
  vis:redraw()
  local answer = Utils.prompt_user("Apply changes?", { "no", "yes", "cancel" })
  self.oil:log("User answered " .. tostring(answer))

  if answer == "yes" then
    for _, value in ipairs(actions.dir) do
      FileAction.new_dir(value)
    end
    for _, value in ipairs(actions.file) do
      FileAction.new_file(value)
    end
    for _, value in ipairs(actions.copy) do
      FileAction.copy(value)
    end
    for _, value in ipairs(actions.move) do
      FileAction.move(value)
    end
    for _, value in ipairs(actions.delete) do
      FileAction.delete(value)
    end
    for i in vis:windows() do
      if i.oil then
        self.oil.entry_cache[i.oil.cwd] = nil
      end
    end
    vis.events.emit("OILINFO", "Changes applied succesfully")
  elseif answer == "no" then
    vis.events.emit("OILINFO", "Changes is cleared")
  else
    vis.events.emit("OILINFO", "Cancelled applying changes")
  end

  vis:message("")
  vis:feedkeys("gg")
  vis:feedkeys("V")
  vis:feedkeys("G")
  vis:feedkeys("x")
  vis.win.file = ""
  vis.win:close(true)

  if answer == "yes" or answer == "no" then
    for i in vis:windows() do
      if i.oil then
        self.oil.buffer_cache[i.oil.cwd] = nil
        i.oil:render_entries()
      end
    end
  end
  return false
end

return M
