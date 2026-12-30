-- All profile records live in the plugin's local KV store.
-- Passwords are stored separately in tern.secrets (system keychain) and are
-- never persisted in KV or SSH config snapshots.
local tern = require("tern")
local M = {}
local MAX_PROFILES, MAX_CHAIN = 500, 16

local function trim(value)
    return (value:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function field(value, limit)
    if value == nil then return "" end
    if type(value) ~= "string" or #value > limit or not utf8.len(value) or value:find("[%c%z]") then
        return nil
    end
    return trim(value)
end

local function validId(id)
    return type(id) == "string" and #id <= 64 and id:match("^[a-z0-9][a-z0-9_-]*$") ~= nil
end

local function ipv4(value)
    local count = 0
    for octet in value:gmatch("[^.]+") do
        if not octet:match("^%d+$") or #octet > 3 or tonumber(octet) > 255 then return false end
        count = count + 1
    end
    return count == 4 and not value:find("%.%.") and value:sub(1,1) ~= "." and value:sub(-1) ~= "."
end

local function ipv6(value)
    -- IPv4-mapped addresses occupy two of the eight IPv6 groups.
    local ipv4tail = value:match(":([0-9.]+)$")
    if ipv4tail and ipv4tail:find(".", 1, true) then
        if not ipv4(ipv4tail) then return false end
        value = value:sub(1, #value - #ipv4tail) .. "0:0"
    end
    if value:find("[^0-9a-fA-F:]") or value:find(":::", 1, true) then return false end
    local compressed = value:find("::", 1, true)
    if compressed and value:find("::", compressed + 2, true) then return false end
    if not compressed and (value:sub(1,1) == ":" or value:sub(-1) == ":") then return false end
    if value:sub(1,1) == ":" and value:sub(1,2) ~= "::" then return false end
    if value:sub(-1) == ":" and value:sub(-2) ~= "::" then return false end
    local groups = 0
    for group in value:gmatch("[^:]+") do
        if #group > 4 then return false end
        groups = groups + 1
    end
    return compressed and groups < 8 or not compressed and groups == 8
end

local function hostName(value)
    local host = field(value, 255)
    if not host or host == "" then return nil end
    local bracketed = host:match("^%[([^%]]+)%]$")
    if bracketed then host = bracketed end
    if host:find(":", 1, true) then
        if ipv6(host) then return host end
        return nil
    end
    if bracketed then return nil end
    if host:find("[^A-Za-z0-9_.-]") or host:sub(1,1) == "-" or host:sub(1,1) == "."
        or host:find("..", 1, true) then return nil end
    if host:match("^[0-9.]+$") and host:find(".", 1, true) then
        return ipv4(host) and host or nil
    end
    for label in host:gmatch("[^.]+") do
        if #label > 63 or label:sub(1,1) == "-" or label:sub(-1) == "-" then return nil end
    end
    return host
end

local function identityPath(value)
    local path = field(value, 4096)
    if not path or path:find('"', 1, true) or path:find("${", 1, true) then return nil end
    if path == "" then return path end
    if path:match("^[a-zA-Z]:[/\\]") or path:sub(1,2) == "\\\\" then
        path = path:gsub("\\", "/")
    end
    if path:find("\\", 1, true) then return nil end
    if not path:match("^/") and not path:match("^~/") and not path:match("^[a-zA-Z]:/") then
        return nil
    end
    return path
end

local function normalize(draft)
    if type(draft) ~= "table" or not validId(draft.id) then return nil, "invalid_id" end
    local name = field(draft.name, 160)
    if not name or name == "" then return nil, "invalid_name" end
    local hostname = hostName(draft.host)
    if not hostname then return nil, "invalid_host" end
    local user = field(draft.user, 128)
    -- User names are data in ssh_config. Permit the usual local and UPN forms.
    if not user or (user ~= "" and not user:match("^[A-Za-z0-9_][A-Za-z0-9_.@-]*$")) then
        return nil, "invalid_user"
    end
    local port = draft.port
    if port == nil or port == "" then port = 22 end
    if type(port) == "string" then
        port = trim(port)
        if not port:match("^%d+$") then return nil, "invalid_port" end
        port = tonumber(port)
    end
    if type(port) ~= "number" or port < 1 or port > 65535 or port ~= math.floor(port) then
        return nil, "invalid_port"
    end
    local group = field(draft.group, 160)
    if not group then return nil, "invalid_group" end
    local identity = identityPath(draft.identity)
    if not identity then return nil, "invalid_identity" end
    local jump = field(draft.jump, 64)
    if not jump or (jump ~= "" and not validId(jump)) then return nil, "invalid_jump" end
    if draft.bastion ~= nil and type(draft.bastion) ~= "boolean" then return nil, "invalid_bastion" end
    if draft.hasPassword ~= nil and type(draft.hasPassword) ~= "boolean" then return nil, "invalid_has_password" end
    if draft.multiplex ~= nil and type(draft.multiplex) ~= "boolean" then return nil, "invalid_multiplex" end
    if draft.production ~= nil and type(draft.production) ~= "boolean" then return nil, "invalid_policy" end
    local policy = draft.askPolicy
    if policy == nil then policy = "ask" end
    if policy ~= "ask" and policy ~= "restricted" and policy ~= "chat" then return nil, "invalid_policy" end
    if draft.production and policy == "restricted" then policy = "ask" end
    local record = {
        id = draft.id, name = name, host = hostname, user = user, port = port,
        group = group, identity = identity, jump = jump, bastion = draft.bastion == true,
        hasPassword = draft.hasPassword == true,
        multiplex = draft.multiplex ~= false,
        production = draft.production == true, askPolicy = policy,
    }
    if type(draft.lastUsed) == "number" and draft.lastUsed >= 0 and draft.lastUsed < math.huge then
        record.lastUsed = draft.lastUsed
    end
    return record
end

function M.find(records, id)
    for _, record in ipairs(records or {}) do
        if type(record) == "table" and record.id == id then return record end
    end
    return nil
end

local function array(records)
    if type(records) ~= "table" then return false end
    local total = 0
    for k, record in pairs(records) do
        if type(k) ~= "number" or k < 1 or k > #records or k ~= math.floor(k)
            or type(record) ~= "table" then return false end
        total = total + 1
    end
    return total == #records
end

function M.load()
    local ok, records = pcall(tern.kv.get, "profiles")
    if not ok then return nil, "storage_error" end
    if records == nil then return {} end
    local clean = M.validateAll(records)
    if not clean then return nil, "storage_error" end
    return clean
end

local function chainFrom(recordsById, id)
    local path, seen = {}, {}
    local current = recordsById[id]
    if not current then return nil, "profile_missing" end
    while current do
        if seen[current.id] then return nil, "jump_cycle" end
        if #path >= MAX_CHAIN then return nil, "jump_too_deep" end
        seen[current.id] = true
        table.insert(path, current)
        if current.jump == "" then break end
        local jump = recordsById[current.jump]
        if not jump then return nil, "invalid_jump" end
        if not jump.bastion then return nil, "jump_not_bastion" end
        current = jump
    end
    return path
end

function M.validateAll(records)
    if not array(records) then return nil, "storage_error" end
    if #records > MAX_PROFILES then return nil, "too_many_profiles" end
    local clean, byId = {}, {}
    for _, draft in ipairs(records) do
        local record, err = normalize(draft)
        if not record then return nil, err end
        if byId[record.id] then return nil, "invalid_id" end
        byId[record.id] = record
        table.insert(clean, record)
    end
    for _, record in ipairs(clean) do
        local _, err = chainFrom(byId, record.id)
        if err then return nil, err end
    end
    return clean
end

-- Chain is in target -> first jump -> upstream jumps order.
function M.chain(records, id)
    local clean, err = M.validateAll(records)
    if not clean then return nil, err end
    local byId = {}
    for _, record in ipairs(clean) do byId[record.id] = record end
    return chainFrom(byId, id)
end

local function persist(records)
    local ok = pcall(function()
        tern.kv.set("profiles", tern.json.array(records))
    end)
    if not ok then return nil, "storage_error" end
    return true
end

local function newId(records)
    local id
    repeat
        id = string.format("h%x%04x%04x", os.time(), math.random(0,65535), math.random(0,65535))
    until not M.find(records, id)
    return id
end

local function buildSave(draft, opts)
    local records, err = M.load()
    if not records then return nil, err end
    if type(draft) ~= "table" then return nil, "invalid_id" end
    local allowNewId = type(opts) == "table" and opts.allowNewId == true
    local existing
    if draft.id ~= nil and draft.id ~= "" then
        if not validId(draft.id) then return nil, "invalid_id" end
        existing = M.find(records, draft.id)
        if not existing and not allowNewId then return nil, "profile_missing" end
    end
    local copy = {}
    for k, v in pairs(draft) do copy[k] = v end
    if existing then
        copy.id = existing.id
    elseif allowNewId and draft.id ~= nil and draft.id ~= "" then
        copy.id = draft.id
    else
        copy.id = newId(records)
    end
    copy.lastUsed = existing and existing.lastUsed or nil
    local record
    record, err = normalize(copy)
    if not record then return nil, err end
    local updated = {}
    for _, prior in ipairs(records) do
        if prior.jump == record.id and not record.bastion then return nil, "bastion_in_use" end
        table.insert(updated, prior.id == record.id and record or prior)
    end
    if not existing then table.insert(updated, record) end
    updated, err = M.validateAll(updated)
    if not updated then return nil, err end
    return record, updated, existing == nil
end

function M.prepareSave(draft)
    local record, updated, isNew = buildSave(draft)
    if not record then return nil, updated end
    return record, isNew
end

function M.save(draft, opts)
    local record, updated = buildSave(draft, opts)
    if not record then return nil, updated end
    local ok, err = persist(updated)
    if not ok then return nil, err end
    return record
end

function M.delete(id)
    local records, err = M.load()
    if not records then return nil, err end
    if not M.find(records, id) then return nil, "profile_missing" end
    local updated = {}
    for _, record in ipairs(records) do
        if record.jump == id then return nil, "profile_in_use" end
        if record.id ~= id then table.insert(updated, record) end
    end
    return persist(updated)
end

function M.touch(id)
    local records, err = M.load()
    if not records then return nil, err end
    if not M.find(records, id) then return nil, "profile_missing" end
    local updated, touched = {}, nil
    for _, record in ipairs(records) do
        if record.id == id then
            local copy = {}
            for k, v in pairs(record) do copy[k] = v end
            copy.lastUsed = os.time()
            touched = copy
            table.insert(updated, copy)
        else
            table.insert(updated, record)
        end
    end
    local ok
    ok, err = persist(updated)
    if not ok then return nil, err end
    return touched
end

return M
