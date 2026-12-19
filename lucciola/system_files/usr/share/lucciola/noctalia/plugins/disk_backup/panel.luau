--!nonstrict
local common = require("./lib/common.luau")
local positive = common.positive

local function button(action, label, variant, enabled)
  return ui.button({text=noctalia.tr(label), variant=variant, enabled=enabled, controlSize="sm",
    onClick=function() noctalia.state.set(common.REQUEST, action) end})
end

local function line(rows, name, value, color)
  if not value then return end
  table.insert(rows, ui.row({align="center", gap=8}, {
    ui.label({text=noctalia.tr(name), color="on_surface_variant", fontSize=13, flexGrow=1}),
    ui.label({text=value, fontSize=13, color=color}),
  }))
end

local function duration(seconds)
  local h, m, s = math.floor(seconds/3600), math.floor(seconds/60)%60, math.floor(seconds)%60
  local parts = {}
  if h > 0 then table.insert(parts, h .. " h") end
  if m > 0 then table.insert(parts, m .. " min") end
  if s > 0 then table.insert(parts, s .. " s") end
  return table.concat(parts, " ")
end

local function size(bytes)
  for _, unit in ipairs({"B", "KiB", "MiB", "GiB", "TiB"}) do
    if bytes < 1024 or unit == "TiB" then
      local rounded = string.format(unit == "TiB" and "%.2f" or "%.1f", bytes)
      return rounded:gsub("0+$", ""):gsub("%.$", "") .. " " .. unit
    end
    bytes /= 1024
  end
end

local function count(done, total, format)
  if not positive(done) then return nil end
  if not positive(total) then return format(done) end
  return format(done) .. " / " .. format(total)
end

local function progress(rows, s)
  local copying = s.phase == "backup"
  if copying then
    line(rows, "files", count(s.files_done, s.total_files, tostring))
    line(rows, "bytes", count(s.bytes_done, s.total_bytes, size))
  end
  local start = positive(s.started) and os.date("%H:%M", s.started)
  local eta = copying and positive(s.eta) and duration(s.eta)
  if start and eta then
    line(rows, "times", start .. "  ·  " .. eta)
  elseif start then
    line(rows, "started", start)
  elseif eta then
    line(rows, "remaining", eta)
  end
end

local function summary(rows, s)
  local finish = s.finished
  -- Migrated records only have a success timestamp.
  if not positive(finish) and s.result == "ok" then finish = s.last_success end
  if positive(finish) then
    line(rows, "finished", os.date("%d/%m/%Y %H:%M", finish))
    if positive(s.started) and finish > s.started then
      line(rows, "duration", duration(finish - s.started))
    end
  elseif positive(s.started) then
    line(rows, "started", os.date("%d/%m/%Y %H:%M", s.started))
  end
  if positive(s.added) then line(rows, "added", size(s.added)) end
end

local function render()
  local s = common.snapshot()
  local active = s.running == true
  local ready = s.connected == true and not active
  local header = {
    ui.glyph({name="database", size=22, color=common.color(s)}),
    ui.label({text=noctalia.tr("title"), fontSize=17, fontWeight="bold", flexGrow=1}),
  }
  if s.connected == false and not active then
    table.insert(header, ui.label({text=noctalia.tr("offline"), fontSize=12}))
  end

  local heading = {
    ui.label({text=common.title(s), flexGrow=1, fontSize=15, fontWeight="bold",
      color=s.result == "ok" and "on_surface" or common.color(s)}),
  }
  local percent = common.percent(s)
  if percent then
    table.insert(heading, ui.label({text=percent, fontSize=19, color=common.color(s), fontWeight="bold"}))
  end
  local rows = {ui.row({gap=10, align="center"}, heading)}
  if active then progress(rows, s) else summary(rows, s) end

  local body = {
    ui.row({align="center", gap=10}, header),
    ui.column({gap=9, padding=12, radius=12, fill="surface_container/0.55"}, rows),
  }
  line(body, "last", common.last(s), s.overdue and "error" or nil)
  if type(s.keep) == "boolean" then
    table.insert(body, ui.row({align="center", gap=10}, {
      ui.label({text=noctalia.tr("keep"), flexGrow=1, fontSize=13}),
      button("keep", s.keep and "yes" or "no", s.keep and "primary" or "outline", s.phase ~= "closing"),
    }))
  end
  local actions = {}
  if s.result and s.result ~= "none" then table.insert(actions, button("log", "log", "outline", true)) end
  table.insert(actions, button("eject", "eject", "outline", ready))
  table.insert(actions, active and button("stop", "stop", "destructive", s.phase ~= "closing")
    or button("start", "start", "primary", ready))
  table.insert(body, ui.row({gap=8, justify="end"}, actions))
  panel.render(ui.column({gap=12, padding=16}, body))
end

function onOpen(_context)
  render()
end

common.watch(render)
render()
