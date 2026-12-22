-- The modal renders only the model it receives. The window entry owns all
-- storage, validation, SSH processes and terminal launches.
local kit = tern.kit
local view = kit.view()
local model, searchKey, nameKey, listKey, selectedRowKey
local focusSelection = false

local labels = {
    en = {
        title = "SSH Hosts", new = "Add host", search = "Search hosts…", close = "Close",
        ungrouped = "Ungrouped", profiles = "Saved hosts", direct = "Direct", jump = "Jump host",
        via = "Via", viaShort = "Via jump", connect = "Connect", test = "Test connection", edit = "Edit", delete = "Delete",
        cancel = "Cancel", save = "Save host", nohosts = "No saved hosts yet",
        addfirst = "Add a direct SSH connection or a jump host to get started.",
        nomatches = "No matching hosts", searchagain = "Try another name, group or address.",
        choose = "Select a host", choosehint = "Choose a host to connect, test or edit its settings.",
        newhost = "New SSH host", edithost = "Edit SSH host", name = "Name", host = "Hostname or IP",
        user = "Username", port = "Port", group = "Group", identity = "Private key file",
        route = "Connection route", jumpvia = "Connect via", bastion = "Use as a jump host",
        bastionhint = "Other profiles can select this host in their connection route.",
        identityhint = "Leave empty to use default OpenSSH keys or your SSH agent.",
        namehint = "e.g. Production API", hosthint = "e.g. server.example.com",
        userhint = "Optional", grouphint = "Optional", keyhint = "~/.ssh/id_ed25519",
        status = "Connection test", testing = "Testing…", ok = "Passed", failed = "Test failed",
        untested = "Not tested", deleteheader = "Delete saved host?",
        deletebody = "Remove this profile from your saved hosts?",
        keys = "↑ ↓ Navigate    Enter Connect", details = "Connection details",
        noidentity = "OpenSSH defaults", nojump = "Direct connection",
        showing = " hosts",
    },
    zh = {
        title = "SSH 主机", new = "添加主机", search = "搜索主机…", close = "关闭",
        ungrouped = "未分组", profiles = "已保存主机", direct = "直连", jump = "跳板机",
        via = "经由", viaShort = "经跳板", connect = "连接", test = "测试连接", edit = "编辑", delete = "删除",
        cancel = "取消", save = "保存主机", nohosts = "暂无保存的主机",
        addfirst = "先添加一个 SSH 直连主机或跳板机。",
        nomatches = "未找到匹配的主机", searchagain = "试试其他主机名、分组或地址。",
        choose = "选择主机", choosehint = "从左侧选择主机，进行连接、测试或编辑。",
        newhost = "新建 SSH 主机", edithost = "编辑 SSH 主机", name = "名称", host = "主机名或 IP",
        user = "用户名", port = "端口", group = "分组", identity = "私钥文件",
        route = "连接方式", jumpvia = "通过跳板机连接", bastion = "设为跳板机",
        bastionhint = "其他主机可以选择这台主机作为跳板机。",
        identityhint = "留空时使用 OpenSSH 默认密钥或 SSH Agent。",
        namehint = "例如 生产环境 API", hosthint = "例如 server.example.com",
        userhint = "选填", grouphint = "选填", keyhint = "~/.ssh/id_ed25519",
        status = "连接测试", testing = "测试中…", ok = "测试通过", failed = "测试失败",
        untested = "未测试", deleteheader = "删除已保存的主机？",
        deletebody = "将从已保存的主机中移除此配置。",
        keys = "↑ ↓ 选择    Enter 连接", details = "连接信息",
        noidentity = "OpenSSH 默认配置", nojump = "直接连接",
        showing = " 台主机",
    },
}

local function words()
    return labels[model.locale] or labels.en
end

local function send(ui, op, value)
    ui.send(op, "action", value == nil and "" or tostring(value))
end

local function text(v)
    return v == nil and "" or tostring(v)
end

local function find(id)
    for _, p in ipairs(model.profiles or {}) do
        if p.id == id then return p end
    end
end

local function visibleProfiles()
    local result, query = {}, text(model.query):lower()
    for _, p in ipairs(model.profiles or {}) do
        local terms = {text(p.name), text(p.host), text(p.user), text(p.port), text(p.group)}
        local jump = find(p.jump)
        if jump then
            table.insert(terms, text(jump.name))
            table.insert(terms, text(jump.host))
        end
        if query == "" or table.concat(terms, " "):lower():find(query, 1, true) then
            table.insert(result, p)
        end
    end
    table.sort(result, function(a, b)
        local ga, gb = text(a.group):lower(), text(b.group):lower()
        if ga ~= gb then return ga < gb end
        local na, nb = text(a.name):lower(), text(b.name):lower()
        if na ~= nb then return na < nb end
        return a.id < b.id
    end)
    return result
