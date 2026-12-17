--!nonstrict
local common = require("./lib/common.luau")
local tool = noctalia.expandPath("~/.local/bin/backup-disco")
local actions = {start=true, stop=true, keep=true, eject=true, log=true}
local reading, busy = nil, false

local function refresh()
  if busy or reading then return end
  if not noctalia.fileExists(tool) then
    noctalia.state.set(common.DATA, "")
    return
  end
  local id = {}
  reading = id
  local function done(r)
    if reading ~= id then return end
    reading = nil
    local raw = r and r.exitCode == 0 and r.stdout or ""
    if raw == "" then
      raw = noctalia.json.encode({phase="error", result="error", overdue=true})
    end
    if noctalia.state.get(common.DATA) ~= raw then noctalia.state.set(common.DATA, raw) end
    local s = common.snapshot()
    noctalia.setUpdateInterval(s.running and 3000 or 10000)
  end
  if not noctalia.runAsync({tool, "--status"}, done, 5000) then done(nil) end
end

noctalia.state.watch(common.REQUEST, function(name)
  if busy or not actions[name] then return end
  noctalia.state.set(common.REQUEST, "")
  reading = nil
  busy = true
  local function done(r)
    busy = false
    if not r or r.timedOut or r.exitCode ~= 0 then
      noctalia.notifyError(noctalia.tr("title"), noctalia.tr("failed"))
    end
    refresh()
  end
  if not noctalia.runAsync({tool, "--" .. name}, done, 60000) then done(nil) end
end)

function update()
  refresh()
end

function onIpc(event)
  if event == "refresh" then refresh() end
end

noctalia.setUpdateInterval(3000)
refresh()
