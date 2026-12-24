-- Ephemeral POSIX SSH_ASKPASS runtime and keychain credential helpers.
-- Passwords live in tern.secrets (system keychain) and are passed into the
-- setup helper only over stdin under umask 077; they never appear in kv.json,
-- SSH config files, or process argv.
local tern = require("tern")
local M = {}

M.MAX_PASSWORD_BYTES = 4096

local runSerial = 0

local function validId(id)
    return type(id) == "string" and #id <= 64 and id:match("^[a-z0-9][a-z0-9_-]*$") ~= nil
end

function M.supports(platform)
    local osName = platform or (tern.runtime and tern.runtime.os)
    return osName == "macos" or osName == "linux"
end

function M.secretKey(id)
    if not validId(id) then return nil, "invalid_id" end
    if #id <= 61 then
        return "pw." .. id
    end
    local digest = tern.sha256(id)
    if type(digest) ~= "string" or #digest < 61 then
        return nil, "secret_error"
    end
    return "pw." .. digest:sub(1, 61):lower()
end

function M.validatePassword(value)
    if value == nil or value == "" then return true end
    if type(value) ~= "string" or #value > M.MAX_PASSWORD_BYTES
        or not utf8.len(value) or value:find("[\r\n%z]") then
        return false, "invalid_password"
    end
    return true
end

function M.controlBaseDir(dataDir, platform, getenv)
    local osName = platform or (tern.runtime and tern.runtime.os)
    if not M.supports(osName) then return nil end
    if type(dataDir) ~= "string" or dataDir == "" then return nil end
    local normalized = dataDir:gsub("/+$", "")
    local digest = tern.sha256(normalized)
    if type(digest) ~= "string" or not digest:match("^[a-fA-F0-9]+$") or #digest < 8 then
        return nil
    end
    local tag = "tsh-" .. digest:sub(1, 8):lower()
    if osName == "linux" then
        local envFn = getenv or tern.getenv
        local xdg = type(envFn) == "function" and envFn("XDG_RUNTIME_DIR") or nil
        if type(xdg) == "string" and xdg ~= "" then
            xdg = xdg:gsub("/+$", "")
            if xdg:sub(1, 1) == "/" and not xdg:find("[%s%c%z'\"%%\\]") then
                local candidate = xdg .. "/" .. tag
                -- Keep base dir <= 34 bytes so <base>/<8hex>-%C (40B) + 17B OpenSSH
                -- atomic temp suffix stays comfortably below the 104B sun_path limit.
                if #candidate <= 34 then
                    return candidate
                end
            end
        end
    end
    return "/tmp/" .. tag
end

local ASKPASS_SCRIPT = [[#!/bin/sh
set -eu
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PROMPT=${1:-}
MODE=$(cat "$DIR/mode" 2>/dev/null || printf 'test')

lower() {
    printf '%s' "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]'
}

tty_prompt() {
    hide=$1
    [ "$MODE" = "connect" ] || exit 1
    [ -r /dev/tty ] && [ -w /dev/tty ] || exit 1
    printf '%s' "$PROMPT" >/dev/tty
    if [ "$hide" = "1" ]; then
        stty -echo </dev/tty 2>/dev/null || true
        trap 'stty echo </dev/tty 2>/dev/null || true' EXIT INT TERM HUP
        if IFS= read -r ans </dev/tty; then
            printf '\n' >/dev/tty
            stty echo </dev/tty 2>/dev/null || true
            trap - EXIT INT TERM HUP
            printf '%s\n' "$ans"
            exit 0
        else
            printf '\n' >/dev/tty
            stty echo </dev/tty 2>/dev/null || true
            trap - EXIT INT TERM HUP
            exit 1
        fi
    else
        if IFS= read -r ans </dev/tty; then
            printf '%s\n' "$ans"
            exit 0
        fi
        exit 1
    fi
}

LPROMPT=$(lower "$PROMPT")
PADDED=" $LPROMPT "

# Never feed a saved host password to host-key verification prompts.
case "$LPROMPT" in
    *"continue connecting"*|*"authenticity of host"*|*"fingerprint"*|*"(yes/no"*|*"known_hosts"*)
        tty_prompt 0
        ;;
esac

# Never feed a saved host password to key passphrase or 2FA/OTP prompts.
case "$LPROMPT" in
    *"passphrase"*|*"verification code"*|*"one-time"*|*"otp"*|*"token"*|*"duo"*|*"2fa"*)
        tty_prompt 1
        ;;
esac

# Only supply saved passwords to password prompts.
case "$LPROMPT" in
    *password*|*passwd*)
        ;;
    *)
        tty_prompt 1
        ;;
