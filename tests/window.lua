-- Exercise the controller with the actual profile store and a process double.
local store, mounted, commands, process, launched, picker, picked = {}, nil, {}, nil, nil, nil, nil
local now = 1000
local tabName, retry, tabReady = nil, nil, true
local tern = {
    runtime={os="macos"},
    i18n={locale=function() return "en" end, t=function(k) return k end},
    kv={get=function(k) return store[k] end, set=function(k,v) store[k]=v end},
    json={array=function(v) return v end},
    ui={
        mount=function(id, spec) assert(id=="manager"); mounted=spec end,
        update=function(id, model) assert(mounted and id=="manager"); mounted.model=model end,
        unmount=function(id) assert(id=="manager"); mounted=nil end,
    },
    process={run=function(argv, opts, complete)
        assert(argv[1]=="fixture" and opts.timeout_ms==23000)
        process={argv=argv, complete=complete}
    end},
    timer=function(ms, callback)
        assert(ms==100)
        retry=callback
    end,
    now=function() return now end,
    command=function(command) commands[command.id]=command end,
    chrome={status=function(fn) assert(fn()[1].command=="plugin.tern-ssh-hosts.manage") end},
    on=function() end,
}
package.loaded.tern=tern
local profiles=dofile("profiles.luau")
package.loaded["./profiles"]=profiles
package.loaded["./ssh"]={prepare=function(list,id,testing)
    local chain=assert(profiles.chain(list,id))
    return {argv={"fixture",id,tostring(#chain)},command="fixture "..id, timeout_ms=23000}
end}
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
    toast=function() error("unexpected toast") end,
}
dofile("window.luau")
assert(commands.manage.keys[1]=="ctrl+cmd+j")
commands.manage.run(cx)
assert(mounted and #mounted.model.profiles==0)
local function action(op,value)
    mounted.event({ev="action",key=op,value=value or ""},cx)
end
local function add(name,host,jump,bastion)
    action("add")
    action("field:name",name)
    action("field:host",host)
    action("field:group","QA")
    if jump then action("field:jump",jump) end
    action("field:bastion",bastion and "1" or "0")
    action("save")
    assert(mounted.model.form==nil)
    return mounted.model.selected
end
local gateway=add("Gateway","gateway.example",nil,true)
assert(profiles.find(mounted.model.profiles,gateway).bastion)
local target=add("App","app.example",gateway,false)
assert(profiles.find(mounted.model.profiles,target).jump==gateway)
action("test",target)
assert(process.argv[2]==target and process.argv[3]=="2")
assert(mounted.model.results[target].state=="running")
now=2400
process.complete({status=255,stderr="Permission denied (publickey)."})
assert(mounted.model.results[target].message=="test_auth")
assert(mounted.model.results[target].elapsed==1.4)
action("test",target)
process.complete({status=0})
assert(mounted.model.results[target].message=="test_ok")
action("delete",gateway)
assert(mounted.model.confirmDelete==gateway)
action("deleteConfirm",gateway)
assert(mounted.model.notice.text=="profile_in_use")
assert(#mounted.model.profiles==2)
action("test",target)
local late=process.complete
action("edit",target)
action("field:jump","")
action("save")
late({status=0})
assert(not mounted.model.results[target])
action("delete",gateway)
action("cancelDelete",gateway)
assert(not mounted.model.confirmDelete)
action("delete",gateway)
action("deleteConfirm",gateway)
assert(#mounted.model.profiles==1)
action("connect",target)
assert(launched=="fixture "..target and mounted==nil)
assert(tabName=="App")
commands.quick.run(cx)
assert(picker.items[1].id==target and picker.items[1].group=="recent")
tabReady, tabName=false,nil
picked(picker.items[1],nil,cx)
assert(launched=="fixture "..target and retry and not tabName)
tabReady=true
retry(cx)
assert(tabName=="App")
tabName="My custom name"
picked(picker.items[1],nil,cx)
assert(tabName=="My custom name")
print("Host manager controller, jump dependencies, test states, stale results, local launch and quick picker passed")
