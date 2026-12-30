local tern = require("tern")
local profiles = require("./profiles")
local ssh = require("./ssh")
local askpass = require("./askpass")
local t = tern.i18n.t
local mountId = "manager"
local selectedFormFields = {
    name=true, host=true, port=true, user=true, group=true, identity=true,
    jump=true, bastion=true, multiplex=true, password=true, clearPassword=true,
    production=true, askPolicy=true,
}
local model
local results, running, connecting = {}, {}, {}
local activeRunDirs, ensuredMuxDirs = {}, {}
local saving = false
local ASKPASS_CONNECT_TTL_MS = 120000

local function language()
    return tern.i18n.locale():lower():match("^zh") and "zh" or "en"
end

local function desktop()
    local osName = tern.runtime.os
    return osName == "macos" or osName == "linux" or osName == "windows"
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

local function trackRunDir(runDir)
    if type(runDir) == "string" and runDir ~= "" then
        activeRunDirs[runDir] = true
    end
end

local function releaseRunDir(runDir)
    if type(runDir) == "string" and runDir ~= "" then
        activeRunDirs[runDir] = nil
        askpass.cleanup(runDir)
    end
end

local function cleanupAllRunDirs()
    local dirs = {}
    for dir in pairs(activeRunDirs) do table.insert(dirs, dir) end
    for _, dir in ipairs(dirs) do releaseRunDir(dir) end
end

local function paint()
    if model then
        model.locale = language()
        model.results = results
        model.saving = saving
        model.platform = tern.runtime.os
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
    elseif cx then
        cx:toast(tone == "error" and "error" or tone == "success" and "success" or tone == "warning" and "warning" or "info", msg)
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

local function prepare(cx, list, p, testing, opts)
    local ok, launch, err = pcall(ssh.prepare, list, p.id, testing, opts)
    if not ok or not launch then
        notice(cx, ok and err or "config_error", "error")
        return nil
    end
    return launch
end

local function chainHasSavedPassword(chain)
    for _, hop in ipairs(chain or {}) do
        if hop.hasPassword == true then return true end
    end
    return false
end

local function collectChainPasswords(chain, cb)
    local targets = {}
    for _, hop in ipairs(chain or {}) do
        if hop.hasPassword == true then
            table.insert(targets, hop)
        end
    end
    if #targets == 0 then
        cb({}, nil, nil)
        return
    end
    if not tern.secrets or type(tern.secrets.get) ~= "function" then
        cb(nil, "secret_unavailable", nil)
        return
    end
    local passwords = {}
    local pending = #targets
    local done = false
    local lastCx = nil
    for _, hop in ipairs(targets) do
        local key, keyErr = askpass.secretKey(hop.id)
        if not key then
            if not done then
                done = true
                cb(nil, keyErr or "secret_read_failed", nil)
            end
            return
        end
        local ok, awaitable = pcall(tern.secrets.get, key)
        if not ok or not awaitable then
            if not done then
                done = true
                cb(nil, "secret_read_failed", nil)
            end
            return
        end
        awaitable:next(function(val, err, ncx)
            if done then return end
            if ncx then lastCx = ncx end
            if err then
                done = true
                cb(nil, "secret_read_failed", lastCx)
                return
            end
            if type(val) == "string" and val ~= "" then
                passwords[hop.id] = val
            end
            pending = pending - 1
            if pending == 0 then
                done = true
                cb(passwords, nil, lastCx)
            end
        end)
    end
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

-- Ask checks this local hint against its source pane's live ssh argv. Publish
-- only the labels and defaults of this connection, never the profile itself.
local function hintPath(pane)
    return tern.plugin.data .. "/ask-pane-" .. string.format("%.0f", pane) .. ".json"
end

local function publishHint(pane, launch)
    local names = {}
    for i = #launch.chain, 1, -1 do table.insert(names, launch.chain[i].name) end
    local p = launch.chain[1]
    local hint = {
        version=1, pane=pane, alias=launch.alias, config=launch.path:gsub("\\", "/"):match("([^/]+)$"),
        route=tern.json.array(names), production=p.production, policy=p.askPolicy,
    }
    tern.fs.write(hintPath(pane), tern.json.encode(hint))
end

