-- Exercise the controller with the actual profile store, secrets double,
-- askpass runtime double, and process double.
local store, secrets, mounted, commands, process, launched, picker, picked = {}, {}, nil, {}, nil, nil, nil, nil
local now = 1000
local tabName, retry, tabReady = nil, nil, true
local timers, cleanedDirs, toasts, unloadHandler = {}, {}, {}, nil
local failSecretSet, failSecretGet, failKvSet = false, false, false
local runtimePrepared = {}
local paneClosed, hints = nil, {}

local function awaitable(val, err)
    return {
        next = function(_, fn)
            fn(val, err, nil)
        end,
    }
end

local tern = {
    runtime={os="macos"},
    plugin={data="/tmp/tern-test-data"},
    sha256=function() return "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" end,
    i18n={locale=function() return "en" end, t=function(k) return k end},
    kv={
        get=function(k) return store[k] end,
        set=function(k,v)
            if failKvSet then error("kv write failed") end
            store[k]=v
        end,
    },
    secrets={
        get=function(name)
            if failSecretGet then return awaitable(nil, "keychain locked") end
            return awaitable(secrets[name], nil)
        end,
        set=function(name, val)
            if failSecretSet then return awaitable(nil, "keychain write denied") end
            secrets[name] = val
            return awaitable(nil, nil)
        end,
    },
    fs={
        exists=function(path) return hints[path] ~= nil end,
        read=function(path) return hints[path] end,
        write=function(path, data) hints[path] = data end,
        remove=function(path) hints[path] = nil; table.insert(cleanedDirs, path) end,
    },
    json={array=function(v) return v end,encode=function(v) return v end},
    ui={
        mount=function(id, spec) assert(id=="manager"); mounted=spec end,
        update=function(id, model) assert(mounted and id=="manager"); mounted.model=model end,
        unmount=function(id) assert(id=="manager"); mounted=nil end,
    },
    process={run=function(argv, opts, complete)
        if argv[1] == "/bin/sh" then
            -- askpass.prepareRuntime helper call
            table.insert(runtimePrepared, {argv=argv, opts=opts})
            complete({status=0, stdout="", stderr=""})
            return
        end
        assert(argv[1]=="fixture" and opts.timeout_ms==23000)
        process={argv=argv, opts=opts, complete=complete}
    end},
    timer=function(ms, callback)
        if ms == 100 then
            retry=callback
        else
            table.insert(timers, {ms=ms, fn=callback})
        end
    end,
    now=function() return now end,
    command=function(command) commands[command.id]=command end,
    chrome={status=function(fn) assert(fn()[1].command=="plugin.tern-ssh-hosts.manage") end},
    on=function(ev, fn)
        if ev == "unload" then unloadHandler = fn end
        if ev == "pane_closed" then paneClosed = fn end
    end,
}
package.loaded.tern=tern
local profiles=dofile("profiles.luau")
package.loaded["./profiles"]=profiles
local askpass=dofile("askpass.luau")
package.loaded["./askpass"]=askpass
package.loaded["./ssh"]={
    supportsAskpass=function(osName)
        local o = osName or tern.runtime.os
        return o == "macos" or o == "linux"
    end,
    prepare=function(list,id,testing,opts)
        local chain=assert(profiles.chain(list,id))
        local env
        local cmd = "fixture " .. id
        if opts and opts.askpassPath then
            if testing then
                env = {SSH_ASKPASS=opts.askpassPath, SSH_ASKPASS_REQUIRE="force", TERN_SSH_HOP=id}
            else
                cmd = "env SSH_ASKPASS=" .. opts.askpassPath .. " fixture " .. id
            end
        end
        return {argv={"fixture",id,tostring(#chain)}, command=cmd, env=env, timeout_ms=23000,
                chain=chain, alias="tern-ssh-"..id, path="/fixture/ssh-connect-"..string.rep("a",64)..".config"}
    end,
}

local cx={
    hosts={terminal=function(_,host,launch)
        assert(host=="local")
        launched=launch.command
        return 42
    end},
    session={
        tab_of=function(_,pane) assert(pane==42); return tabReady and 73 or nil end,
        tabs=function() return {{id=73,panes=1,name=tabName}} end,
    },
    layout={name_tab=function(_,id,name)
        assert(id==73)
        tabName=name
    end},
    pick=function(_,opts)
        picker=opts
        return {next=function(_,f) picked=f end}
    end,
    toast=function(_, level, msg)
        table.insert(toasts, {level=level, msg=msg})
    end,
}

dofile("window.luau")
assert(commands.manage.keys[1]=="ctrl+cmd+j")
commands.manage.run(cx)
assert(mounted and #mounted.model.profiles==0)

local function action(op,value)
    mounted.event({ev="action",key=op,value=value or ""},cx)
end
local function add(name,host,jump,bastion,password)
    action("add")
    action("field:name",name)
    action("field:host",host)
    action("field:group","QA")
    if jump then action("field:jump",jump) end
    action("field:bastion",bastion and "1" or "0")
    if password then action("field:password",password) end
    action("save")
    assert(mounted.model.form==nil, "save failed: " .. tostring(mounted.model.notice and mounted.model.notice.text))
    return mounted.model.selected
end

-- 1. Save bastion WITH password -> stored in tern.secrets, NEVER in kv.json
local gateway=add("Gateway","gateway.example",nil,true,"gw-secret!")
local gwRec = profiles.find(mounted.model.profiles,gateway)
assert(gwRec.bastion and gwRec.hasPassword == true and gwRec.multiplex == true)
assert(gwRec.password == nil)
assert(secrets[askpass.secretKey(gateway)] == "gw-secret!")
for _, rec in ipairs(store.profiles) do
    assert(rec.password == nil and rec.clearPassword == nil)
end

-- 2. Validation failure on save must NOT touch tern.secrets
action("add")
action("field:name","BadHost")
action("field:host","not a host!!")
action("field:password","never-saved")
action("save")
assert(mounted.model.form ~= nil and mounted.model.notice.text == "invalid_host")
for _, v in pairs(secrets) do assert(v ~= "never-saved") end
action("cancel")

-- 3. Edit host leaving password empty -> keeps existing secret; edit form never exposes secret
action("edit", gateway)
assert(mounted.model.form.password == "" and mounted.model.form.hasPassword == true)
action("field:group", "Core")
action("save")
assert(mounted.model.form == nil)
assert(secrets[askpass.secretKey(gateway)] == "gw-secret!")
assert(profiles.find(mounted.model.profiles, gateway).hasPassword == true)

-- 4. Edit host with new password -> overwrites secret
action("edit", gateway)
action("field:password", "gw-secret-2")
action("save")
assert(secrets[askpass.secretKey(gateway)] == "gw-secret-2")

-- 5. Add target via gateway (with its own password), test connection uses askpass env & cleans up
local target=add("App","app.example",gateway,false,"app-secret")
assert(profiles.find(mounted.model.profiles,target).jump==gateway)
assert(secrets[askpass.secretKey(target)] == "app-secret")

local cleanedBefore = #cleanedDirs
action("test",target)
assert(process.argv[2]==target and process.argv[3]=="2")
assert(process.opts.env and process.opts.env.SSH_ASKPASS and process.opts.env.SSH_ASKPASS_REQUIRE == "force")
assert(process.opts.env.TERN_SSH_HOP == target)
-- Verify password never appears in process argv or env
for _, a in ipairs(process.argv) do
    assert(not a:find("app-secret", 1, true) and not a:find("gw-secret", 1, true))
end
assert(mounted.model.results[target].state=="running")
now=2400
process.complete({status=255,stderr="Permission denied (publickey,password)."})
assert(mounted.model.results[target].message=="test_auth_password")
assert(mounted.model.results[target].elapsed==1.4)
assert(#cleanedDirs == cleanedBefore + 1, "test did not immediately clean up askpass runDir")

-- 6. Successful password test
action("test",target)
process.complete({status=0})
assert(mounted.model.results[target].message=="test_ok")

-- 7. Keychain read failure during test surfaces secret_read_failed cleanly
failSecretGet = true
action("test", target)
assert(mounted.model.results[target].state == "error" and mounted.model.results[target].message == "secret_read_failed")
failSecretGet = false

-- 8. Deleting a bastion in use MUST NOT delete its keychain password
action("delete",gateway)
assert(mounted.model.confirmDelete==gateway)
action("deleteConfirm",gateway)
assert(mounted.model.notice.text=="profile_in_use")
assert(#mounted.model.profiles==2)
assert(secrets[askpass.secretKey(gateway)] == "gw-secret-2")

-- 8b. Production overrides limited queries. Only this pane gets the route hint.
action("edit",target)
action("field:askPolicy","restricted")
action("field:production","1")
assert(mounted.model.form.askPolicy=="ask")
action("field:askPolicy","chat")
action("save")
action("connect",target)
local hintPath = "/tmp/tern-test-data/ask-pane-42.json"
local hint = assert(hints[hintPath])
assert(hint.version==1 and hint.pane==42 and hint.alias=="tern-ssh-"..target)
assert(hint.production and hint.policy=="chat" and hint.route[1]=="Gateway" and hint.route[2]=="App")
for k,v in pairs(hint) do
    assert(({version=1,pane=1,alias=1,config=1,route=1,production=1,policy=1})[k])
    assert(type(v)~="string" or not v:find("secret",1,true))
end
paneClosed({pane=43})
assert(hints[hintPath])
paneClosed({pane=42})
assert(not hints[hintPath])
timers[#timers].fn() -- expire this connection's askpass runtime
commands.manage.run(cx)
tabName=nil

-- 9. Clear password explicitly via clearPassword
action("edit", target)
action("field:clearPassword", "1")
action("save")
assert(secrets[askpass.secretKey(target)] == nil)
assert(profiles.find(mounted.model.profiles, target).hasPassword == false)

-- 10. Non-password test uses test_auth (original non-interactive message)
action("edit", target)
action("field:jump", "")
action("save")
action("test", target)
assert(process.opts.env == nil)
process.complete({status=255, stderr="Permission denied (publickey)."})
assert(mounted.model.results[target].message == "test_auth")

-- 11. Stale result ignored after edit
action("test",target)
local late=process.complete
action("edit",target)
action("field:group","Updated")
action("save")
late({status=0})
assert(not mounted.model.results[target])

-- 12. Keychain write failure leaves KV untouched
failSecretSet = true
action("add")
action("field:name", "FailKeychain")
action("field:host", "fail.example")
action("field:password", "pw123")
action("save")
assert(mounted.model.form ~= nil and mounted.model.notice.text == "secret_save_failed")
assert(#mounted.model.profiles == 2)
failSecretSet = false
action("cancel")

-- 13. KV save failure after keychain write rolls back new secret (no orphan!)
failKvSet = true
action("add")
action("field:name", "FailKv")
action("field:host", "failkv.example")
action("field:password", "rollback-pw")
action("save")
assert(mounted.model.form ~= nil and mounted.model.notice.text == "storage_error")
for _, v in pairs(secrets) do assert(v ~= "rollback-pw", "orphan secret left after kv failure") end
failKvSet = false
action("cancel")

-- 14. Deleting gateway (now unused) also deletes its keychain password
action("delete",gateway)
action("cancelDelete",gateway)
assert(not mounted.model.confirmDelete)
action("delete",gateway)
action("deleteConfirm",gateway)
assert(#mounted.model.profiles==1)
assert(secrets[askpass.secretKey(gateway)] == nil, "deleted host secret was not removed")

-- 15. Connect with saved password uses askpass + schedules cleanup timer + cleans up on unload
action("edit", target)
action("field:password", "conn-pw")
action("save")
local timersBefore = #timers
action("connect", target)
assert(launched:find("env SSH_ASKPASS=", 1, true) and mounted==nil)
assert(not launched:find("conn-pw", 1, true))
assert(tabName=="App")
assert(#timers == timersBefore + 1 and timers[#timers].ms == 120000)

-- Unload cleans up tracked askpass dirs
local cleanBeforeUnload = #cleanedDirs
unloadHandler()
assert(#cleanedDirs == cleanBeforeUnload + 1)

-- 16. Quick picker works
commands.quick.run(cx)
assert(picker.items[1].id==target and picker.items[1].group=="recent")
tabReady, tabName=false,nil
picked(picker.items[1],nil,cx)
assert(retry and not tabName)
tabReady=true
retry(cx)
assert(tabName=="App")
tabName="My custom name"
picked(picker.items[1],nil,cx)
assert(tabName=="My custom name")

-- 17. Windows connect with saved password falls back cleanly with info toast
tern.runtime.os = "windows"
local toastsBefore = #toasts
picked(picker.items[1], nil, cx)
assert(launched == "fixture " .. target)
assert(#toasts == toastsBefore + 1 and toasts[#toasts].msg == "windows_password_interactive")

print("Host manager controller, keychain password lifecycle, askpass connect/test, cleanup, rollback, and quick picker passed")