esac

HOP=""
if [ -n "${TERN_SSH_HOP:-}" ]; then
    case "$TERN_SSH_HOP" in
        *[!a-z0-9_-]*) ;;
        *) HOP="$TERN_SSH_HOP" ;;
    esac
fi

if [ -z "$HOP" ] && [ -r "$DIR/map" ]; then
    ALIAS_MATCH=""
    ALIAS_COUNT=0
    UH_MATCH=""
    UH_COUNT=0
    HOST_MATCH=""
    HOST_COUNT=0
    while IFS='|' read -r hid halias huser hhost; do
        [ -n "$hid" ] || continue
        lalias=$(lower "$halias")
        luser=$(lower "$huser")
        lhost=$(lower "$hhost")
        case "$PADDED" in
            *[!a-z0-9_-]"$lalias"[!a-z0-9_-]*)
                ALIAS_MATCH="$hid"
                ALIAS_COUNT=$((ALIAS_COUNT + 1))
                ;;
        esac
        if [ -n "$luser" ] && [ -n "$lhost" ]; then
            case "$lhost" in
                *:*)
                    case "$PADDED" in
                        *[!a-z0-9_.@-]"$luser@$lhost"[!a-z0-9_.:-]*|*[!a-z0-9_.@-]"$luser@[$lhost]"[!a-z0-9_.-]*)
                            UH_MATCH="$hid"
                            UH_COUNT=$((UH_COUNT + 1))
                            ;;
                    esac
                    ;;
                *)
                    case "$PADDED" in
                        *[!a-z0-9_.@-]"$luser@$lhost"[!a-z0-9_.-]*)
                            UH_MATCH="$hid"
                            UH_COUNT=$((UH_COUNT + 1))
                            ;;
                    esac
                    ;;
            esac
        fi
        if [ -n "$lhost" ]; then
            case "$lhost" in
                *:*)
                    case "$PADDED" in
                        *[!a-z0-9_.:-]"$lhost"[!a-z0-9_.:-]*)
                            HOST_MATCH="$hid"
                            HOST_COUNT=$((HOST_COUNT + 1))
                            ;;
                    esac
                    ;;
                *)
                    case "$PADDED" in
                        *[!a-z0-9_.-]"$lhost"[!a-z0-9_.-]*)
                            HOST_MATCH="$hid"
                            HOST_COUNT=$((HOST_COUNT + 1))
                            ;;
                    esac
                    ;;
            esac
        fi
    done < "$DIR/map"

    if [ "$ALIAS_COUNT" -eq 1 ]; then
        HOP="$ALIAS_MATCH"
    elif [ "$UH_COUNT" -eq 1 ]; then
        HOP="$UH_MATCH"
    elif [ "$HOST_COUNT" -eq 1 ]; then
        HOP="$HOST_MATCH"
    else
        # Generic prompt (e.g. PAM "Password: ") with no user@host identifier:
        # fall back only when exactly one unused credential remains.
        case "$LPROMPT" in
            *@*) ;;
            *)
                ONLY_CRED=""
                CRED_COUNT=0
                for cf in "$DIR"/c.*; do
                    [ -f "$cf" ] || continue
                    ONLY_CRED=${cf##*/c.}
                    CRED_COUNT=$((CRED_COUNT + 1))
                done
                if [ "$CRED_COUNT" -eq 1 ]; then
                    HOP="$ONLY_CRED"
                fi
                ;;
        esac
    fi
fi

# Consume the matched hop's credential file once and remove it immediately.
if [ -n "$HOP" ] && [ -f "$DIR/c.$HOP" ] && [ ! -L "$DIR/c.$HOP" ]; then
    CRED="$DIR/c.$HOP"
    PW=""
    IFS= read -r PW < "$CRED" || true
    rm -f "$CRED"
    if [ -n "$PW" ]; then
        printf '%s\n' "$PW"
        exit 0
    fi
fi

tty_prompt 1
]]