local function finishConnect(cx, p, launch, runDir)
    -- A Tern Remote window may point at another machine. Always launch
    -- ordinary SSH on the local computer holding the profiles and keys.
    local ok, pane = pcall(function()
        return cx.hosts:terminal("local", {command=launch.command})
    end)
    if not ok or not pane then
        releaseRunDir(runDir)
        notice(cx, "connect_failed", "error")
        return
    end
    if runDir then
        pcall(tern.timer, ASKPASS_CONNECT_TTL_MS, function()
            releaseRunDir(runDir)
        end)
    end
    if not pcall(publishHint, pane, launch) then cx:toast("warning", t("hint_failed")) end
    local named = pcall(nameConnectionTab, cx, pane, p.name, 8)
    if not named then cx:toast("warning", t("tab_name_failed")) end
    closeManager()
    local saved, record = pcall(profiles.touch, p.id)
    if not saved or not record then cx:toast("warning", t("recent_failed")) end
end

local function connect(cx, id)
    if connecting[id] then return end
    local list, p = freshProfile(cx, id)
    if not list then return end
    local chain, chainErr = profiles.chain(list, p.id)
    if not chain then notice(cx, chainErr or "config_error", "error"); return end

    if not ssh.supportsAskpass() then
        local launch = prepare(cx, list, p, false)
        if not launch then return end
        if chainHasSavedPassword(chain) then
            cx:toast("info", t("windows_password_interactive"))
        end
        finishConnect(cx, p, launch, nil)
        return
    end

    local needsMux = false
    for _, hop in ipairs(chain) do
        if hop.multiplex ~= false then needsMux = true; break end
    end
    local hasSaved = chainHasSavedPassword(chain)
    local baseDir = (hasSaved or needsMux) and askpass.controlBaseDir(tern.plugin and tern.plugin.data, tern.runtime.os) or nil
    local muxReady = baseDir and ensuredMuxDirs[baseDir] and tern.fs and tern.fs.exists and tern.fs.exists(baseDir)

    if not hasSaved and (not needsMux or not baseDir or muxReady) then
        local launch = prepare(cx, list, p, false)
        if not launch then return end
        finishConnect(cx, p, launch, nil)
        return
    end

    connecting[id] = true
    collectChainPasswords(chain, function(passwords, secErr, ncx)
        local activeCx = ncx or cx
        if secErr then
            connecting[id] = nil
            notice(activeCx, secErr, "error")
            return
        end
        local hasPw = askpass.hasPasswords(passwords)
        if not hasPw and (not needsMux or not baseDir or muxReady) then
            connecting[id] = nil
            local launch = prepare(activeCx, list, p, false)
            if not launch then return end
            finishConnect(activeCx, p, launch, nil)
            return
        end
        if not baseDir then
            connecting[id] = nil
            notice(activeCx, "config_error", "error")
            return
        end
        askpass.prepareRuntime({
            baseDir = baseDir,
            chain = chain,
            passwords = passwords,
            mode = "connect",
        }, function(rt, rtErr, rcx)
            connecting[id] = nil
            local runCx = rcx or activeCx
            if rtErr or not rt then
                notice(runCx, rtErr or "config_error", "error")
                return
            end
            ensuredMuxDirs[baseDir] = true
            if rt.runDir then trackRunDir(rt.runDir) end
            local launch = prepare(runCx, list, p, false, {askpassPath = rt.askpassPath})
            if not launch then
                releaseRunDir(rt.runDir)
                return
            end
            finishConnect(runCx, p, launch, rt.runDir)
        end)
    end)
end

