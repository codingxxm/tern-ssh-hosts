-- Audit bilingual dictionaries (locales/en.json, locales/zh.json) and ui.luau labels.
local function readAll(path)
    local f = assert(io.open(path, "rb"))
    local text = f:read("*a")
    f:close()
    return text
end

local function parseFlatJson(path)
    local text = readAll(path)
    local map = {}
    for k, v in text:gmatch('"([A-Za-z0-9_]+)"%s*:%s*"([^"]*)"') do
        assert(map[k] == nil, "duplicate key in " .. path .. ": " .. k)
        assert(#v > 0, "empty value in " .. path .. ": " .. k)
        map[k] = v
    end
    return map
end

local en = parseFlatJson("locales/en.json")
local zh = parseFlatJson("locales/zh.json")

local enCount, zhCount = 0, 0
for k in pairs(en) do
    enCount = enCount + 1
    assert(zh[k] ~= nil, "missing zh translation for key: " .. k)
end
for k in pairs(zh) do
    zhCount = zhCount + 1
    assert(en[k] ~= nil, "missing en translation for key: " .. k)
end
assert(enCount == zhCount and enCount > 0)

-- Check all t("...") calls in window.luau exist in locales
local windowSrc = readAll("window.luau")
for key in windowSrc:gmatch('[^%w_]t%("([a-z0-9_]+)"') do
    assert(en[key] ~= nil, "window.luau t() key missing from locales: " .. key)
end
-- Check error keys passed to notice(cx, "...", ...) or return nil, "..."
for _, file in ipairs({"profiles.luau", "ssh.luau", "askpass.luau", "window.luau"}) do
    local src = readAll(file)
    for key in src:gmatch('return%s+nil%s*,%s*"([a-z0-9_]+)"') do
        assert(en[key] ~= nil, file .. " error key missing from locales: " .. key)
    end
    for key in src:gmatch('return%s+false%s*,%s*"([a-z0-9_]+)"') do
        assert(en[key] ~= nil, file .. " error key missing from locales: " .. key)
    end
    for key in src:gmatch('notice%(%s*[%w_]+%s*,%s*"([a-z0-9_]+)"') do
        assert(en[key] ~= nil, file .. " notice key missing from locales: " .. key)
    end
end

-- Check ui.luau labels.en and labels.zh parity by inspecting ui.luau labels table
local uiSrc = readAll("ui.luau")
local enBlock = assert(uiSrc:match("local labels = %{%s*en = %{(.-)%}%s*,%s*zh = %{"))
local zhBlock = assert(uiSrc:match("%}%s*,%s*zh = %{(.-)%}%s*,?%s*%}"))
local uiEn, uiZh = {}, {}
for k, v in enBlock:gmatch('([A-Za-z0-9_]+)%s*=%s*"([^"]*)"') do
    assert(uiEn[k] == nil, "duplicate ui.luau en label: " .. k)
    assert(#v > 0, "empty ui.luau en label: " .. k)
    uiEn[k] = v
end
for k, v in zhBlock:gmatch('([A-Za-z0-9_]+)%s*=%s*"([^"]*)"') do
    assert(uiZh[k] == nil, "duplicate ui.luau zh label: " .. k)
    assert(#v > 0, "empty ui.luau zh label: " .. k)
    uiZh[k] = v
end
for k in pairs(uiEn) do assert(uiZh[k] ~= nil, "missing ui.luau zh label: " .. k) end
for k in pairs(uiZh) do assert(uiEn[k] ~= nil, "missing ui.luau en label: " .. k) end

print(string.format("Bilingual dictionary audit passed (%d locale keys, UI labels matched)", enCount))
