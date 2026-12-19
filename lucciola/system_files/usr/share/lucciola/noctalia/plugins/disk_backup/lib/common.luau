--!nonstrict
local M = {DATA="disk_backup.data", REQUEST="disk_backup.request", PANEL="lucciola/disk_backup:panel"}

function M.snapshot()
  local raw = noctalia.state.get(M.DATA)
  if not raw or raw == "" then return {} end
  local ok, s = pcall(noctalia.json.decode, raw)
  if ok and type(s) == "table" then return s end
  return {phase="error", result="error", overdue=true}
end

function M.positive(value)
  return type(value) == "number" and value > 0
end

function M.title(s)
  if s.running then return noctalia.tr(s.phase) end
  if s.result == "ok" then return noctalia.tr("done") end
  if s.result == "partial" or s.result == "stopped" or s.result == "error" then
    return noctalia.tr(s.result)
  end
  return noctalia.tr("idle")
end

function M.color(s)
  if s.running then return "primary" end
  if s.overdue or s.phase == "error" then return "error" end
  return "on_surface_variant"
end

function M.percent(s)
  if s.running and s.phase == "backup" and M.positive(s.percent) then
    return s.percent < 1 and "<1%" or string.format("%d%%", math.floor(s.percent))
  end
end

-- Compare local calendar dates at noon, even across a daylight saving change.
local function noon(time)
  local d = os.date("*t", time)
  return os.time({year=d.year, month=d.month, day=d.day, hour=12})
end

function M.last(s)
  if not M.positive(s.last_success) then return nil end
  local days = math.floor((noon(os.time()) - noon(s.last_success)) / 86400 + 0.5)
  if days <= 0 then return noctalia.tr("today") end
  if days == 1 then return noctalia.tr("yesterday") end
  return noctalia.tr("days", {count=tostring(days)})
end

function M.watch(fn)
  noctalia.state.watch(M.DATA, function() fn() end)
end

return M
