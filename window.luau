local tern = require("tern")
local profiles = require("./profiles")
local ssh = require("./ssh")
local t = tern.i18n.t
local mountId = "manager"
local selectedFormFields = {
    name=true, host=true, port=true, user=true, group=true, identity=true, jump=true, bastion=true,
}
local model
local results, running = {}, {}

local function language()
    return tern.i18n.locale():lower():match("^zh") and "zh" or "en"
end

local function desktop()
    local os = tern.runtime.os
    return os == "macos" or os == "linux" or os == "windows"
end

local function shortcut()
    return tern.runtime.os == "macos" and "⌃⌘J" or "Ctrl+Alt+J"
end

local function copy(row)
    local out = {}
    for k, v in pairs(row) do out[k] = v end
    return out
end

local function sortProfiles(list)
    table.sort(list, function(a, b)
        local ga, gb = a.group:lower(), b.group:lower()
        if ga ~= gb then return ga < gb end
        local na, nb = a.name:lower(), b.name:lower()
        if na ~= nb then return na < nb end
        return a.id < b.id
    end)
    return list
end

local function address(p)
    local host = p.host:find(":", 1, true) and ("[" .. p.host .. "]") or p.host
    return (p.user ~= "" and p.user .. "@" or "") .. host .. ":" .. tostring(p.port)
end

local function paint()
    if model then
        model.locale = language()
        model.results = results
        tern.ui.update(mountId, model)
    end
end

local function closeManager()
    if model then
        model = nil
        tern.ui.unmount(mountId)
    end
end

local function notice(cx, key, tone, args)
    local msg = t(key, args)
    if model then
        model.notice = {text=msg, tone=tone}
        paint()
    else
        cx:toast(tone == "error" and "error" or tone == "success" and "success" or "info", msg)
    end
end

local function load(cx)
    local ok, list, err = pcall(profiles.load)
    if not ok or not list then
        notice(cx, ok and err or "storage_error", "error")
        return nil
    end
    return sortProfiles(list)
end

local function refresh(cx)
    local list = load(cx)
    if not list then return false end
    if model then
        model.profiles = tern.json.array(list)
        if not profiles.find(list, model.selected) then model.selected = list[1] and list[1].id or "" end
        paint()
    end
    return true
end

local function freshProfile(cx, id)
    local list = load(cx)
    if not list then return nil end
    local p = profiles.find(list, id)
    if not p then notice(cx, "profile_missing", "error"); return nil end
    return list, p
end

local function prepare(cx, list, p, testing)
    local ok, launch, err = pcall(ssh.prepare, list, p.id, testing)
    if not ok or not launch then
        notice(cx, ok and err or "config_error", "error")
        return nil
    end
    return launch
end

-- hosts:terminal returns a pane ID. Name the tab containing that exact
-- pane, even if the user changes focus while it is being created.
local function nameConnectionTab(cx, pane, name, retries)
    local tabId = cx.session:tab_of(pane)
    if tabId then
        for _, tab in ipairs(cx.session:tabs()) do
            if tab.id == tabId then
                if tab.panes == 1 and (not tab.name or tab.name == "") then
                    cx.layout:name_tab(tabId, name)
                end
                return
            end
        end
    end
    if retries > 0 then
        tern.timer(100, function(n)
            if n and not pcall(nameConnectionTab, n, pane, name, retries - 1) then
                n:toast("warning", t("tab_name_failed"))
            end
        end)
    elseif cx.session:pane(pane) then
        cx:toast("warning", t("tab_name_failed"))
    end
end

local function connect(cx, id)
    local list, p = freshProfile(cx, id)
    if not list then return end
    local launch = prepare(cx, list, p, false)
    if not launch then return end
    -- A Tern Remote window may point at another machine. Always launch
    -- ordinary SSH on the local computer holding the profiles and keys.
    local ok, pane = pcall(function()
        return cx.hosts:terminal("local", {command=launch.command})
    end)
    if not ok or not pane then notice(cx, "connect_failed", "error"); return end
    local named = pcall(nameConnectionTab, cx, pane, p.name, 8)
    if not named then cx:toast("warning", t("tab_name_failed")) end
    closeManager()
    local saved, record = pcall(profiles.touch, p.id)
    if not saved or not record then cx:toast("warning", t("recent_failed")) end
