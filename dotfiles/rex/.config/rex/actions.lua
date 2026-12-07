local hosts = require("hosts")
local layout = require("layout")
local term = "com.superlogical.terminal"
local env ={ PATH = "/opt/homebrew/bin:/usr/local/bin:" .. (os.getenv("PATH") or "/usr/bin:/bin") }
local attention = { blocked = 1, error = 2, done = 3, idle = 4 }
local unpack = table.unpack or unpack

local function sessions()
  local r, err = rex.call("session.list")
  if not r then error(err, 0) end
  return r.sessions or {}
end

-- Calls on a session other than the action's own fail until the stream attaches to all of them.
local function attach_all()
  local _, err = rex.call("session.attach_all", { event_scope = "session" })
  if err then error(err, 0) end
end

-- session_id is needed for a pane outside the action's own session.
local function pane_dir(block_id, session_id)
  local r = rex.block.call(term, "pwd", { block_id = block_id, session_id = session_id })
  if r and r.pwd then
    return (r.pwd:gsub("^file://[^/]*", ""):gsub("%%(%x%x)", function(h)
      return string.char(tonumber(h, 16))
    end))
  end
  -- A program that never reports its directory still runs in one.
  local p, err = rex.block.call(term, "process", { block_id = block_id, session_id = session_id })
  local cwd = p and p.foreground and p.foreground.cwd
  if not cwd then error(err or "pane has no working directory", 0) end
  return cwd
end

local function git(dir, ...)
  local r, err = rex.exec({ "git", "-C", dir, ... }, { env = env, timeout = 5 })
  if not r then rex.log("warn", "git did not run: " .. tostring(err)) end
  if r and r.ok then return (r.stdout:gsub("%s+$", "")) end
end

local function basename(path)
  return path:match("([^/]+)/*$") or path
end

-- The server's PATH has no rex; on macOS the CLI ships inside the server app.
local rex_cli = (os.getenv("HOME") or "") .. "/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex"
local cli_file = io.open(rex_cli)
if cli_file then
  cli_file:close()
else
  rex_cli = "rex"
  rex.log("warn", "actions: no bundled rex CLI, using rex from PATH")
end

-- While the app shows another host's session, ctx.server names that host and
-- rex.call goes there, so this machine's sessions come from its own socket.
local function local_sessions(ctx)
  if not ctx.server then return sessions() end
  local r, err = rex.exec({ rex_cli, "ls", "--json" }, { env = env, timeout = 5 })
  if not (r and r.ok) then error(err or (r.stderr ~= "" and r.stderr) or "rex ls failed", 0) end
  local ok, d = pcall(rex.json.decode, r.stdout)
  if not ok then error("rex ls returned unreadable output", 0) end
  return d.sessions or {}
end

-- Sessions on one host, in its own order: host is a remote label, or nil for this Mac.
local function host_sessions(ctx, host)
  if not host then return local_sessions(ctx) end
  local r, err = rex.server(host).call("session.list")
  if not r then error(err, 0) end
  return r.sessions or {}
end

