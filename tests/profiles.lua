-- Model tests run under plain Lua 5.4, without Tern or any network calls.
local data, writes, fail = nil, 0, false
package.loaded.tern = {
    kv = {
        get = function(key)
            assert(key == "profiles")
            if fail then error("store failure") end
            return data
        end,
        set = function(key, records)
            assert(key == "profiles")
            if fail then error("store failure") end
            writes, data = writes + 1, records
        end,
    },
    json = {array = function(records) return records end},
}
local p = dofile("profiles.luau")
local function rejected(fn, expected, ...)
    local before = writes
    local result, err = fn(...)
    assert(result == nil and err == expected, tostring(err) .. " expected " .. expected)
    assert(writes == before, "validation failure changed the data")
end
local function find(id)
    return assert(p.find(assert(p.load()), id))
end

assert(#p.load() == 0)
local direct = assert(p.save({name = "主机 A ", host = " test.example.org ", user = "alice", group = "Lab",
    password = "must-never-be-stored", clearPassword = true}))
assert(direct.host == "test.example.org" and direct.name == "主机 A" and direct.port == 22)
assert(direct.jump == "" and direct.identity == "" and direct.bastion == false)
assert(direct.hasPassword == false and direct.multiplex == true)
assert(direct.password == nil and direct.clearPassword == nil)
assert(data[1].password == nil and data[1].clearPassword == nil)
assert(find(direct.id).group == "Lab")
assert(#p.load() == 1)

-- Backward compatibility: legacy records lacking hasPassword/multiplex load cleanly.
data[1].hasPassword = nil
data[1].multiplex = nil
data[1].askPolicy, data[1].production = nil, nil
local legacyLoaded = assert(p.load())
assert(legacyLoaded[1].production == false and legacyLoaded[1].askPolicy == "ask")
assert(legacyLoaded[1].hasPassword == false and legacyLoaded[1].multiplex == true)

-- prepareSave validates and allocates an ID without touching KV.
local beforePrep = writes
local prepared, isNew = assert(p.prepareSave({
    name = "Prepared", host = "prep.example", hasPassword = true, multiplex = false,
}))
assert(isNew == true and prepared.id ~= "" and prepared.hasPassword == true and prepared.multiplex == false)
assert(writes == beforePrep)
local savedPrepared = assert(p.save({
    id = prepared.id, name = "Prepared", host = "prep.example", hasPassword = true, multiplex = false,
}, {allowNewId = true}))
assert(savedPrepared.id == prepared.id and savedPrepared.hasPassword == true and savedPrepared.multiplex == false)
assert(p.delete(prepared.id))
local a = assert(p.save({name = "Gateway", host = "[2001:db8::a]", port = " 2201 ", bastion = true,
    identity = "~/.ssh/a key", user = "jump"}))
local b = assert(p.save({name = "Intermediate", host = "192.0.2.2", bastion = true, jump = a.id,
    identity = "C:\\Users\\Public User\\.ssh\\jump-key"}))
local c = assert(p.save({name = "Target", host = "target.internal", jump = b.id}))
assert(a.host == "2001:db8::a" and a.port == 2201)
assert(b.identity == "C:/Users/Public User/.ssh/jump-key")
local route = assert(p.chain(p.load(), c.id))
assert(#route == 3 and route[1].id == c.id and route[2].id == b.id and route[3].id == a.id)
local edited = find(a.id)
edited.jump = b.id
rejected(p.save, "jump_cycle", edited)
edited = find(a.id)
edited.jump = a.id
rejected(p.save, "jump_cycle", edited)
edited = find(a.id)
edited.bastion = false
rejected(p.save, "bastion_in_use", edited)
rejected(p.delete, "profile_in_use", a.id)
rejected(p.delete, "profile_in_use", b.id)
rejected(p.save, "jump_not_bastion", {name = "Bad", host = "localhost", jump = direct.id})
rejected(p.save, "invalid_jump", {name = "Bad", host = "localhost", jump = "missing"})
rejected(p.save, "profile_missing", {id = "missing", name = "Bad", host = "localhost"})

for _, case in ipairs({
    {"name", "", "invalid_name"}, {"name", "line\nbreak", "invalid_name"},
    {"host", "-oProxyCommand=evil", "invalid_host"}, {"host", "user@host", "invalid_host"},
    {"host", "a;echo", "invalid_host"}, {"host", "host name", "invalid_host"},
    {"host", "192.0.2.999", "invalid_host"}, {"host", "2001:db8::::2", "invalid_host"},
    {"host", "2001:db8::1::2", "invalid_host"}, {"host", "2001:db8:1", "invalid_host"},
    {"host", "evil\nHost *", "invalid_host"}, {"user", "-o", "invalid_user"},
    {"user", "fred\nProxyCommand x", "invalid_user"},
    {"port", 0, "invalid_port"}, {"port", 65536, "invalid_port"},
    {"port", 22.5, "invalid_port"}, {"port", "22;id", "invalid_port"},
    {"group", "one\ntwo", "invalid_group"},
    {"identity", "relative/key", "invalid_identity"},
    {"identity", '/tmp/key"\nHost *', "invalid_identity"},
    {"identity", "/tmp/${HOME}/key", "invalid_identity"},
    {"bastion", "true", "invalid_bastion"},
    {"hasPassword", "yes", "invalid_has_password"},
    {"multiplex", "no", "invalid_multiplex"},
    {"askPolicy", "all", "invalid_policy"}, {"production", "yes", "invalid_policy"},
}) do
    local draft = {name = "Bad", host = "localhost", port = 22}
    draft[case[1]] = case[2]
    rejected(p.save, case[3], draft)
end
for _, host in ipairs({"::1", "::", "::ffff:192.0.2.1", "2001:db8:1:2:3:4:5:6", "a.b-c.example."}) do
    assert(p.save({name = "Host", host = host}))
end

local used = assert(p.touch(direct.id))
assert(type(used.lastUsed) == "number" and used.lastUsed > 0)
direct = find(direct.id)
direct.name = "Renamed"
assert(p.save(direct).lastUsed == used.lastUsed)
assert(find(direct.id).name == "Renamed")
assert(p.delete(c.id))
assert(p.delete(b.id))
assert(p.delete(a.id))
assert(not p.find(p.load(), a.id))

local long = {}
for i = 1, 17 do
    long[i] = {id = "h"..i, name = "Host", host = "localhost", bastion = true,
        jump = i == 1 and "" or "h"..(i-1)}
end
rejected(p.validateAll, "jump_too_deep", long)
local many = {}
for i = 1, 501 do many[i] = {id = "h"..i, name = "Host", host = "localhost"} end
rejected(p.validateAll, "too_many_profiles", many)

data = {{id = "bad", name = "Corrupt", host = "bad\nHost *"}}
rejected(p.load, "storage_error")
rejected(p.save, "storage_error", {name = "New", host = "localhost"})
data = {}
fail = true
rejected(p.load, "storage_error")
rejected(p.save, "storage_error", {name = "New", host = "localhost"})
print("SSH profile persistence, validation, dependency, and chain checks passed")