end

local function classify(result)
    if result.status == 0 then return "test_ok", "ok" end
    if result.timed_out then return "test_timeout", "error" end
    local stderr = (result.stderr or ""):lower()
    if stderr:find("remote host identification has changed", 1, true)
        or stderr:find("host key has changed", 1, true) then
        return "test_host_changed", "error"
    end
    if stderr:find("host key verification failed", 1, true)
        or stderr:find("strict checking", 1, true) then
        return "test_host_key", "error"
    end
    if stderr:find("permission denied", 1, true)
        or stderr:find("authentication failed", 1, true)
        or stderr:find("authentication methods", 1, true) then
        return "test_auth", "error"
    end
    if stderr:find("timed out", 1, true) or stderr:find("timeout", 1, true) then
        return "test_timeout", "error"
    end
    if stderr:find("could not resolve hostname", 1, true)
        or stderr:find("name or service not known", 1, true) then
        return "test_dns", "error"
    end
    if stderr:find("connection refused", 1, true)
        or stderr:find("no route to host", 1, true)
        or stderr:find("network is unreachable", 1, true) then
        return "test_network", "error"
    end
    return "test_failed", "error"
end

local function test(cx, id)
    if running[id] then
        if not running[id].valid then notice(cx, "test_busy", "error") end
        return
    end
    local count = 0
    for _ in pairs(running) do count = count + 1 end
    if count >= 4 then notice(cx, "test_busy", "error"); return end
    local list, p = freshProfile(cx, id)
    if not list then return end
    local launch = prepare(cx, list, p, true)
    if not launch then return end
    local token = {valid=true}
    running[id] = token
    results[id] = {state="running", message=t("testing")}
    if model then model.notice = nil; paint() end
    local started = tern.now()
    local ok = pcall(tern.process.run, launch.argv, {timeout_ms=launch.timeout_ms or 20000}, function(result)
        if running[id] ~= token then return end
        running[id] = nil
        if not token.valid then return end
        local key, state = classify(result)
        results[id] = {state=state, message=t(key), elapsed=math.max(0, (tern.now()-started)/1000)}
        paint()
    end)
    if not ok then
        running[id] = nil
        results[id] = {state="error", message=t("test_start_failed")}
        paint()
    end
end

local function emptyForm()
    return {id="", name="", host="", port="22", user="", group="", identity="", jump="", bastion=false}
end

local function clearTests()
    -- An edit can change another host's jump chain. Keep no stale result
    -- attached to a changed profile or its dependencies.
    results = {}
    for _, token in pairs(running) do token.valid = false end
end

local function event(ev, cx)
    if not model or ev.ev ~= "action" then return end
    local op, value = ev.key, ev.value or ""
    if type(op) ~= "string" or type(value) ~= "string" then return end
    if op == "close" then closeManager(); return end
    if op == "connect" then connect(cx, value); return end
    if op == "test" then test(cx, value); return end
    if op == "search" then
        if #value > 1024 then return end
        model.query = value
    elseif op == "select" then
        if profiles.find(model.profiles, value) then
            model.selected, model.confirmDelete, model.notice = value, nil, nil
        end
    elseif op == "add" then
        model.form = emptyForm()
        model.notice, model.confirmDelete = nil, nil
    elseif op == "edit" then
        local list, p = freshProfile(cx, value)
        if not list then return end
        model.form = copy(p)
        model.form.port = tostring(p.port)
        model.selected, model.notice, model.confirmDelete = p.id, nil, nil
    elseif op:sub(1, 6) == "field:" and model.form then
        local field = op:sub(7)
        if not selectedFormFields[field] then return end
        if field == "bastion" then
            model.form[field] = value == "1"
        else
            model.form[field] = value
        end
        model.notice = nil
    elseif op == "save" and model.form then
        local ok, record, err = pcall(profiles.save, model.form)
        if not ok or not record then notice(cx, ok and err or "storage_error", "error"); return end
        clearTests()
        model.form, model.confirmDelete, model.selected, model.query = nil, nil, record.id, ""
        model.notice = {text=t("saved"), tone="success"}
        refresh(cx)
        return
    elseif op == "cancel" then
        model.form, model.notice = nil, nil
    elseif op == "delete" then
        if profiles.find(model.profiles, value) then
            model.confirmDelete, model.notice = value, nil
        end
    elseif op == "cancelDelete" then
        model.confirmDelete = nil
    elseif op == "deleteConfirm" and model.confirmDelete == value then
        local ok, removed, err = pcall(profiles.delete, value)
        model.confirmDelete = nil
        if not ok or not removed then notice(cx, ok and err or "storage_error", "error"); return end
        clearTests()
        if model.form and model.form.id == value then model.form = nil end
        model.notice = {text=t("deleted"), tone="success"}
        refresh(cx)
        return
    else
        return
    end
    paint()
