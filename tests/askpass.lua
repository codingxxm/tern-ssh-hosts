-- Test askpass key naming, password validation, and real POSIX askpass script
-- matching, permission hardening, and one-time credential cleanup.
local hashes, serial = {}, 0
local tern = {
    runtime = {os = "macos"},
    sha256 = function(body)
        if not hashes[body] then
            serial = serial + 1
            hashes[body] = string.format("%064x", serial)
        end
        return hashes[body]
    end,
    fs = {
        remove = function(path)
            os.execute(string.format("rm -rf '%s'", path:gsub("'", "'\\''")))
        end,
    },
}
package.loaded.tern = tern
local askpass = dofile("askpass.luau")

-- Key naming & 64-char tern.secrets name bound
assert(askpass.secretKey("host1") == "pw.host1")
local longId = "h" .. string.rep("a", 63)
local longKey = assert(askpass.secretKey(longId))
assert(#longKey <= 64 and longKey:match("^[a-z0-9][a-z0-9._-]*$"))
assert(askpass.secretKey("") == nil)
assert(askpass.secretKey("../evil") == nil)

-- Password validation: preserve special characters, reject newlines/NUL/oversized
assert(askpass.validatePassword(""))
assert(askpass.validatePassword("  p@ss $HOME `id` 'q' \"dq\" \\n %s 中文  "))
assert(not askpass.validatePassword("line1\nline2"))
assert(not askpass.validatePassword("line1\rline2"))
assert(not askpass.validatePassword("nul\0byte"))
assert(not askpass.validatePassword(string.rep("x", askpass.MAX_PASSWORD_BYTES + 1)))

-- Execute the real POSIX setupScript & askpassScript in an isolated temp dir
local function shQuote(s)
    return "'" .. s:gsub("'", "'\\''") .. "'"
end

local function capture(cmd)
    local p = assert(io.popen(cmd, "r"))
    local out = p:read("*a")
    local ok, _, code = p:close()
    return ok and 0 or (code or 1), out
end

local rc, tmp = capture("mktemp -d")
assert(rc == 0)
tmp = tmp:gsub("%s+$", "")

local function cleanupTmp()
    os.execute("rm -rf " .. shQuote(tmp))
end

local ok, err = pcall(function()
    local baseDir = tmp .. "/mux"
    local runDir = baseDir .. "/ap-test1"
    local chain = {
        {id = "target", host = "target.example", user = "bob"},
        {id = "ab", host = "2001:db8::2", user = "ops"},
        {id = "a", host = "192.0.2.1", user = "alice"},
        {id = "nokey", host = "nokey.example", user = "charlie"},
    }
    local specialPw = "  p@ss $HOME `uname` 'single' \"double\" \\backslash %s 中文  "
    local passwords = {
        target = specialPw,
        ab = "jump-ab-pw",
        a = "jump-a-pw",
    }
    local payload = assert(askpass.buildPayload(chain, passwords))
    local payloadFile = tmp .. "/payload.in"
    local f = assert(io.open(payloadFile, "wb"))
    f:write(payload)
    f:close()

    local setupCmd = "/bin/sh -c " .. shQuote(askpass.setupScript())
        .. " -- " .. shQuote(baseDir) .. " " .. shQuote(runDir) .. " test < " .. shQuote(payloadFile)
    local setupRc, setupOut = capture(setupCmd .. " 2>&1")
    assert(setupRc == 0, "setup failed: " .. setupOut)

    -- Verify strict 0700 / 0600 permissions
    local function perm(path)
        local c, out = capture("stat -f '%Lp' " .. shQuote(path) .. " 2>/dev/null || stat -c '%a' " .. shQuote(path))
        assert(c == 0)
        return out:gsub("%s+$", "")
    end
    assert(perm(baseDir) == "700", "baseDir perm=" .. perm(baseDir))
    assert(perm(runDir) == "700", "runDir perm=" .. perm(runDir))
    assert(perm(runDir .. "/askpass") == "700", "askpass perm=" .. perm(runDir .. "/askpass"))
    assert(perm(runDir .. "/c.target") == "600", "cred perm=" .. perm(runDir .. "/c.target"))
    assert(perm(runDir .. "/map") == "600", "map perm=" .. perm(runDir .. "/map"))
    assert(perm(runDir .. "/mode") == "600", "mode perm=" .. perm(runDir .. "/mode"))

    local ap = runDir .. "/askpass"

    -- 1. Non-password prompts MUST NEVER receive any password or delete cred files
    for _, prompt in ipairs({
        "The authenticity of host 'target.example (192.0.2.9)' can't be established.\nED25519 key fingerprint is SHA256:abc.\nAre you sure you want to continue connecting (yes/no/[fingerprint])? ",
        "Enter passphrase for key '/Users/demo/.ssh/id_ed25519': ",
        "Verification code: ",
        "Enter OTP token: ",
    }) do
        local c, out = capture("TERN_SSH_HOP=target " .. shQuote(ap) .. " " .. shQuote(prompt))
        assert(c ~= 0 and out == "", "non-password prompt unexpectedly returned output: " .. out)
    end
    assert(io.open(runDir .. "/c.target", "rb") ~= nil, "c.target was deleted on non-password prompt")

    -- 2. TERN_SSH_HOP on a hop with NO saved password MUST NOT leak another hop's password
    local cNo, outNo = capture("TERN_SSH_HOP=nokey " .. shQuote(ap) .. " " .. shQuote("charlie@nokey.example's password: "))
    assert(cNo ~= 0 and outNo == "", "hop without password leaked credential")

    -- 3. TERN_SSH_HOP matches generic PAM "Password: " and preserves special chars verbatim
    local c1, out1 = capture("TERN_SSH_HOP=target " .. shQuote(ap) .. " " .. shQuote("Password: "))
    assert(c1 == 0 and out1 == specialPw .. "\n", "special password mismatch: " .. string.format("%q", out1))
    -- One-time consume: credential file is gone immediately, second call fails instead of looping
    assert(io.open(runDir .. "/c.target", "rb") == nil, "c.target was not deleted after consume")
    local c1b, out1b = capture("TERN_SSH_HOP=target " .. shQuote(ap) .. " " .. shQuote("Password: "))
    assert(c1b ~= 0 and out1b == "", "second call should fail after one-time consume")

    -- 4. Alias matching without TERN_SSH_HOP must not confuse tern-ssh-a with tern-ssh-ab
    local c2, out2 = capture("env -u TERN_SSH_HOP " .. shQuote(ap) .. " " .. shQuote("ops@tern-ssh-ab's password: "))
    assert(c2 == 0 and out2 == "jump-ab-pw\n", "alias ab mismatch: " .. out2)
    assert(io.open(runDir .. "/c.ab", "rb") == nil)

    -- 5. user@host:port matching without TERN_SSH_HOP
    local c3, out3 = capture("env -u TERN_SSH_HOP " .. shQuote(ap) .. " " .. shQuote("(alice@192.0.2.1:2200) Password: "))
    assert(c3 == 0 and out3 == "jump-a-pw\n", "user@host:port mismatch: " .. out3)
    assert(io.open(runDir .. "/c.a", "rb") == nil)

    -- 6. IPv6 host matching without TERN_SSH_HOP
    local runDir2 = baseDir .. "/ap-test2"
    local p2 = assert(askpass.buildPayload({{id = "v6", host = "2001:db8::2", user = "ops"}}, {v6 = "v6-pass"}))
    local f2 = assert(io.open(payloadFile, "wb")); f2:write(p2); f2:close()
    local s2 = capture("/bin/sh -c " .. shQuote(askpass.setupScript())
        .. " -- " .. shQuote(baseDir) .. " " .. shQuote(runDir2) .. " test < " .. shQuote(payloadFile))
    assert(s2 == 0)
    local cv6, outv6 = capture("env -u TERN_SSH_HOP " .. shQuote(runDir2 .. "/askpass") .. " " .. shQuote("ops@[2001:db8::2]:2222's password: "))
    assert(cv6 == 0 and outv6 == "v6-pass\n", "ipv6 match failed: " .. outv6)

    -- 7. Symlink baseDir is rejected
    local sym = tmp .. "/sym"
    os.execute("ln -s " .. shQuote(baseDir) .. " " .. shQuote(sym))
    local cSym = capture("/bin/sh -c " .. shQuote(askpass.setupScript()) .. " -- " .. shQuote(sym) .. " '' test 2>/dev/null")
    assert(cSym ~= 0, "symlink baseDir should be rejected")
end)

cleanupTmp()
assert(ok, err)
print("Askpass key naming, permissions, special-char fidelity, multi-hop matching, and one-time cleanup checks passed")
