--!nonstrict
local common = require("./lib/common.luau")

local function render()
  local s = common.snapshot()
  barWidget.setVisible(s.connected == true or s.running == true or s.overdue == true or s.phase == "error")
  barWidget.setGlyph("database")
  barWidget.setGlyphColor(common.color(s))
  barWidget.setColor(common.color(s))
  local text = ""
  if s.running then
    local percent = common.percent(s)
    text = percent and ("Backup " .. percent) or common.title(s)
  elseif s.overdue or s.phase == "error" then
    text = "Backup !"
  end
  barWidget.setText(text)
  local title = s.overdue and s.result == "ok" and noctalia.tr("overdue") or common.title(s)
  local tooltip = {{noctalia.tr("title"), title}}
  local last = common.last(s)
  if last then table.insert(tooltip, {noctalia.tr("last"), last}) end
  barWidget.setTooltip(tooltip)
end

function update()
  render()
end

function onClick()
  noctalia.togglePanel(common.PANEL)
end

common.watch(render)
render()