local function classify(result, usedPassword)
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
        return usedPassword and "test_auth_password" or "test_auth", "error"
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
    local chain, chainErr = profiles.chain(list, p.id)
    if not chain then notice(cx, chainErr or "config_error", "error"); return end

    local token = {valid=true}
    running[id] = token
    results[id] = {state="running", message=t("testing")}
    if model then model.notice = nil; paint() end
    local started = tern.now()

    local function runProcess(launch, runDir, usedPassword)
        if running[id] ~= token or not token.valid then
            releaseRunDir(runDir)
            if running[id] == token then running[id] = nil end
            return
        end
        local procOpts = {timeout_ms=launch.timeout_ms or 20000}
        if launch.env then procOpts.env = launch.env end
        local ok = pcall(tern.process.run, launch.argv, procOpts, function(result)
            releaseRunDir(runDir)
            if running[id] ~= token then return end
            running[id] = nil
            if not token.valid then return end
            local key, state = classify(result, usedPassword)
            results[id] = {state=state, message=t(key), elapsed=math.max(0, (tern.now()-started)/1000)}
            paint()
        end)
        if not ok then
            releaseRunDir(runDir)
            if running[id] == token then running[id] = nil end
            if token.valid then
                results[id] = {state="error", message=t("test_start_failed")}
                paint()
            end
        end
    end

    if not ssh.supportsAskpass() or not chainHasSavedPassword(chain) then
        local launch = prepare(cx, list, p, true)
        if not launch then
            running[id] = nil
            results[id] = nil
            paint()
            return
        end
        runProcess(launch, nil, false)
        return
    end

    collectChainPasswords(chain, function(passwords, secErr, ncx)
        local activeCx = ncx or cx
        if running[id] ~= token or not token.valid then
            if running[id] == token then running[id] = nil end
            return
        end
        if secErr then
            running[id] = nil
            results[id] = {state="error", message=t(secErr)}
            paint()
            return
        end
        if not askpass.hasPasswords(passwords) then
            local launch = prepare(activeCx, list, p, true)
            if not launch then
                running[id] = nil
                results[id] = nil
                paint()
                return
            end
            runProcess(launch, nil, false)
            return
        end
        local passwordHops = {}
        for hopId, pw in pairs(passwords) do
            if type(pw) == "string" and pw ~= "" then passwordHops[hopId] = true end
        end
        local baseDir = askpass.controlBaseDir(tern.plugin and tern.plugin.data, tern.runtime.os)
        if not baseDir then
            running[id] = nil
            results[id] = {state="error", message=t("config_error")}
            paint()
            return
        end
        askpass.prepareRuntime({
            baseDir = baseDir,
            chain = chain,
            passwords = passwords,
            mode = "test",
        }, function(rt, rtErr, rcx)
            local runCx = rcx or activeCx
            if rt and rt.runDir then trackRunDir(rt.runDir) end
            if running[id] ~= token or not token.valid then
                if rt and rt.runDir then releaseRunDir(rt.runDir) end
                if running[id] == token then running[id] = nil end
                return
            end
            if rtErr or not rt then
                running[id] = nil
                results[id] = {state="error", message=t(rtErr or "config_error")}
                paint()
                return
            end
            local launch = prepare(runCx, list, p, true, {
                askpassPath = rt.askpassPath,
                passwordHops = passwordHops,
            })
            if not launch then
                releaseRunDir(rt.runDir)
                running[id] = nil
                results[id] = nil
                paint()
                return
            end
            runProcess(launch, rt.runDir, true)
        end)
    end)
end

local function emptyForm()
    return {
        id="", name="", host="", port="22", user="", group="", identity="",
        jump="", bastion=false, multiplex=true, hasPassword=false,
        production=false, askPolicy="ask",
        password="", clearPassword=false,
    }
end

local function clearTests()
    -- An edit can change another host's jump chain. Keep no stale result
    -- attached to a changed profile or its dependencies.
    results = {}
    for _, token in pairs(running) do token.valid = false end
end

local function saveForm(cx)
    if saving or not model or not model.form then return end
    local form = model.form
    local password = type(form.password) == "string" and form.password or ""
    local clearPassword = form.clearPassword == true
    local hadPassword = form.hasPassword == true

    if password ~= "" then
        local okPw, pwErr = askpass.validatePassword(password)
        if not okPw then notice(cx, pwErr or "invalid_password", "error"); return end
    end

    local nextHasPassword
    if password ~= "" then
        nextHasPassword = true
    elseif clearPassword then
        nextHasPassword = false
    else
        nextHasPassword = hadPassword
    end

    -- Never include password or clearPassword in the KV draft.
    local candidate = {
        id = form.id,
        name = form.name,
        host = form.host,
        port = form.port,
        user = form.user,
        group = form.group,
        identity = form.identity,
        jump = form.jump,
        bastion = form.bastion == true,
        multiplex = form.multiplex ~= false,
        production = form.production, askPolicy = form.askPolicy,
        hasPassword = nextHasPassword,
    }

    local okPrep, record, second = pcall(profiles.prepareSave, candidate)
    if not okPrep or not record then
        notice(cx, okPrep and second or "storage_error", "error")
        return
    end
    local isNew = second == true
    local needWrite = password ~= ""
    local needDelete = (not needWrite) and clearPassword and hadPassword

    if not needWrite and not needDelete then
        local okSave, saved, saveErr = pcall(profiles.save, candidate)
        if not okSave or not saved then
            notice(cx, okSave and saveErr or "storage_error", "error")
            return
        end
        clearTests()
        model.form, model.confirmDelete, model.selected, model.query = nil, nil, saved.id, ""
        model.notice = {text=t("saved"), tone="success"}
        refresh(cx)
        return
    end

    if not tern.secrets or type(tern.secrets.set) ~= "function" then
        notice(cx, "secret_unavailable", "error")
        return
    end
    local key, keyErr = askpass.secretKey(record.id)
    if not key then
        notice(cx, keyErr or "secret_save_failed", "error")
        return
    end

    saving = true
    model.notice = nil
    paint()

    candidate.id = record.id
    local okCall, awaitable = pcall(tern.secrets.set, key, needWrite and password or nil)
    if not okCall or not awaitable then
        saving = false
        notice(cx, needWrite and "secret_save_failed" or "secret_delete_failed", "error")
        return
    end
    awaitable:next(function(_, secErr, ncx)
        saving = false
        local activeCx = ncx or cx
        if secErr then
            notice(activeCx, needWrite and "secret_save_failed" or "secret_delete_failed", "error")
            return
        end
        local okSave, saved, saveErr = pcall(profiles.save, candidate, {allowNewId = isNew})
        if not okSave or not saved then
            if isNew and needWrite then
                pcall(function()
                    tern.secrets.set(key, nil):next(function() end)
                end)
            end
            notice(activeCx, okSave and saveErr or "storage_error", "error")
            return
        end
        clearTests()
        if model then
            model.form, model.confirmDelete, model.selected, model.query = nil, nil, saved.id, ""
            model.notice = {text=t("saved"), tone="success"}
            refresh(activeCx)
        elseif activeCx then
            activeCx:toast("success", t("saved"))
        end
    end)