-- A queued session.select only finds sessions on this machine's server, so a
-- session on another host is selected by asking the app, through that host, to
-- do it. Host calls travel over the app's own connection, so whoami there names
-- the app's node.
-- This Mac's app as HOST knows it: client ids are per server. Rex for Mac runs two app processes
-- and each connects to every server, so the app is every connection from this Mac's node, and only
-- one of them has the window.
local function host_app(host)
  local srv = rex.server(host)
  local me, err = srv.call("server.whoami")
  local node = me and me.principal and me.principal.node
  if not node then error(err or ("no Tailscale identity on " .. host), 0) end
  local r, lerr = srv.call("client.list")
  if not r then error(lerr, 0) end
  local ids = {}
  for _, c in ipairs(r.clients or {}) do
    if c.info and c.info.kind == "app" and c.principal and c.principal.node == node then ids[#ids + 1] = c.client_id end
  end
  if #ids == 0 then error("this Mac's Rex app is not connected to " .. host, 0) end
  return srv, ids
end

-- A connection with no window answers not_supported at once and the next one may have it; any other
-- failure, a timeout included, stops, so a slow app is never asked twice. A key press gets the error
-- as a bare message ("Rex has no window to act in."), the CLI with "code=not_supported".
local function no_window(err)
  if type(err) == "table" then err = err.code or err.message or rex.json.encode(err) end
  err = tostring(err)
  return err:find("not_supported", 1, true) or err:find("no window", 1, true)
end

local function select_session(session_id, host, window_id)
  local args = { session_id = session_id, window_id = window_id }
  if not host then return rex.client.queue("session.select", args) end
  local srv, ids = host_app(host)
  local last
  for _, id in ipairs(ids) do
    local _, perr = srv.call("client.perform", { client_id = id, action = "session.select", args = args, origin = "key" })
    if not perr then return end
    if not no_window(perr) then error(perr, 0) end
    last = perr
  end
  error("the Rex app on this Mac has no window open; open one and press the key again (" .. tostring(last) .. ")", 0)
end

rex.action{
  name = "session_goto",
  title = "Go to Session N",
  description = "Goes to session N on the host being viewed; ctrl+alt+N picks the host.",
  category = "Session",
  args = { index = "integer" },
  run = function(ctx, args)
    local s = host_sessions(ctx, ctx.server)[args.index]
    if not s then error("no session " .. args.index .. (ctx.server and " on " .. ctx.server or ""), 0) end
    select_session(s.session_id, ctx.server)
  end,
}

-- The session each app last had on each host, so going back to a host lands where you left it.
local last_on = {}

rex.action{
  name = "host_goto",
  title = "Go to Host N",
  description = "Switches to host N in hosts.lua order, on the session you last had there, else its first.",
  category = "Session",
  args = { index = "integer" },
  run = function(ctx, args)
    local label = hosts.order[args.index]
    if not label then error("no host " .. args.index, 0) end
    local host
    if label ~= hosts.self then
      for _, s in ipairs(rex.servers()) do
        if s == label then host = label end
      end
      if not host then error(label .. " is not connected", 0) end
    end
    if host == ctx.server then return end
    local mem = ctx.client_id and last_on[ctx.client_id] or {}
    mem[ctx.server or hosts.self or "local"] = ctx.session_id
    if ctx.client_id then last_on[ctx.client_id] = mem end
    local list = host_sessions(ctx, host)
    local target = list[1]
    for _, s in ipairs(list) do
      if s.session_id == mem[label] then target = s end
    end
    if not target then error("no sessions on " .. label, 0) end
    select_session(target.session_id, host)
  end,
}

-- A session's tabs; host is a remote label, or nil for this Mac. While the app shows another
-- host, rex.session.view goes there, so this Mac's tabs come from the CLI.
local function session_windows(ctx, host, session_id)
  local v
  if host then
    local srv = rex.server(host)
    srv.call("session.attach_all", { event_scope = "session" })
    v = srv.call("session.view", { session_id = session_id })
  elseif ctx.server then
    local r = rex.exec({ rex_cli, "session", "inspect", session_id, "--json" }, { env = env, timeout = 5 })
    local ok, d = pcall(rex.json.decode, r and r.ok and r.stdout or "")
    v = ok and d or nil
  else
    attach_all()
    v = rex.session.view{ session_id = session_id }
  end
  return v and v.windows or {}
end

-- Next or previous tab in sidebar order: this Mac's sessions, then each remote host's, wrapping
-- at the end. Other sessions and hosts are only asked once the walk leaves the current one.
rex.action{
  name = "tab_cycle",
  title = "Next Tab Across Sessions",
  category = "Tab",
  args = { back = "boolean?" },
  run = function(ctx, args)
    local dir = args and args.back and -1 or 1
    local hostlist = { false }
    for _, h in ipairs(rex.servers()) do hostlist[#hostlist + 1] = h end
    local cache = {}
    local function sessions_on(h)
      if cache[h] == nil then
        local ok, list = pcall(host_sessions, ctx, h or nil)
        cache[h] = ok and list or {}
      end
      return cache[h]
    end
    local function go(h, session_id, window_id)
      select_session(session_id, h or nil, window_id)
    end

    local hi, si, wi = 1, 0, nil
    for i, h in ipairs(hostlist) do
      if h == (ctx.server or false) then hi = i end
    end
    for i, s in ipairs(sessions_on(hostlist[hi])) do
      if s.session_id == ctx.session_id then si = i end
    end
    local wins = session_windows(ctx, ctx.server, ctx.session_id)
    for i, w in ipairs(wins) do
      for _, l in ipairs(w.layers or {}) do
        for _, b in ipairs(l.blocks or {}) do
          if b.block_id == ctx.block_id then wi = i end
        end
      end
    end
    if wi and wins[wi + dir] then return go(hostlist[hi], ctx.session_id, wins[wi + dir].window_id) end

    for _ = 1, 64 do
      si = si + dir
      local list = sessions_on(hostlist[hi])
      if si < 1 or si > #list then
        hi = (hi - 1 + dir) % #hostlist + 1
        list = sessions_on(hostlist[hi])
        si = dir == 1 and 1 or #list
      end
      local s = list[si]
      if s then
        local ws = session_windows(ctx, hostlist[hi] or nil, s.session_id)
        local w = dir == 1 and ws[1] or ws[#ws]
        if w then return go(hostlist[hi], s.session_id, w.window_id) end
      end
    end
    error("no other tab", 0)
  end,
}

-- The layout goes through the rex CLI, so it acts on the right host from a key (even while the
-- app views another host), from `rex do`, and from the login LaunchAgent alike.
local function cli(host, ...)
  local argv = { rex_cli }
  if host then argv[#argv + 1] = "-S"; argv[#argv + 1] = host end
  for _, a in ipairs({ ... }) do argv[#argv + 1] = a end
  local r, err = rex.exec(argv, { env = env, timeout = 10 })
  if not r then return nil, tostring(err or "rex did not run") end
  if r.ok then return r.stdout end
  local why = (r.stderr or ""):gsub("%s+$", "")
  if why == "" then why = "rex exited " .. tostring(r.code or "?") end
  return nil, why
end

local function cli_sessions(host)
  local out, err = cli(host, "ls", "--json")
  if not out then return nil, err end
  local ok, d = pcall(rex.json.decode, out)
  if not ok then return nil, "rex ls returned unreadable output" end
  local list = {}
  for _, s in ipairs(d.sessions or {}) do list[#list + 1] = { id = s.session_id, label = s.label or "" } end
  return list
end

-- Gives every session on host (nil is this Mac) its Ctrl-N number ("2-api"), after putting
-- layout.lua's sessions first on this Mac. Only order and the number prefix change.
-- New sessions are { id, label } entries not made yet, so a dry run numbers them too.
local function arrange(host, dry, lines, new)
  local list, err = cli_sessions(host)
  if not list then return nil, err end
  for _, s in ipairs(new or {}) do list[#list + 1] = s end
  local cur = {}
  for i, s in ipairs(list) do cur[i] = s.id end
  local where = host and (" on " .. host) or ""
  for i, p in ipairs(layout.plan(list, host == nil)) do
    if cur[i] ~= p.id then
      lines[#lines + 1] = "move " .. p.label .. " to position " .. i .. where
      for j = #cur, 1, -1 do if cur[j] == p.id then table.remove(cur, j) end end
      table.insert(cur, i, p.id)
      if not dry then
        local _, merr = cli(host, "session", "move", p.id, "--index", tostring(i))
        if merr then return nil, p.label .. ": " .. merr end
      end
    end
    if p.label ~= p.want then
      lines[#lines + 1] = "rename " .. p.label .. " to " .. p.want .. where
      if not dry then
        local _, rerr = cli(host, "session", "rename", p.id, p.want)
        if rerr then return nil, p.label .. ": " .. rerr end
      end
    end
  end
  return true
end

local function is_dir(path)
  local r = rex.exec({ "test", "-d", path }, { env = env, timeout = 5 })
  return r and r.ok
end

-- Makes e's session, or adds the tabs an existing one lacks (a create that failed partway, or a
-- closed tab), skipping it when this Mac lacks its folder. Returns its id, a placeholder one in
-- a dry run, or nil when skipped.
local function ensure_session(e, id, dry, lines)
  local windows, missing = {}, {}
  if id then
    local out, err = cli(nil, "session", "inspect", id, "--json")
    if not out then return nil, err end
    local ok, d = pcall(rex.json.decode, out)
    if not ok then return nil, "rex session inspect returned unreadable output" end
    windows = d.windows or {}
  end
  for _, tab in ipairs(e.tabs) do
    local found = false
    for _, w in ipairs(windows) do
      if layout.base(w.label) == tab.label then found = true; break end
    end
    if not found then missing[#missing + 1] = tab end
  end
  if #missing == 0 then return id end
  if e.dir and not is_dir(e.dir) then
    lines[#lines + 1] = "skip " .. e.name .. ": " .. e.dir .. " does not exist"
    return nil
  end
  lines[#lines + 1] = id and ("add " .. #missing .. (#missing == 1 and " tab to " or " tabs to ") .. e.name)
    or ("create " .. e.name)
  if dry then return id or ("new:" .. e.name) end
  local function opts(tab)
    local o = { "--shell", "zsh", "--keep-open" }
    local dir = tab.dir or e.dir
    if dir then o[#o + 1] = "-c"; o[#o + 1] = dir end
    o[#o + 1] = "--"
    local command = type(tab.command) == "function" and tab.command() or tab.command
    for _, a in ipairs(command) do o[#o + 1] = a end
    return (table.unpack or unpack)(o)
  end
  if not id then
    local out, err = cli(nil, "new", e.name, "--window", e.tabs[1].label, "--json", opts(e.tabs[1]))
    if not out then return nil, err end
    local ok, d = pcall(rex.json.decode, out)
    id = ok and d and d.session_id
    if not id then return nil, "rex new printed no session id" end
    table.remove(missing, 1)
  end
  for _, tab in ipairs(missing) do
    local _, werr = cli(nil, "window", "new", "-s", id, tab.label, "--focus=false", opts(tab))
    if werr then return nil, tab.label .. ": " .. werr end
  end
  return id
end

-- The first session standing for each layout entry, by id.
local function layout_ids()
  local list, err = cli_sessions(nil)
  if not list then error(err, 0) end
  local ids = {}
  for _, s in ipairs(list) do
    local e = layout.entry(s.label)
    if e and not ids[e] then ids[e] = s.id end
  end
  return ids
end

-- Makes or completes the layout's sessions, then arranges this Mac's sessions. Never kills,
-- restarts or renames past the number prefix.
local function session_layout(dry)
  local lines, new = {}, {}
  local ids = layout_ids()
  for _, e in ipairs(layout.sessions) do
    local id, err = ensure_session(e, ids[e], dry, lines)
    if err then error(e.name .. ": " .. err, 0) end
    if dry and id and not ids[e] then new[#new + 1] = { id = id, label = e.name } end
  end
  local ok, aerr = arrange(nil, dry, lines, new)
  if not ok then error(aerr, 0) end
  if #lines == 0 then lines[1] = "nothing to do" end
  if dry then table.insert(lines, 1, "dry run, nothing changed") end
  return lines
end

rex.action{
  name = "session_layout",
  title = "Lay Out Sessions (cockpit)",
  description = "Makes layout.lua's sessions, puts them first and numbers every session by its Ctrl-N position.",
  category = "Session",
  args = { dry_run = "boolean?" },
  run = function(_, args)
    return session_layout(args and args.dry_run)
  end,
}

local function goto_layout(ctx, index)
  local k = layout.keys[index]
  if not k then error("no layout key " .. index, 0) end
  local want = layout.entry(k[1])
  local had = layout_ids()[want]
  -- Only this target is made or completed, so the key does not wait on the whole layout.
  local id, err = ensure_session(want, had, false, {})
  if err then error(want.name .. ": " .. err, 0) end
  if not id then error(want.name .. ": " .. tostring(want.dir) .. " does not exist", 0) end
  local w
  for _, window in ipairs(session_windows(ctx, nil, id)) do
    if layout.base(window.label) == want.tabs[k[2]].label then w = window; break end
  end
  if not w then error(want.name .. " has no tab " .. want.tabs[k[2]].label, 0) end
  select_session(id, nil, w.window_id)
  -- A new session goes to its place after the jump; failing to order it only costs tidiness.
  if not had then
    local ok, aerr = arrange(nil, false, {})
    if not ok then rex.log("warn", "layout_goto: " .. tostring(aerr)) end
  end
end

rex.action{
  name = "layout_goto",
  title = "Go to a Layout Session",
  description = "alt+shift+1-3: the cockpit's tabs. Makes a missing one first.",
  category = "Session",
  args = { index = "integer" },
  run = function(ctx, args) goto_layout(ctx, args.index) end,
}

-- Puts the layout's sessions first on this Mac, then prefixes every session on every host with
-- its ctrl+N number ("4-api"), like Herdr's tab renumbering. A stacked "2-3-" is replaced whole.
rex.action{
  name = "session_renumber",
  title = "Put Layout First and Number Sessions",
  category = "Session",
  run = function()
    local failed, lines = {}, {}
    local ok, err = arrange(nil, false, lines)
    if not ok then failed[#failed + 1] = "this Mac: " .. tostring(err) end
    for _, host in ipairs(rex.servers()) do
      ok, err = arrange(host, false, lines)
      if not ok then failed[#failed + 1] = host .. ": " .. tostring(err) end
    end
    if #failed > 0 then error("not renumbered: " .. table.concat(failed, "; "), 0) end
  end,
}

-- Prefixes each tab label with its cmd+N number ("2-api") in every session on
-- the Mac being viewed. A tab still on its default "Window 1a2b3c4d" label (or
-- only a number) is named after its focused pane's folder instead.
rex.action{
  name = "tab_renumber",
  title = "Number Tabs for Cmd+N",
  category = "Tab",
  run = function(ctx)
    attach_all()
    local failed = {}
    for _, s in ipairs(sessions()) do
      local v = rex.session.view{ session_id = s.session_id }
      for i, w in ipairs(v and v.windows or {}) do
        local base = layout.base(w.label)
        if base:match("^%d*$") or base:match("^Window %x+$") then
          local ok, dir = pcall(pane_dir, w.focused_block_id, s.session_id)
          if not ok then rex.log("warn", "tab_renumber: tab " .. i .. " has no folder: " .. tostring(dir)) end
          base = not ok and "" or dir == os.getenv("HOME") and "~" or basename(dir)
        end
        local label = base == "" and tostring(i) or i .. "-" .. base
        if label ~= w.label then
          local _, err = rex.call("session.set_window_label", { session_id = s.session_id, window_id = w.window_id, label = label })
          if err then failed[#failed + 1] = label .. ": " .. tostring(err) end
        end
      end
    end
    if #failed > 0 then error("not renamed: " .. table.concat(failed, "; "), 0) end
  end,
}

-- client.tab.goto counts the tabs of every session in the sidebar; this counts
-- only the current session's, like a browser window. 9 is the last tab.
rex.action{
  name = "tab_goto",
  title = "Go to Tab N in This Session",
  category = "Tab",
  args = { index = "integer" },
  run = function(ctx, args)
    local v, err = rex.session.view{ session_id = ctx.session_id }
    if not v then error(err, 0) end
    local tabs = v.windows or {}
    local w = tabs[args.index == 9 and #tabs or args.index]
    if not w then error("no tab " .. args.index, 0) end
    select_session(ctx.session_id, ctx.server, w.window_id)
  end,
}

-- C-x e N: the Nth pane of this tab, counting left to right, then top to bottom.
rex.action{
  name = "pane_goto",
  title = "Go to Pane N in This Tab",
  category = "Pane",
  args = { index = "integer" },
  run = function(ctx, args)
    local v, err = rex.session.view{ session_id = ctx.session_id }
    if not v then error(err, 0) end
    for _, w in ipairs(v.windows or {}) do
      for _, l in ipairs(w.layers or {}) do
        local panes, mine = {}, false
        local function walk(n)
          if n.block_id then
            panes[#panes + 1] = { id = n.block_id, x = n.rect[1], y = n.rect[2] }
            mine = mine or n.block_id == ctx.block_id
          elseif n.split then
            walk(n.split.before); walk(n.split.after)
          end
        end
        if l.kind == "tiled" and l.layout then walk(l.layout) end
        if mine then
          -- Rects are fractions, so near-equal tops count as one row.
          table.sort(panes, function(a, b)
            if math.abs(a.y - b.y) > 1e-6 then return a.y < b.y end
            return a.x < b.x
          end)
          local p = panes[args.index]
          if not p then error("no pane " .. args.index, 0) end
          rex.session.focus_block{ session_id = ctx.session_id, block_id = p.id }
          return
        end
      end
    end
    error("this pane is not in a tab's layout", 0)
  end,
}

rex.action{
  name = "home",
  title = "Home: First Session, Tab, and Pane",
  category = "Session",
  run = function(ctx)
    local s = local_sessions(ctx)[1]
    if not s then error("no sessions", 0) end
    -- The tab and pane calls below would go to the other host.
    if ctx.server then return select_session(s.session_id) end
    attach_all()
    local v, err = rex.session.view{ session_id = s.session_id }
    if not v then error(err, 0) end
    local w = (v.windows or {})[1]
    if not w then error("session has no tabs", 0) end
    local blk = ((w.layers or {})[1] or {}).blocks
    if blk and blk[1] then
      rex.session.focus_block{ session_id = s.session_id, block_id = blk[1].block_id }
    end
    rex.client.queue("session.select", { session_id = s.session_id, window_id = w.window_id })
  end,
}

local function urgency(session_id, block_id)
  local st = rex.block.call(term, "program_status", { session_id = session_id, block_id = block_id })
  local rank
  for _, rec in ipairs(st and st.records or {}) do
    local n = attention[rec.state]
    if n and (not rank or n < rank) then rank = n end
  end
  return rank
end

-- Cycles agents that need you, most urgent state first (blocked, error, done, idle).
rex.action{
  name = "agent_attention",
  title = "Next Agent Needing You",
  category = "Session",
  args = { back = "boolean?" },
  run = function(ctx, args)
    attach_all()
    local hits = {}
    for _, s in ipairs(sessions()) do
      local b = rex.session.list_blocks{ session_id = s.session_id }
      for _, blk in ipairs(b and b.blocks or {}) do
        local rank = blk.creator_name == term and blk.placement == "placed" and urgency(s.session_id, blk.block_id)
        if rank then
          hits[#hits + 1] = { rank = rank, order = #hits, session_id = s.session_id, block_id = blk.block_id }
        end
      end
    end
    if #hits == 0 then error("no agent needs you", 0) end
    table.sort(hits, function(a, b)
      if a.rank ~= b.rank then return a.rank < b.rank end
      return a.order < b.order
    end)
    local pick = hits[1]
    for i, h in ipairs(hits) do
      if h.block_id == ctx.block_id then pick = hits[(args.back and i - 2 or i) % #hits + 1] break end
    end
    rex.session.focus_block{ session_id = pick.session_id, block_id = pick.block_id }
    if pick.session_id ~= ctx.session_id then select_session(pick.session_id, ctx.server) end
  end,
}

-- rexboard (an attention board over every host's agents), found on each call by layout.rexboard,
-- since the server's PATH may lack where it is installed.
local function rexboard_cli()
  return layout.rexboard() or error("rexboard not installed: brew install vanducng/tap/rexboard", 0)
end

-- A jump waits up to 30 s for a slow Rex app (rexboard S103), so its callers wait longer.
local board_wait = 35

local function rexboard_run(argv, extra)
  local run_env = { PATH = env.PATH }
  for k, v in pairs(extra or {}) do run_env[k] = v end
  local r, err = rex.exec(argv, { env = run_env, timeout = board_wait })
  if not (r and r.ok) then
    local why = r and r.stderr and r.stderr:gsub("%s+$", "") or ""
    error(why ~= "" and why or tostring(err or "rexboard failed"), 0)
  end
end

-- The next agent that needs you, from rexboard serve: unseen first, oldest first, on every
-- host, after the pane this runs in. agent_attention's own scan stays until this is proven live.
rex.action{
  name = "agent_next",
  title = "Next Agent Needing You (rexboard)",
  category = "Session",
  args = { back = "boolean?" },
  run = function(ctx, args)
    local argv = { rexboard_cli(), "next" }
    if args.back then argv[#argv + 1] = "--back" end
    rexboard_run(argv, { REX_BLOCK = ctx.block_id })
  end,
}

-- Jump and mark modes (C-x ' and C-x "): rexboard keeps the row numbers the resident board shows
-- in the serve of the host that board runs on, and the pane letters in one host's state, so these
-- commands run on that host, BOARD_HOST: the server's BOARD_HOST environment variable, else the
-- hosts.json entry with "board": true, else this host. Elsewhere they go over ssh, argv only: each
-- argument is a plain word (digits, a letter, a pane key), checked and single-quoted for the remote
-- shell, so no row text ever reaches a shell.
local label_shape, word_shape = "^[%w][%w%.%-]*$", "^[%w@:/%._%-]+$"

local function board_host()
  local h = os.getenv("BOARD_HOST")
  if h == nil or h == "" then h = hosts.board end
  if h and not h:match(label_shape) then error("BOARD_HOST " .. h .. " is not a host label", 0) end
  if h then
    local known = false
    for _, label in ipairs(hosts.order) do known = known or label == h end
    if not known then error("BOARD_HOST " .. h .. " is not in hosts.json", 0) end
  end
  return h
end

-- Runs `rexboard <words...>` on BOARD_HOST for the pane in ctx and returns rex.exec's result;
-- with a pane, `mark set` names it: REX_BLOCK here, or its key (HOST/BLOCK_ID, `local` for
-- BOARD_HOST's own panes) when the pane or the command is on another host.
local function board(ctx, words, pane)
  local host = board_host()
  local remote = host and host ~= hosts.self
  local pane_host = ctx.server or hosts.self
  local extra = {}
  words = { unpack(words) }
  if pane then
    if remote or ctx.server then
      if not pane_host then error("this host is not in hosts.json, so its panes have no key on the board", 0) end
      words[#words + 1] = "--key"
      words[#words + 1] = (pane_host == host and "local" or pane_host) .. "/" .. ctx.block_id
    else
      extra.REX_BLOCK = ctx.block_id
    end
  end
  for _, w in ipairs(words) do
    if not tostring(w):match(word_shape) then error("not a plain rexboard argument: " .. tostring(w), 0) end
  end
  local argv
  if remote then
    local quoted = {}
    for i, w in ipairs(words) do quoted[i] = "'" .. w .. "'" end
    argv = { "ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", host, "--",
      'PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH" exec rexboard ' .. table.concat(quoted, " ") }
  else
    argv = { rexboard_cli(), unpack(words) }
  end
  local run_env = { PATH = env.PATH }
  for k, v in pairs(extra) do run_env[k] = v end
  local r, err = rex.exec(argv, { env = run_env, timeout = board_wait })
  if not r then error(tostring(err or "rexboard did not run"), 0) end
  return r
end

local function board_error(r)
  local why = (r.stderr or ""):gsub("%s+$", "")
  error(why ~= "" and why or ("rexboard exited " .. tostring(r.code or "?")), 0)
end

-- The row number typed so far in the jump mode, per client (ctx.client_id), so two apps attached
-- to one server never type into each other's number; entering and leaving clear it.
local typed = {}

local function client_of(ctx) return (ctx and ctx.client_id) or "" end

local function leave(ctx)
  typed[client_of(ctx)] = nil
  rex.client.queue("client.mode.exit")
end

-- Run one command, then leave the mode; a failure leaves too and shows its reason.
local function board_once(ctx, words, pane)
  local ok, r = pcall(board, ctx, words, pane)
  leave(ctx)
  if not ok then error(r, 0) end
  if not r.ok then board_error(r) end
end

rex.action{
  name = "rb_jump_mode",
  title = "Jump to a Board Row or Mark (rexboard)",
  description = "Digits type the row number the board shows, a letter jumps to that mark, enter runs the number, escape leaves.",
  category = "Session",
  run = function(ctx)
    typed[client_of(ctx)] = nil
    rex.client.queue("client.mode.enter", { name = "jump" })
  end,
}

rex.action{
  name = "rb_mark_mode",
  title = "Mark This Pane With a Letter (rexboard)",
  description = "A letter marks the pane, escape leaves.",
  category = "Session",
  run = function(ctx)
    typed[client_of(ctx)] = nil
    rex.client.queue("client.mode.enter", { name = "mark" })
  end,
}

-- One digit: jump when no longer number could follow (exit 0), wait for the next digit (exit 3).
rex.action{
  name = "rb_row",
  title = "Type a Board Row Digit (rexboard)",
  category = "Session",
  args = { digit = "string" },
  run = function(ctx, args)
    if not tostring(args.digit):match("^%d$") then return leave(ctx) end
    local digits = (typed[client_of(ctx)] or "") .. args.digit
    typed[client_of(ctx)] = digits
    local ok, r = pcall(board, ctx, { "jump", "--shown", digits, "--partial" })
    if ok and r.code == 3 then return end
    leave(ctx)
    if not ok then error(r, 0) end
    if not r.ok then board_error(r) end
  end,
}

rex.action{
  name = "rb_row_enter",
  title = "Jump to the Typed Board Row (rexboard)",
  category = "Session",
  run = function(ctx)
    local digits = typed[client_of(ctx)]
    if not digits then return leave(ctx) end
    board_once(ctx, { "jump", "--shown", digits })
  end,
}

rex.action{
  name = "rb_mark_jump",
  title = "Jump to a Marked Pane (rexboard)",
  category = "Session",
  args = { letter = "string" },
  run = function(ctx, args)
    if not tostring(args.letter):match("^%l$") then return leave(ctx) end
    board_once(ctx, { "jump", "@" .. args.letter })
  end,
}

rex.action{
  name = "rb_mark_set",
  title = "Mark This Pane (rexboard)",
  category = "Session",
  args = { letter = "string" },
  run = function(ctx, args)
    if not tostring(args.letter):match("^%l$") then return leave(ctx) end
    board_once(ctx, { "mark", "set", args.letter }, true)
  end,
}

rex.action{
  name = "rb_leave",
  title = "Leave the Jump or Mark Mode",
  category = "Session",
  run = leave,
}

-- Overlays run on whichever host owns the pane. Rex zooms only the focused
-- block, so a focused popup unzooms the window: one with bounds keeps its size
-- over the unzoomed tabs unless they set fill_zoomed, one without fills the
-- window, and all re-zoom the pane on quit.
local overlay_tail = [=[
if [ -n "$2" ]; then "$REX_BIN_DIR/rex" zoom --on "$1"; else "$REX_BIN_DIR/rex" focus "$1"; fi >/dev/null 2>&1]=]

local function pane_rect(node, block_id)
  if not node then return nil end
  if node.block_id == block_id then return node.rect end
  local s = node.split
  return s and (pane_rect(s.before, block_id) or pane_rect(s.after, block_id))
end

-- Script args: $1 the pane, $2 "1" if it was zoomed, $3 a file holding the
-- pane's text ("" when the overlay must capture it), then the caller's.
-- With no bounds the overlay covers the pane it was opened from, or the window.
local function overlay(ctx, bounds, script, file, ...)
  local function fail(msg)
    if file ~= "" then os.remove(file) end
    error(msg, 0)
  end
  local zoomed, rect, win = "", nil, nil
  local v, verr = rex.session.view{ session_id = ctx.session_id }
  if not v then rex.log("warn", "overlay: zoom state unknown: " .. tostring(verr)) end
  for _, w in ipairs(v and v.windows or {}) do
    if w.zoomed_block_id == ctx.block_id then zoomed = "1" end
    for _, l in ipairs(w.layers or {}) do
      if l.kind == "tiled" and not rect then
        rect = pane_rect(l.layout, ctx.block_id)
        if rect then win = w.window_id end
      end
      -- A popup over a popup traps focus: directional keys cannot leave a floating layer.
      for _, b in ipairs(l.kind == "floating" and l.blocks or {}) do
        if b.block_id == ctx.block_id then fail("already in a popup; close it first") end
      end
    end
  end
  local fill = zoomed == "1" and (not bounds or bounds.fill_zoomed)
  local area = (fill and { 0, 0, 1, 1 }) or (bounds and { bounds[1], bounds[2], bounds[3], bounds[4] })
    or rect or { 0, 0, 1, 1 }
  -- Without window_id the layer goes to the session's active tab, not always the pane's.
  local _, err = rex.session.new_layer{
    window_id = win,
    bounds = area,
    focus = true,
    layout = rex.layout.block{
      flavor = "com.superlogical.terminal.shell",
      options = { shell = "none", command = { "/bin/sh", "-c", script .. "\n" .. overlay_tail, "sh", ctx.block_id, zoomed, file, ... } },
    },
  }
  if err then fail(err) end
end

-- rexboard's whole board over the window (board --once: every key, the card too). A jump moves
-- focus and ends it, so the pane is refocused only on q, esc or a failure, and a failure's reason
-- stays up until enter. On another host's pane the overlay runs there, so it runs this Mac's own
-- board over ssh: the same serve, config, favorites and saved state, jumping through this app.
rex.action{
  name = "agent_pick",
  title = "Pick an Agent (rexboard)",
  category = "Session",
  run = function(ctx)
    if ctx.server and not hosts.self then error("this Mac is not in hosts.json, so a remote pane cannot reach its board", 0) end
    overlay(ctx, { 0.08, 0.08, 0.84, 0.84, fill_zoomed = true }, [=[
e=$(mktemp)
p='PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"'
if [ -n "$5" ]; then ssh -qt -o BatchMode=yes -o ConnectTimeout=5 "$5" "$p exec $4 board --once" 2>"$e"
else eval "export $p"; "$4" board --once 2>"$e"; fi && {
  rm -f "$e"
  [ -z "$2" ] || "$REX_BIN_DIR/rex" do agent_pick_rezoom session="$6" block="$1" >/dev/null 2>&1
  exit 0
}
[ -s "$e" ] && { cat "$e"; printf 'enter closes '; read -r _; }
rm -f "$e"]=], "", rexboard_cli(), ctx.server and hosts.self or "", ctx.session_id)
  end,
}

-- After agent_pick jumps from a zoomed pane (its popup unzoomed the window): a jump inside the
-- window zooms the pane it landed on, any other jump re-zooms the pane it left, keeping focus.
rex.action{
  name = "agent_pick_rezoom",
  title = "Re-zoom After Agent Pick",
  category = "Session",
  args = { session = "string", block = "string" },
  run = function(_, args)
    local s = args.session
    local v, err = rex.session.view{ session_id = s }
    if not v then error(err, 0) end
    local active, origin
    for _, w in ipairs(v.windows or {}) do
      if w.window_id == v.active_window_id then active = w end
      for _, l in ipairs(w.layers or {}) do
        if l.kind == "tiled" and pane_rect(l.layout, args.block) then origin = w end
      end
    end
    if not origin then return end
    local landed = active and active.focused_block_id
    local tiled = false
    for _, l in ipairs(active and active.layers or {}) do
      if l.kind == "tiled" and landed and pane_rect(l.layout, landed) then tiled = true end
    end
    if active == origin and tiled then
      rex.session.zoom_block{ session_id = s, block_id = landed, zoom = true }
      return
    end
    rex.session.zoom_block{ session_id = s, block_id = args.block, zoom = true }
    if tiled then rex.session.focus_block{ session_id = s, block_id = landed } end
  end,
}

-- Reading the pane here saves the overlay a rex CLI launch (~40-90ms). A pane on
-- another host is left to the overlay there, which cannot see a file made here.
local function capture_file(ctx, last_lines)
  if ctx.server then return "" end
  local r = rex.block.call(term, "format", {
    session_id = ctx.session_id, block_id = ctx.block_id, format = "text", trim = true, unwrap = true,
  })
  if not (r and r.content) then return "" end
  -- trim drops blank cells, not spaces a program printed, so strip those too.
  local text = r.content:gsub("[ \t]+\n", "\n"):gsub("[ \t]+$", ""):gsub("\n$", "")
  if last_lines then
    local lines = {}
    for line in (text .. "\n"):gmatch("(.-)\n") do lines[#lines + 1] = line end
    text = table.concat(lines, "\n", math.max(1, #lines - last_lines + 1))
  end
  local path = os.tmpname()
  local f = io.open(path, "w")
  if not f then return "" end
  local ok = f:write(text, "\n")
  f:close()
  if not ok then
    os.remove(path)
    return ""
  end
  return path
end

local copy_script = [=[f=$3; [ -n "$f" ] || f=$(mktemp) || exit
trap 'rm -f "$f"' EXIT HUP INT TERM
PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
if [ -z "$3" ]; then
  text=$("$REX_BIN_DIR/rex" capture -b "$1" --unwrap 2>&1) || set -- "$1" "$2" "" " rex capture failed"
  printf '%s\n' "$text" | sed 's/[[:space:]]*$//' >"$f"
fi
init="${XDG_CONFIG_HOME:-$HOME/.config}/rex/copy-mode.nvim.lua"
if [ -r "$init" ]; then
  REX_COPY_NOTE="$4" REX_COPY_INIT="$init" nvim -i NONE -n -R + -c 'lua dofile(vim.env.REX_COPY_INIT)' "$f"
else
  nvim -i NONE -n -R + -c "let g:clipboard = 'osc52' | set clipboard=unnamedplus nomodifiable" -c "nnoremap q <cmd>qa!<cr>" -c "nnoremap <C-c> <cmd>qa!<cr>" "$f"
fi]=]

rex.action{
  name = "copy_mode",
  title = "Copy Mode",
  description = "Opens the pane's screen and scrollback in Neovim over the pane. y copies, q closes.",
  category = "Pane",
  run = function(ctx)
    -- A full-screen app (Claude Code, nvim, less) draws on the alternate screen,
    -- which has no scrollback, so only what is visible comes back.
    local m = rex.block.call(term, "modes", { block_id = ctx.block_id })
    local note = m and m.screen == "alternate" and " Full-screen app: only the visible screen is here" or ""
    overlay(ctx, nil, copy_script, capture_file(ctx), note)
  end,
}

-- A popup shows the pane below wherever its program paints no background, so
-- fzf paints one (merino-dark's raised surface).
local fingers_script = [=[f=$3; [ -n "$f" ] || f=$(mktemp) || exit
trap 'rm -f "$f"' EXIT HUP INT TERM
PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
export FZF_DEFAULT_OPTS="${FZF_DEFAULT_OPTS:-} --color=bg:#1e2023,bg+:#2b2f34"
if [ -n "$3" ] || text=$("$REX_BIN_DIR/rex" capture -b "$1" --unwrap 2>&1); then
  [ -n "$3" ] || printf '%s\n' "$text" | tail -n 500 >"$f"
  HERDR_FINGERS_TEXT_FILE="$f" HERDR_ACTIVE_PANE_CWD="$4" REX_OPEN_HOST="$5" herdr-fingers || { printf '\nPress Enter to close.'; read -r _; }
else
  printf '%s\n\nPress Enter to close.' "$text"; read -r _
fi]=]

-- Runs on this Mac even for a remote pane: the remote picker reaches it through client.perform.
rex.action{
  name = "open_url",
  title = "Open or Copy a URL on This Mac",
  category = "Pane",
  args = { url = "string", copy = "boolean?" },
  run = function(_, args)
    local argv = args.copy and { "pbcopy" } or { "open", args.url }
    local r, err = rex.exec(argv, { env = env, stdin = args.copy and args.url or nil, timeout = 10 })
    if not r then error(err, 0) end
    if not r.ok then error(r.stderr, 0) end
  end,
}

-- Herdr's prefix+space picker on the pane's latest 500 lines, newest first:
-- Enter opens, Ctrl-Y copies, Ctrl-E edits.
-- On another host's pane, URLs open and copies land on this Mac (open_url, via rex -S).
rex.action{
  name = "fingers",
  title = "Pick a URL or Path",
  category = "Pane",
  run = function(ctx)
    local ok, dir = pcall(pane_dir, ctx.block_id)
    overlay(ctx, { 0.1, 0.1, 0.8, 0.8 }, fingers_script, capture_file(ctx, 500), ok and dir or "",
      ctx.server and hosts.self or "")
  end,
}

-- Each local session as "id<TAB>label<TAB>dir<TAB>current", its dir from the first tab's
-- focused pane, so the picker can match projects to sessions without a CLI call per session.
local function session_list_file(ctx)
  attach_all()
  local rows = {}
  for _, s in ipairs(sessions()) do
    local v = rex.session.view{ session_id = s.session_id }
    local w = (v and v.windows or {})[1]
    local ok, dir = false, nil
    if w and w.focused_block_id then ok, dir = pcall(pane_dir, w.focused_block_id, s.session_id) end
    local label = (s.label or ""):gsub("[\t\r\n]", " ")
    rows[#rows + 1] = table.concat({ s.session_id, label, ok and dir or "", s.session_id == ctx.session_id and "1" or "" }, "\t")
  end
  local path = os.tmpname()
  local f = io.open(path, "w")
  if not f then error("cannot write the session list", 0) end
  f:write(table.concat(rows, "\n"), "\n")
  f:close()
  return path
end

-- tmux-sessionizer for Rex: a session, or a project folder that gets one, in a floating pane.
rex.action{
  name = "project_pick",
  title = "Pick a Session or Project",
  description = "Switches to a session, or opens a project folder in a new one, reusing a session already in it.",
  category = "Session",
  run = function(ctx)
    if ctx.server then error("Switch to a local session to pick a project on this Mac.", 0) end
    overlay(ctx, { 0.15, 0.12, 0.7, 0.76 }, [=[
trap 'rm -f "$3"' EXIT
PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
rex-project-picker --sessions "$3" --client "$4"
code=$?
[ "$code" = 0 ] && exit 0
if [ "$code" != 130 ]; then printf '\nPress Enter to close.'; read -r _; fi]=], session_list_file(ctx), ctx.client_id or "")
  end,
}

-- ponytail: repo:branch label only; herdr-pane-rename's LLM naming not ported.
rex.action{
  name = "pane_label",
  title = "Label Pane from Repo and Branch",
  category = "Pane",
  run = function(ctx)
    local dir = pane_dir(ctx.block_id)
    local root = git(dir, "rev-parse", "--show-toplevel")
    local label = basename(dir)
    if root then
      local branch = git(dir, "symbolic-ref", "--quiet", "--short", "HEAD") or git(dir, "rev-parse", "--short", "HEAD")
      label = basename(root) .. (branch and (":" .. branch) or "")
    end
    local _, err = rex.session.set_block_label{ block_id = ctx.block_id, label = label }
    if err then error(err, 0) end
  end,
}

rex.action{
  name = "open_pr",
  title = "Open Pull Requests",
  description = "Opens the repo's pull request list on GitHub.",
  category = "Pane",
  run = function(ctx)
    local root = git(pane_dir(ctx.block_id), "rev-parse", "--show-toplevel")
    if not root then error("no git project in this pane", 0) end
    local r, err = rex.exec({ "gh", "pr", "list", "--web" }, { cwd = root, env = env, timeout = 10 })
    if not r then error(err, 0) end
    if not r.ok then error(r.stderr, 0) end
  end,
}

-- A program on another host can't read this Mac's clipboard, so ctrl+v there streams a
-- clipboard image over ssh (the host's label is its ssh alias) and pastes the remote path,
-- like Herdr's remote_image_paste. A local pane, or a clipboard without an image, gets ctrl+v.
-- Exit 3: no image on the clipboard.
local upload_script = [=[img=$(mktemp) || exit
trap 'rm -f "$img"' EXIT
pngpaste "$img" >/dev/null 2>&1 || exit 3
ssh -o BatchMode=yes -o ConnectTimeout=5 "$1" "mkdir -p /tmp/rex-images && cat > '$2'" <"$img"]=]

rex.action{
  name = "image_paste",
  title = "Paste Clipboard Image",
  description = "On another host's pane, copies the clipboard image to its /tmp/rex-images and pastes the path.",
  category = "Pane",
  run = function(ctx)
    local function passthrough() rex.client.queue("pane.send_key", { key = "ctrl+v" }) end
    if not ctx.server then return passthrough() end
    local path = os.date("/tmp/rex-images/%Y%m%d-%H%M%S-") .. math.random(1000, 9999) .. ".png"
    local r, err = rex.exec({ "/bin/sh", "-c", upload_script, "sh", ctx.server, path }, { env = env, timeout = 30 })
    if not r then error(err, 0) end
    if r.code == 3 then return passthrough() end
    if not r.ok then error("image to " .. ctx.server .. ": " .. (r.stderr ~= "" and r.stderr or "ssh failed"), 0) end
    local m = rex.block.call(term, "modes", { block_id = ctx.block_id })
    local bracketed = false
    for _, mode in ipairs(m and m.modes or {}) do
      if mode.name == "bracketed_paste" then bracketed = mode.set end
    end
    local _, werr = rex.block.call(term, "write", {
      block_id = ctx.block_id,
      data = bracketed and ("\27[200~" .. path .. "\27[201~") or path,
    })
    if werr then error(werr, 0) end
  end,
}