local SETUP_SCRIPT = [[set -eu
umask 077
BASEDIR=$1
RUNDIR=$2
MODE=$3

if [ -z "$BASEDIR" ] || [ -L "$BASEDIR" ]; then
    exit 2
fi
mkdir -p "$BASEDIR"
if [ ! -d "$BASEDIR" ] || [ -L "$BASEDIR" ] || [ ! -O "$BASEDIR" ]; then
    exit 2
fi
chmod 700 "$BASEDIR"

# Clean up any stale askpass directories left behind by an unexpected exit.
find "$BASEDIR" -maxdepth 1 -type d -name 'ap-*' -mmin +10 -exec rm -rf {} + 2>/dev/null || true

if [ -n "$RUNDIR" ]; then
    case "$RUNDIR" in
        "$BASEDIR"/ap-*) ;;
        *) exit 3 ;;
    esac
    if [ -e "$RUNDIR" ] || [ -L "$RUNDIR" ]; then
        rm -rf "$RUNDIR"
    fi
    mkdir -p "$RUNDIR"
    if [ ! -d "$RUNDIR" ] || [ -L "$RUNDIR" ] || [ ! -O "$RUNDIR" ]; then
        exit 3
    fi
    chmod 700 "$RUNDIR"
    printf '%s\n' "$MODE" > "$RUNDIR/mode"
    : > "$RUNDIR/map"
    while IFS= read -r meta; do
        [ "$meta" = "--ASKPASS--" ] && break
        hid=${meta%%|*}
        rest=${meta#*|}
        halias=${rest%%|*}
        rest=${rest#*|}
        huser=${rest%%|*}
        rest=${rest#*|}
        hhost=${rest%%|*}
        haspw=${rest#*|}
        case "$hid" in
            ""|*[!a-z0-9_-]*) exit 4 ;;
        esac
        printf '%s|%s|%s|%s\n' "$hid" "$halias" "$huser" "$hhost" >> "$RUNDIR/map"
        if [ "$haspw" = "1" ]; then
            IFS= read -r pw
            printf '%s\n' "$pw" > "$RUNDIR/c.$hid"
        fi
    done
    cat > "$RUNDIR/askpass"
    chmod 700 "$RUNDIR/askpass"
fi
]]

function M.askpassScript()
    return ASKPASS_SCRIPT
end

function M.setupScript()
    return SETUP_SCRIPT
end

function M.buildPayload(chain, passwordsById)
    local lines = {}
    for _, p in ipairs(chain or {}) do
        if not validId(p.id) then return nil, "invalid_id" end
        local pw = passwordsById and passwordsById[p.id] or nil
        local hasPw = type(pw) == "string" and pw ~= ""
        if hasPw then
            local ok, err = M.validatePassword(pw)
            if not ok then return nil, err end
        end
        local alias = "tern-ssh-" .. p.id
        table.insert(lines, table.concat({p.id, alias, p.user or "", p.host or "", hasPw and "1" or "0"}, "|"))
        if hasPw then
            table.insert(lines, pw)
        end
    end
    table.insert(lines, "--ASKPASS--")
    return table.concat(lines, "\n") .. "\n" .. ASKPASS_SCRIPT
end

function M.newRunDir(baseDir)
    runSerial = runSerial + 1
    local suffix = string.format("%x-%x-%04x", os.time(), runSerial, math.random(0, 65535))
    return baseDir .. "/ap-" .. suffix
end

function M.hasPasswords(passwordsById)
    if type(passwordsById) ~= "table" then return false end
    for _, v in pairs(passwordsById) do
        if type(v) == "string" and v ~= "" then return true end
    end
    return false
end

function M.cleanup(runDir)
    if type(runDir) ~= "string" or runDir == "" then return end
    pcall(tern.fs.remove, runDir)
end

function M.prepareRuntime(opts, cb)
    if type(opts) ~= "table" or type(opts.baseDir) ~= "string" or opts.baseDir == "" then
        cb(nil, "config_error", nil)
        return
    end
    local withAskpass = M.hasPasswords(opts.passwords)
    local runDir, payload = "", ""
    if withAskpass then
        local built, err = M.buildPayload(opts.chain, opts.passwords)
        if not built then
            cb(nil, err or "config_error", nil)
            return
        end
        runDir = M.newRunDir(opts.baseDir)
        payload = built
    end
    local mode = opts.mode == "test" and "test" or "connect"
    local ok = pcall(tern.process.run,
        {"/bin/sh", "-c", SETUP_SCRIPT, "--", opts.baseDir, runDir, mode},
        {stdin = payload, timeout_ms = 5000},
        function(result, cx)
            if not result or result.status ~= 0 then
                if runDir ~= "" then M.cleanup(runDir) end
                cb(nil, "config_error", cx)
                return
            end
            cb({
                baseDir = opts.baseDir,
                runDir = runDir ~= "" and runDir or nil,
                askpassPath = runDir ~= "" and (runDir .. "/askpass") or nil,
            }, nil, cx)
        end)
    if not ok then
        if runDir ~= "" then M.cleanup(runDir) end
        cb(nil, "config_error", nil)
    end
end

return M