end

local function openManager(cx)
    if model then paint(); return end
    local list = load(cx)
    if not list then return end
    local recent = list[1]
    for _, p in ipairs(list) do
        if (p.lastUsed or 0) > ((recent and recent.lastUsed) or 0) then recent = p end
    end
    model = {
        locale=language(), shortcut=shortcut(), profiles=tern.json.array(list), query="",
        selected=recent and recent.id or "", results=results,
    }
    local ok = pcall(tern.ui.mount, mountId, {
        slot="overlay.modal", model=model,
        event=event,
        closed=function(reason, _, n)
            model = nil
            if reason == "failed" and n then n:toast("error", t("ui_failed")) end
        end,
    })
    if not ok then model=nil; cx:toast("error", t("ui_failed")) end
end

local function openPicker(cx)
    local list = load(cx)
    if not list then return end
    if #list == 0 then openManager(cx); return end
    local recent, items = {}, {}
    for _, p in ipairs(list) do
        if (p.lastUsed or 0) > 0 then table.insert(recent, p) end
    end
    table.sort(recent, function(a,b) return a.lastUsed > b.lastUsed end)
    local function row(p, group)
        local route = p.jump ~= "" and profiles.find(list, p.jump) or nil
        return {
            id=p.id, label=p.name .. " · " .. address(p) .. (p.group ~= "" and " · " .. p.group or ""),
            detail=route and t("via", {name=route.name}) or t("direct"),
            group=group, icon=p.bastion and "shield" or "server",
        }
    end
    for i=1, math.min(5, #recent) do table.insert(items, row(recent[i], t("recent"))) end
    for _, p in ipairs(list) do table.insert(items, row(p, p.group ~= "" and p.group or t("ungrouped"))) end
    table.insert(items, {manage=true, label=t("manage"), icon="settings", group=t("actions")})
    cx:pick({items=items, placeholder=t("picker_placeholder"), icon="server", action=t("connect")}):next(
        function(item, _, n)
            if not item or not n then return end
            if item.manage then openManager(n) else connect(n, item.id) end
        end
    )
end

local function register()
    tern.command({
        id="manage", title=t("manage"), description=t("manage_description"), icon="server",
        keys={tern.runtime.os == "macos" and "ctrl+cmd+j" or "ctrl+alt+j"},
        available=desktop, run=openManager,
    })
    tern.command({
        id="quick", title=t("quick"), description=t("quick_description"), icon="plug",
        available=desktop, run=openPicker,
    })
    tern.chrome.status(function()
        if not desktop() then return nil end
        return {{text=t("widget"), icon="server", command="plugin.tern-ssh-hosts.manage"}}
    end)
end

local lastLocale
local function sync()
    local l = language()
    if l == lastLocale then return end
    lastLocale = l
    register()
    paint()
end
sync()
tern.on("window_start", sync)
tern.on("focus", sync)
tern.on("unload", function()
    closeManager()
end)