end

local function deleteConfirmed(cx, value)
    local existing = profiles.find(model and model.profiles, value)
    local hadPassword = existing and existing.hasPassword == true
    local ok, removed, err = pcall(profiles.delete, value)
    if model then model.confirmDelete = nil end
    if not ok or not removed then
        notice(cx, ok and err or "storage_error", "error")
        return
    end
    -- Clean up any stored keychain entry (including potential legacy/orphan entries)
    -- only after profile deletion has succeeded.
    if tern.secrets and type(tern.secrets.set) == "function" then
        local key = askpass.secretKey(value)
        if key then
            local okCall, awaitable = pcall(tern.secrets.set, key, nil)
            if okCall and awaitable then
                awaitable:next(function(_, secErr, ncx)
                    if secErr and hadPassword then
                        local activeCx = ncx or cx
                        if activeCx then activeCx:toast("warning", t("secret_delete_failed")) end
                    end
                end)
            elseif hadPassword and cx then
                cx:toast("warning", t("secret_delete_failed"))
            end
        end
    end
    clearTests()
    if model then
        if model.form and model.form.id == value then model.form = nil end
        model.notice = {text=t("deleted"), tone="success"}
        refresh(cx)
    end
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
        if saving then return end
        model.form = emptyForm()
        model.notice, model.confirmDelete = nil, nil
    elseif op == "edit" then
        if saving then return end
        local list, p = freshProfile(cx, value)
        if not list then return end
        model.form = copy(p)
        model.form.port = tostring(p.port)
        model.form.multiplex = p.multiplex ~= false
        model.form.hasPassword = p.hasPassword == true
        model.form.password = ""
        model.form.clearPassword = false
        model.selected, model.notice, model.confirmDelete = p.id, nil, nil
    elseif op:sub(1, 6) == "field:" and model.form then
        if saving then return end
        local field = op:sub(7)
        if not selectedFormFields[field] then return end
        if field == "bastion" or field == "multiplex" or field == "production" then
            model.form[field] = value == "1"
            if model.form.production and model.form.askPolicy == "restricted" then model.form.askPolicy = "ask" end
        elseif field == "clearPassword" then
            model.form.clearPassword = value == "1"
            if model.form.clearPassword then model.form.password = "" end
        elseif field == "password" then
            model.form.password = value
            if value ~= "" then model.form.clearPassword = false end
        else
            model.form[field] = value
        end
        model.notice = nil
    elseif op == "save" and model.form then
        saveForm(cx)
        return
    elseif op == "cancel" then
        if saving then return end
        model.form, model.notice = nil, nil
    elseif op == "delete" then
        if profiles.find(model.profiles, value) then
            model.confirmDelete, model.notice = value, nil
        end
    elseif op == "cancelDelete" then
        model.confirmDelete = nil
    elseif op == "deleteConfirm" and model.confirmDelete == value then
        deleteConfirmed(cx, value)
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
        locale=language(), shortcut=shortcut(), platform=tern.runtime.os,
        profiles=tern.json.array(list), query="",
        selected=recent and recent.id or "", results=results, saving=saving,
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
tern.on("pane_closed", function(ev)
    pcall(function()
        local path = hintPath(ev.pane)
        if tern.fs.exists(path) and tern.fs.read(path, 8192) then tern.fs.remove(path) end
    end)
end)
tern.on("unload", function()
    closeManager()
    cleanupAllRunDirs()
end)
