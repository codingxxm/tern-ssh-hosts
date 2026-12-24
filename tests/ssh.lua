-- Verify OpenSSH arguments, ControlMaster/ControlPath limits, askpass env,
-- and Windows branching without opening network sockets.
local files, hashes, serial, writes = {}, {}, 0, 0
local envVars = {}
local tern = {
    runtime = {os = "macos"},
    plugin = {data = "/Users/example/Library/Application Support/Tern/plugin-data/tern-ssh-hosts"},
    getenv = function(name) return envVars[name] end,
    sha256 = function(body)
        if not hashes[body] then
            serial = serial + 1
            hashes[body] = string.format("%08x", serial) .. string.rep("a", 56)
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
package.loaded["./askpass"] = dofile("askpass.luau")
local ssh = dofile("ssh.luau")

local records = {
    {id="a", name="First jump", host="192.0.2.1", user="alice", port=2200,
        identity="/tmp/first key", bastion=true, hasPassword=true},
    {id="b", name="Second jump", host="2001:db8::2", port=22, jump="a",
        identity="~/.ssh/second%key", bastion=true},
    {id="c", name="Target", host="target.example", user="bob", port=2222, jump="b", hasPassword=true},
    {id="d", name="Other", host="other.example"},
    {id="e", name="NoMux", host="nomux.example", multiplex=false},
    {id="altb", name="Alt jump", host="198.51.100.1", bastion=true},
    {id="sameip1", name="Lab A", host="10.0.0.5", jump="a"},
    {id="sameip2", name="Lab B", host="10.0.0.5", jump="altb"},
}

local function has(body, part)
    assert(body:find(part, 1, true), part .. " missing from:\n" .. body)
end
local function lacks(body, part)
    assert(not body:find(part, 1, true), part .. " unexpectedly present in:\n" .. body)
end
local function occurrences(body, part)
    local n, pos = 0, 1
    while true do
        local found = body:find(part, pos, true)
        if not found then return n end
        n, pos = n+1, found+#part
    end
end

-- Direct macOS connection with default multiplexing
local direct = assert(ssh.prepare(records, "d", false))
assert(direct.alias == "tern-ssh-d" and direct.argv[1] == "tern" and direct.argv[2] == "ssh")
assert(direct.argv[3] == "-F" and direct.argv[4] == direct.path and direct.argv[5] == direct.alias)
assert(direct.needsMuxDir == true)
assert(direct.controlDir and direct.controlDir:match("^/tmp/tsh%-[0-9a-f]+$"))
has(direct.command, "'"..direct.path.."'")
has(files[direct.path], "HostName other.example")
has(files[direct.path], "StrictHostKeyChecking ask")
has(files[direct.path], "ControlMaster auto")
has(files[direct.path], "ControlPersist 10m")
has(files[direct.path], "ControlPath " .. direct.controlPaths.d)
assert(ssh.expandedControlPathLength(direct.controlPaths.d) <= ssh.MAX_CONTROL_PATH_BYTES)
assert(ssh.expandedControlPathLength(direct.controlPaths.d) + 17 < 104)
lacks(files[direct.path], "ProxyCommand")
lacks(files[direct.path], "Target")
lacks(files[direct.path], "Include")

-- Per-host multiplex = false disables ControlMaster
local nomux = assert(ssh.prepare(records, "e", false))
assert(nomux.needsMuxDir == false)
has(files[nomux.path], "ControlMaster no")
has(files[nomux.path], "ControlPath none")
lacks(files[nomux.path], "ControlMaster auto")
lacks(files[nomux.path], "ControlPersist")

-- Multi-hop macOS connection with askpassPath
local route = assert(ssh.prepare(records, "c", false, {askpassPath = "/tmp/tsh-00000001/ap-1/askpass"}))
local body = assert(files[route.path])
has(body, "Host tern-ssh-c\n    HostName target.example")
has(body, "    User bob\n    Port 2222")
has(body, "Host tern-ssh-b\n    HostName 2001:db8::2")
has(body, "Host tern-ssh-a\n    HostName 192.0.2.1")
has(body, 'IdentityFile "/tmp/first key"')
has(body, 'IdentityFile "~/.ssh/second%%key"')
has(body, "ProxyCommand env TERN_SSH_HOP=a /usr/bin/ssh -F '"..route.path.."' -W '[%h]:%p' tern-ssh-a")
has(body, "ProxyCommand env TERN_SSH_HOP=b /usr/bin/ssh -F '"..route.path.."' -W '[%h]:%p' tern-ssh-b")
lacks(body, "Host tern-ssh-d")
lacks(body, "/ap-1/askpass") -- snapshot never contains ephemeral askpass paths
assert(occurrences(body, "BatchMode no") == 3)
assert(occurrences(body, "StrictHostKeyChecking ask") == 3)
assert(occurrences(body, "ControlMaster auto") == 3)
assert(occurrences(body, "ControlPersist 10m") == 3)
for _, hopId in ipairs({"a", "b", "c"}) do
    assert(route.controlPaths[hopId], "missing ControlPath for " .. hopId)
    assert(ssh.expandedControlPathLength(route.controlPaths[hopId]) <= ssh.MAX_CONTROL_PATH_BYTES)
end
has(route.command, "env 'SSH_ASKPASS=/tmp/tsh-00000001/ap-1/askpass' 'SSH_ASKPASS_REQUIRE=force' 'TERN_SSH_HOP=c' 'tern' 'ssh' '-F'")

-- Same internal IP behind different jump hosts must NEVER collide on ControlPath,
-- while a shared bastion reuses the same ControlPath across routes.
local labA = assert(ssh.prepare(records, "sameip1", false))
local labB = assert(ssh.prepare(records, "sameip2", false))
assert(labA.controlPaths.sameip1 ~= labB.controlPaths.sameip2)
assert(labA.controlPaths.a == route.controlPaths.a)

-- Deduplicated immutable snapshots
local before = writes
assert(ssh.prepare(records, "c", false).path == route.path and writes == before)

-- Test mode without passwords: BatchMode yes, NumberOfPasswordPrompts 0, no ControlMaster reuse
local probe = assert(ssh.prepare(records, "c", true))
local testConfig = files[probe.path]
assert(probe.path ~= route.path and probe.command == nil and probe.env == nil)
assert(probe.needsMuxDir == false)
assert(probe.argv[1] == "/usr/bin/ssh" and probe.argv[2] == "-F" and probe.argv[3] == probe.path)
assert(probe.argv[4] == "-T" and probe.argv[5] == "tern-ssh-c")
assert(probe.argv[6] == "exit" and probe.argv[7] == "0")
assert(probe.timeout_ms >= 20000 and probe.timeout_ms <= 120000)
assert(occurrences(testConfig, "BatchMode yes") == 3)
assert(occurrences(testConfig, "NumberOfPasswordPrompts 0") == 3)
assert(occurrences(testConfig, "StrictHostKeyChecking yes") == 3)
assert(occurrences(testConfig, "ConnectTimeout 7") == 3)
assert(occurrences(testConfig, "ControlMaster no") == 3)
assert(occurrences(testConfig, "ControlPath none") == 3)
lacks(testConfig, "ControlMaster auto")
lacks(testConfig, "ControlPersist")
lacks(testConfig, "StrictHostKeyChecking no")
lacks(testConfig, "StrictHostKeyChecking accept-new")
assert(files[route.path] == body)

-- Test mode WITH saved passwords on hops a and c (hop b has no saved password)
local pwProbe = assert(ssh.prepare(records, "c", true, {
    askpassPath = "/tmp/tsh-00000001/ap-2/askpass",
    passwordHops = {a = true, c = true},
}))
local pwTestConfig = files[pwProbe.path]
assert(pwProbe.path ~= probe.path and pwProbe.command == nil)
assert(pwProbe.env and pwProbe.env.SSH_ASKPASS == "/tmp/tsh-00000001/ap-2/askpass")
assert(pwProbe.env.SSH_ASKPASS_REQUIRE == "force" and pwProbe.env.TERN_SSH_HOP == "c")
assert(occurrences(pwTestConfig, "ControlMaster no") == 3)
assert(occurrences(pwTestConfig, "ControlPath none") == 3)
lacks(pwTestConfig, "ControlMaster auto")
assert(occurrences(pwTestConfig, "BatchMode no") == 2)
assert(occurrences(pwTestConfig, "BatchMode yes") == 1)
assert(occurrences(pwTestConfig, "NumberOfPasswordPrompts 1") == 2)
assert(occurrences(pwTestConfig, "NumberOfPasswordPrompts 0") == 1)
assert(occurrences(pwTestConfig, "StrictHostKeyChecking yes") == 3)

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

-- Linux with short XDG_RUNTIME_DIR uses it; overly long XDG_RUNTIME_DIR falls back to /tmp.
tern.runtime.os = "linux"
tern.plugin.data = "/home/user/.local/share/tern/plugin-data/tern-ssh-hosts"
envVars.XDG_RUNTIME_DIR = "/run/user/1000"
local linuxShort = assert(ssh.prepare(records, "d", false))
assert(linuxShort.controlDir:match("^/run/user/1000/tsh%-[0-9a-f]+$"))
assert(ssh.expandedControlPathLength(linuxShort.controlPaths.d) <= ssh.MAX_CONTROL_PATH_BYTES)

envVars.XDG_RUNTIME_DIR = "/run/user/very-long-custom-runtime-directory-name-1234567890"
local linuxLong = assert(ssh.prepare(records, "d", false))
assert(linuxLong.controlDir:match("^/tmp/tsh%-[0-9a-f]+$"))
assert(ssh.expandedControlPathLength(linuxLong.controlPaths.d) <= ssh.MAX_CONTROL_PATH_BYTES)

-- Windows skips Unix socket ControlMaster directives in connect mode and omits env wrapper
tern.runtime.os = "windows"
tern.plugin.data = "C:\\Users\\Test User\\AppData\\Local\\Tern\\plugin-data\\tern-ssh-hosts"
local windows = assert(ssh.prepare(records, "c", false))
assert(windows.argv[1] == "ssh.exe" and windows.command:sub(1, 8) == "ssh.exe ")
assert(windows.needsMuxDir == false and windows.controlDir == nil)
has(windows.command, '"' .. windows.path .. '"')
has(windows.path, "C:/Users/Test User/")
has(files[windows.path], 'ProxyCommand ssh.exe -F "'..windows.path..'" -W "[%h]:%p" tern-ssh-a')
lacks(files[windows.path], "ControlMaster")
lacks(files[windows.path], "ControlPath")
lacks(files[windows.path], "ControlPersist")
lacks(files[windows.path], "TERN_SSH_HOP")
local windowsTest = assert(ssh.prepare(records, "c", true, {
    askpassPath = "/ignored/on/windows",
    passwordHops = {c = true},
}))
assert(windowsTest.argv[1] == "ssh.exe" and windowsTest.env == nil)
has(files[windowsTest.path], "BatchMode yes")
has(files[windowsTest.path], "NumberOfPasswordPrompts 0")
has(files[windowsTest.path], "ControlMaster no")
has(files[windowsTest.path], "ControlPath none")

tern.plugin.data = "C:/Users/$danger/AppData"
local unsafe, why = ssh.prepare(records, "c", false)
assert(unsafe == nil and why == "config_error")

print("Direct and multi-hop OpenSSH config, ControlPath limits, askpass env, test, and Windows checks passed")
