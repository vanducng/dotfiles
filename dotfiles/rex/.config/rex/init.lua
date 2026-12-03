require("actions")
require("hosts")

-- Physical keys, so the bindings survive a non-ASCII input source.
local function key(s)
  return (s:gsub("(%w+)$", function(k)
    if k:match("^%a$") then return "[Key" .. k:upper() .. "]" end
    if k:match("^%d$") then return "[Digit" .. k .. "]" end
  end))
end

local function bind(k, action, args)
  rex.bind(key(k), action, args)
end

-- Same prefix and letters as Herdr (dotfiles/herdr/.config/herdr/config.toml).
-- Ctrl still held after the prefix sends ctrl+<letter>; unbound, it reaches the
-- shell, and ctrl+z suspends the program. C-x C-x stays the ctrl+x passthrough.
local function px(k, action, args)
  rex.bind("ctrl+[KeyX]>" .. key(k), action, args)
  if k:match("^%l$") and k ~= "x" then
    rex.bind("ctrl+[KeyX]>" .. key("ctrl+" .. k), action, args)
  end
end

local dirs = { h = "left", j = "down", k = "up", l = "right" }

for k, dir in pairs(dirs) do
  px("shift+" .. k, "pane.move." .. dir)
  bind("alt+shift+" .. dir, "pane.move." .. dir)
  bind("ctrl+alt+" .. k, "pane.focus." .. dir)
end
px("tab", "pane.focus_next")
px("shift+tab", "pane.focus_previous")
-- C-x e N: pane N of this tab, left to right, then top to bottom.
for i = 1, 9 do
  for _, k in ipairs({ "[KeyE]", "ctrl+[KeyE]" }) do
    rex.bind("ctrl+[KeyX]>" .. k .. ">[Digit" .. i .. "]", "pane_goto", { index = i })
  end
end
px("[Semicolon]", "client.navigate.back")
px("z", "pane.zoom")
bind("ctrl+alt+z", "pane.zoom")
px("m", "pane.split.right")
px("v", "pane.split.down")
px("x", "pane.close")
px("[Equal]", "pane.balance")
px("r", "client.mode.enter", { name = "resize" })
px(",", "pane_label")
px("shift+p", "pane_label")
px("space", "fingers")
px("p", "project_pick")

px("c", "client.tab.new")
px("shift+t", "client.tab.rename")
px("shift+x", "client.tab.close")
-- Rex's own ctrl+shift+up/down never reach it; these replace its shift+cmd+arrow splits (C-x m/v split).
for _, k in ipairs({ "up", "left" }) do bind("shift+cmd+" .. k, "client.tab.move.backward") end
for _, k in ipairs({ "down", "right" }) do bind("shift+cmd+" .. k, "client.tab.move.forward") end
rex.unbind("shift+cmd+[BracketLeft]", "client.tab.previous")
rex.unbind("shift+cmd+[BracketRight]", "client.tab.next")
-- ctrl+alt+< and > walk every tab in sidebar order, across sessions and hosts.
bind("ctrl+alt+[Comma]", "tab_cycle", { back = true })
bind("ctrl+alt+[Period]", "tab_cycle")

-- cmd+N is a tab in this session, ctrl+N a session on this host, ctrl+alt+N a host.
for i = 1, 9 do
  px(tostring(i), "tab_goto", { index = i })
  bind("cmd+" .. i, "tab_goto", { index = i })
  bind("ctrl+" .. i, "session_goto", { index = i })
  bind("ctrl+alt+" .. i, "host_goto", { index = i })
end
px("0", "home")
-- alt+shift+1-3: 1-cockpit's tabs (the board, rig tui, pi) (layout.lua).
for i = 1, #require("layout").keys do bind("alt+shift+" .. i, "layout_goto", { index = i }) end
-- The session picker stays on Rex's cmd+k.
px("a", "client.navigate.back") -- the last pane, in any tab or session; sees cmd+k and the sidebar too
px("shift+right", "session.next")
bind("alt+cmd+[BracketRight]", "session.next")
px("shift+n", "session.new")
px("shift+s", "session.rename")
px("shift+i", "session_renumber")
px("i", "tab_renumber")
px("shift+d", "session.close")

px("shift+m", "client.host.switch")
bind("shift+cmd+k", "client.host.switch")

-- rexboard: the next agent that needs you, and a picker. The board is 1-cockpit's first tab.
px("shift+down", "agent_next")
px("o", "agent_next")
px("shift+up", "agent_next", { back = true })
bind("ctrl+alt+a", "agent_next")
px("f", "agent_pick")
-- C-x ' then a row number the board shows (or a mark letter); C-x " then a letter marks this pane.
px("[Quote]", "rb_jump_mode")
px("shift+[Quote]", "rb_mark_mode")

px("b", "client.sidebar.toggle")
bind("cmd+b", "client.sidebar.toggle")
px("shift+r", "client.config.reload")
px("shift+/", "client.palette.toggle")
px("shift+g", "open_pr")
px("[BracketLeft]", "copy_mode")
px("ctrl+x", "pane.send_key", { key = "ctrl+x" })
-- On another host's pane, a clipboard image goes there as a file (actions.lua image_paste).
bind("ctrl+v", "image_paste")
bind("cmd+up", "client.prompt.previous")
bind("cmd+down", "client.prompt.next")
bind("alt+cmd+[Period]", "client.notice.dismiss")

rex.mode("resize", { exclusive = true })
for k, dir in pairs(dirs) do
  for _, name in ipairs({ k, dir }) do
    bind("resize/" .. name, "pane.resize", { direction = dir })
    bind("resize/shift+" .. name, "pane.resize", { direction = dir, amount = 15 })
  end
end
bind("resize/=", "pane.balance")
bind("resize/enter", "client.mode.exit")

rex.mode("jump", { exclusive = true })
for i = 0, 9 do bind("jump/" .. i, "rb_row", { digit = tostring(i) }) end
bind("jump/enter", "rb_row_enter")
bind("jump/escape", "rb_leave")
rex.mode("mark", { exclusive = true })
for c in ("abcdefghijklmnopqrstuvwxyz"):gmatch(".") do
  bind("jump/" .. c, "rb_mark_jump", { letter = c })
  bind("mark/" .. c, "rb_mark_set", { letter = c })
end
bind("mark/escape", "rb_leave")

-- rexurrect: restore saved sessions (and resume agents) when the server starts.
do
  local home = os.getenv("HOME")
  local bin = home .. "/.cargo/bin/rexurrect"
  local f = io.open(bin)
  if not f then bin = "/opt/homebrew/bin/rexurrect"; f = io.open(bin) end
  if f then f:close() end
  if f then pcall(function()
    local r = rex.exec({ bin, "auto-restore" }, { env = {
      REXURRECT_STATE_DIR = home .. "/.local/state/rexurrect",
      REXURRECT_CONFIG = home .. "/.config/rexurrect/config.toml",
    } })
    if r then io.stderr:write(r.stderr) end
  end) end
end