end

local function current(visible)
    for i, item in ipairs(visible) do
        if item.id == model.selected then return item, i end
    end
    return visible[1], #visible > 0 and 1 or 0
end

local function address(p)
    local host = text(p.host)
    if host:find(":", 1, true) and not host:match("^%[.*%]$") then
        host = "[" .. host .. "]"
    end
    local user = text(p.user)
    return (user ~= "" and user .. "@" or "") .. host .. ":" .. (text(p.port) ~= "" and text(p.port) or "22")
end

local function node(parent, key, tag, class, content)
    return kit.el(parent, key, tag, {class = class, text = content})
end

local function button(parent, key, label, op, value, class, disabled)
    return kit.el(parent, key, "button", {
        class = "sh-button " .. (class or ""), text = label,
        disabled = disabled and true or nil,
        on = {click = function(ui)
            if not disabled then send(ui, op, value) end
        end},
    })
end

local function resultLabel(result, w)
    if not result then return w.untested, "none" end
    if result.state == "running" then return w.testing, "running" end
    if result.state == "ok" then return w.ok, "ok" end
    if result.state == "error" then return w.failed, "error" end
    return w.untested, "none"
end

local function statusChip(parent, key, label, class, tooltip)
    return kit.el(parent, key, "span", {class="sh-chip " .. class, text=label, title=tooltip or label})
end

local function empty(parent, title, hint)
    local box = node(parent, "empty", "div", "sh-empty")
    node(box, "title", "div", "sh-empty-title", title)
    node(box, "hint", "div", "sh-muted", hint)
end

