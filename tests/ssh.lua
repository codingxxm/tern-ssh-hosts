-- Verify the exact OpenSSH arguments and configuration without opening sockets.
local files, hashes, serial, writes = {}, {}, 0, 0
local tern = {
    runtime = {os = "macos"},
    plugin = {data = "/tmp/Tern Application Support/SSH Hosts"},
    sha256 = function(body)
        if not hashes[body] then
            serial = serial + 1
            hashes[body] = string.format("%064x", serial)
        end
        return hashes[body]
    end,
    fs = {
        exists = function(path) return files[path] ~= nil end,
        read = function(path) return assert(files[path]) end,
        write = function(path, body) files[path], writes = body, writes + 1 end,
    },
}
package.loaded.tern = tern
package.loaded["./profiles"] = dofile("profiles.luau")
local ssh = dofile("ssh.luau")
local records = {
    {id="a", name="First jump", host="192.0.2.1", user="alice", port=2200,
        identity="/tmp/first key", bastion=true},
    {id="b", name="Second jump", host="2001:db8::2", port=22, jump="a",
        identity="~/.ssh/second%key", bastion=true},
    {id="c", name="Target", host="target.example", user="bob", port=2222, jump="b"},
    {id="d", name="Other", host="other.example"},
}
local function has(body, part)
    assert(body:find(part, 1, true), part .. " missing from " .. body)
end
local function lacks(body, part)
    assert(not body:find(part, 1, true), part .. " unexpectedly present")
end
local function occurrences(body, part)
    local n, pos = 0, 1
    while true do
        local found = body:find(part, pos, true)
        if not found then return n end
        n, pos = n+1, found+#part
    end
end
local direct = assert(ssh.prepare(records, "d", false))
assert(direct.alias == "tern-ssh-d" and direct.argv[1] == "tern" and direct.argv[2] == "ssh")
assert(direct.argv[3] == "-F" and direct.argv[4] == direct.path and direct.argv[5] == direct.alias)
has(direct.command, "'"..direct.path.."'")
has(files[direct.path], "HostName other.example")
has(files[direct.path], "StrictHostKeyChecking ask")
lacks(files[direct.path], "ProxyCommand")
lacks(files[direct.path], "Target")
lacks(files[direct.path], "Include")
local route = assert(ssh.prepare(records, "c", false))
local body = assert(files[route.path])
has(body, "Host tern-ssh-c\n    HostName target.example")
has(body, "    User bob\n    Port 2222")
has(body, "Host tern-ssh-b\n    HostName 2001:db8::2")
has(body, "Host tern-ssh-a\n    HostName 192.0.2.1")
has(body, 'IdentityFile "/tmp/first key"')
has(body, 'IdentityFile "~/.ssh/second%%key"')
has(body, "ProxyCommand /usr/bin/ssh -F '"..route.path.."' -W '[%h]:%p' tern-ssh-a")
has(body, "ProxyCommand /usr/bin/ssh -F '"..route.path.."' -W '[%h]:%p' tern-ssh-b")
lacks(body, "Host tern-ssh-d")
assert(occurrences(body, "BatchMode no") == 3)
assert(occurrences(body, "StrictHostKeyChecking ask") == 3)
local before = writes
assert(ssh.prepare(records, "c", false).path == route.path and writes == before)

local probe = assert(ssh.prepare(records, "c", true))
local testConfig = files[probe.path]
assert(probe.path ~= route.path and probe.command == nil)
assert(probe.argv[1] == "/usr/bin/ssh" and probe.argv[2] == "-F" and probe.argv[3] == probe.path)
assert(probe.argv[4] == "-T" and probe.argv[5] == "tern-ssh-c")
assert(probe.argv[6] == "exit" and probe.argv[7] == "0")
assert(probe.timeout_ms >= 20000 and probe.timeout_ms <= 120000)
assert(occurrences(testConfig, "BatchMode yes") == 3)
assert(occurrences(testConfig, "StrictHostKeyChecking yes") == 3)
assert(occurrences(testConfig, "ConnectTimeout 7") == 3)
assert(occurrences(testConfig, "ControlPath none") == 3)
lacks(testConfig, "StrictHostKeyChecking no")
lacks(testConfig, "StrictHostKeyChecking accept-new")
assert(files[route.path] == body)

-- Edits produce a fresh snapshot. Existing active connections keep theirs.
records[1].port = 2220
local edited = assert(ssh.prepare(records, "c", false))
assert(edited.path ~= route.path and files[route.path] == body)
has(files[edited.path], "Port 2220")
files[edited.path] = "corrupt"
local plan, err = ssh.prepare(records, "c", false)
assert(not plan and err == "config_error")
assert(files[edited.path] == "corrupt", "overwrote an existing config")

-- Apostrophes and percent tokens must never become shell syntax.
tern.plugin.data = "/tmp/Tern's 100% hosts"
local quoted = assert(ssh.prepare(records, "c", false))
has(quoted.command, "'/tmp/Tern'\\''s 100% hosts")
has(files[quoted.path], "'/tmp/Tern'\\''s 100%% hosts")
local prefix = quoted.path:match("^(.*)/")
assert(prefix == tern.plugin.data)

tern.runtime.os = "windows"
tern.plugin.data = "C:\\Users\\Test User\\AppData\\Local\\Tern\\plugin-data\\tern-ssh-hosts"
local windows = assert(ssh.prepare(records, "c", false))
assert(windows.argv[1] == "ssh.exe" and windows.command:sub(1, 8) == "ssh.exe ")
has(windows.command, '"' .. windows.path .. '"')
has(windows.path, "C:/Users/Test User/")
has(files[windows.path], 'ProxyCommand ssh.exe -F "'..windows.path..'" -W "[%h]:%p" tern-ssh-a')
local windowsTest = assert(ssh.prepare(records, "c", true))
assert(windowsTest.argv[1] == "ssh.exe")
tern.plugin.data = "C:/Users/$danger/AppData"
local unsafe, why = ssh.prepare(records, "c", false)
assert(unsafe == nil and why == "config_error")

print("Direct and multi-hop OpenSSH config, safe command/argv, test, and snapshot checks passed")