local function showProfileList(parent, w, visible, active)
    local list = node(parent, "list", "section", "sh-list")
    listKey = list.key
    local header = node(list, "header", "header", "sh-list-header")
    local search = kit.el(header, "search", "input", {
        class = "sh-field sh-search", type = "text", value = text(model.query),
        placeholder = w.search, ["aria-label"] = w.search,
        disabled = model.form and true or nil,
        on = {input = function(ui, ev) send(ui, "search", ev.value) end},
    })
    searchKey = search.key
    local rows = node(list, "rows", "div", "sh-rows")
    if #visible == 0 then
        empty(rows, (#(model.profiles or {}) == 0) and w.nohosts or w.nomatches,
            (#(model.profiles or {}) == 0) and w.addfirst or w.searchagain)
    else
        local group
        for _, p in ipairs(visible) do
            local nextGroup = text(p.group)
            if group ~= nextGroup then
                group = nextGroup
                node(rows, "group-" .. p.id, "div", "sh-group", group == "" and w.ungrouped or group)
            end
            local isActive = active ~= nil and p.id == active.id
            local id = p.id
            local item = kit.el(rows, "profile-" .. id, "button", {
                class = "sh-row" .. (isActive and " sh-selected" or ""),
                ["aria-pressed"] = isActive,
                on = {click = function(ui)
                    if not model.form then send(ui, "select", id) end
                end, dblclick = function(ui)
                    if not model.form then send(ui, "connect", id) end
                end},
            })
            if isActive then selectedRowKey = item.key end
            local icon = node(item, "icon", "span", "sh-host-icon")
            kit.el(icon, "glyph", "span", {icon = "terminal"})
            local info = node(item, "info", "div", "sh-row-info")
            kit.el(info, "name", "div", {class="sh-name", text=p.name, title=p.name})
            local addr = address(p)
            kit.el(info, "address", "div", {class="sh-address sh-muted", text=addr, title=addr})
            local jump = find(p.jump)
            if jump or p.bastion then
                local badges = node(item, "badges", "div", "sh-row-badges")
                if jump then statusChip(badges, "route", w.viaShort, "sh-route", w.via .. " " .. jump.name) end
                if p.bastion then statusChip(badges, "bastion", w.jump, "sh-bastion") end
            end
            local result = (model.results or {})[id]
            if result then
                local label, state = resultLabel(result, w)
                kit.el(item, "result", "span", {
                    class = "sh-state sh-state-" .. state, title = label, ["aria-label"] = label,
                })
            end
        end
    end
    local foot = node(list, "foot", "div", "sh-list-foot")
    local total = #(model.profiles or {})
    local count = #visible ~= total and (#visible .. " / " .. total) or tostring(total)
    node(foot, "count", "span", "sh-muted", count .. w.showing)
end

local function fact(parent, key, label, value)
    local row = node(parent, key, "div", "sh-fact")
    node(row, "label", "div", "sh-fact-label", label)
    node(row, "value", "div", "sh-fact-value", value)
end

local function showDetails(parent, w, p)
    if not p then
        empty(parent, w.choose, w.choosehint)
        return
    end
    local lead = node(parent, "profile-title", "div", "sh-profile-title")
    local title = node(lead, "title-line", "div", "sh-profile-heading")
    node(title, "title", "h2", "sh-detail-name", p.name)
    if p.bastion then statusChip(title, "bastion", w.jump, "sh-bastion") end
    local addr = address(p)
    kit.el(lead, "address", "div", {class="sh-address sh-muted", text=addr, title=addr})

    local header = node(parent, "actions", "div", "sh-actions")
    button(header, "connect", w.connect, "connect", p.id, "sh-primary")
    local result = (model.results or {})[p.id]
    button(header, "test", result and result.state == "running" and w.testing or w.test,
        "test", p.id, nil, result and result.state == "running")
    button(header, "edit", w.edit, "edit", p.id)

    local details = node(parent, "details", "section", "sh-card")
    node(details, "heading", "div", "sh-section-title", w.details)
    fact(details, "group", w.group, text(p.group) ~= "" and p.group or w.ungrouped)
    local hop = find(p.jump)
    fact(details, "route", w.route, hop and (w.via .. " " .. hop.name .. " · " .. address(hop)) or w.nojump)
    fact(details, "identity", w.identity, text(p.identity) ~= "" and p.identity or w.noidentity)

    local testPanel = node(parent, "test-panel", "section", "sh-card")
    local line = node(testPanel, "line", "div", "sh-test-line")
    node(line, "label", "div", "sh-section-title", w.status)
    local label, state = resultLabel(result, w)
    if result and type(result.elapsed) == "number" and result.elapsed >= 0 and state ~= "running" then
        label = label .. string.format(" · %.1fs", result.elapsed)
    end
    statusChip(line, "status", label, "sh-test-" .. state)
    if result and text(result.message) ~= "" then
        node(testPanel, "message", "div", "sh-test-output", text(result.message))
    end

    local foot = node(parent, "detail-foot", "div", "sh-detail-foot")
    if model.confirmDelete == p.id then
        local confirm = node(foot, "delete-confirm", "section", "sh-confirm")
        node(confirm, "title", "div", "sh-section-title", w.deleteheader)
        node(confirm, "message", "div", "sh-muted", w.deletebody)
        local controls = node(confirm, "controls", "div", "sh-actions sh-right")
        button(controls, "cancel", w.cancel, "cancelDelete", p.id)
        button(controls, "delete", w.delete, "deleteConfirm", p.id, "sh-danger")
    else
        button(foot, "delete", w.delete, "delete", p.id, "sh-danger-quiet")
    end
end

local function field(parent, f, key, label, placeholder)
    local line = node(parent, key, "div", "sh-form-field")
    node(line, "label", "div", "sh-field-label", label)
    local input = kit.el(line, "input", "input", {
        class = "sh-field", type = "text", value = text(f[key]),
        placeholder = placeholder or "", ["aria-label"] = label,
        on = {input = function(ui, ev) send(ui, "field:" .. key, ev.value) end},
    })
    return input.key
end

local function showForm(parent, w, f)
    node(parent, "form-title", "h2", "sh-detail-name", text(f.id) ~= "" and w.edithost or w.newhost)
    local form = node(parent, "form", "section", "sh-form")
    local names = node(form, "names", "div", "sh-form-pair")
    nameKey = field(names, f, "name", w.name, w.namehint)
    field(names, f, "group", w.group, w.grouphint)
    field(form, f, "host", w.host, w.hosthint)
    local pair = node(form, "pair", "div", "sh-pair")
    field(pair, f, "user", w.user, w.userhint)
    field(pair, f, "port", w.port, "22")
    field(form, f, "identity", w.identity, w.keyhint)
    node(form, "identity-hint", "div", "sh-field-hint", w.identityhint)

    local route = node(form, "route", "div", "sh-form-field")
    node(route, "label", "div", "sh-field-label", w.jumpvia)
    local options = {{id = "@direct", label = w.nojump}}
    for _, candidate in ipairs(model.profiles or {}) do
        if candidate.id ~= f.id and candidate.bastion then
            table.insert(options, {id = candidate.id, label = candidate.name .. " · " .. address(candidate)})
        end
    end
    kit.select(route, "select", {class = "sh-select", ["aria-label"] = w.jumpvia}, options,
        text(f.jump) ~= "" and text(f.jump) or "@direct",
        function(ui, id) send(ui, "field:jump", id == "@direct" and "" or id) end)

    local bastion = node(form, "bastion", "div", "sh-bastion-field")
    kit.switch(bastion, "switch", {}, f.bastion == true,
        function(ui, on) send(ui, "field:bastion", on and "1" or "0") end, w.bastion, w.bastionhint)
    local foot = node(parent, "form-foot", "div", "sh-form-foot")
    button(foot, "cancel", w.cancel, "cancel", "")
    button(foot, "save", w.save, "save", "", "sh-primary")
end

local function focusList(ui)
    if selectedRowKey then
        ui.focus(selectedRowKey)
        ui.scroll_into_view(selectedRowKey, "nearest")
    elseif searchKey then
        ui.focus(searchKey)
    end
end

local function render(ui, nextModel)
    local previousForm = model and model.form ~= nil
    local moveFocus = focusSelection
    focusSelection = false
    model = nextModel or {}
    local w, visible = words(), visibleProfiles()
    local active = current(visible)
    searchKey, nameKey, listKey, selectedRowKey = nil, nil, nil, nil
    view.render(ui, "", nil, function(root)
        local overlay = node(root, "overlay", "div", "sh-overlay")
        local manager = node(overlay, "manager", "div", "sh-manager")
        local titlebar = node(manager, "titlebar", "header", "sh-titlebar")
        local title = node(titlebar, "title", "div", "sh-title")
        node(title, "text", "h1", "", w.title)
        local actions = node(titlebar, "actions", "div", "sh-actions")
        if not model.form then
            button(actions, "add", w.new, "add", "", #(model.profiles or {}) == 0 and "sh-primary" or nil)
        end
        button(actions, "close", w.close, "close", "")

        if model.notice and text(model.notice.text) ~= "" then
            local tone = text(model.notice.tone)
            if tone ~= "success" and tone ~= "error" and tone ~= "warning" then tone = "info" end
            node(manager, "notice", "div", "sh-notice sh-notice-" .. tone, model.notice.text)
        end

        local body = node(manager, "body", "div", "sh-body" .. (model.form and " sh-editing" or ""))
        showProfileList(body, w, visible, active)
        local details = node(body, "right", "section", "sh-right-panel")
        if model.form then showForm(details, w, model.form) else showDetails(details, w, active) end
        local bottom = node(manager, "bottom", "footer", "sh-bottom")
        if not model.form then node(bottom, "keys", "span", "sh-muted", w.keys) end
        if model.shortcut then node(bottom, "shortcut", "span", "sh-muted", text(model.shortcut)) end
    end)
    if listKey and not model.form then
        ui.shortcut(listKey, "up", "previous")
        ui.shortcut(listKey, "down", "next")
        ui.shortcut(listKey, "enter", "connect")
    elseif listKey then
        ui.shortcut(listKey, "up", "")
        ui.shortcut(listKey, "down", "")
        ui.shortcut(listKey, "enter", "")
    end
    if model.form and not previousForm and nameKey then ui.focus(nameKey)
    elseif not model.form and (previousForm or moveFocus) then focusList(ui) end
end

return {
    mount = function(ui, nextModel)
        render(ui, nextModel)
        if not model.form then
            focusList(ui)
            -- The terminal can still hold focus during the mount callback.
            -- Retry once after Tern has transferred focus into the modal.
            ui.after(0, function(n)
                if not model.form then focusList(n) end
            end)
        end
    end,
    update = render,
    event = function(ui, ev)
        if ev.ev == "shortcut" and ev.key == listKey and not model.form then
            local visible = visibleProfiles()
            local selected, index = current(visible)
            if not selected then return end
            if ev.value == "connect" then
                send(ui, "connect", selected.id)
            elseif ev.value == "previous" or ev.value == "next" then
                local delta = ev.value == "next" and 1 or -1
                local nextIndex = math.min(#visible, math.max(1, index + delta))
                focusSelection = true
                send(ui, "select", visible[nextIndex].id)
            end
            return
        end
        view.event(ui, ev)
    end,
}
