-- Phoenix OS updater. Used by Settings > Updates and the shell's `update` command.
--
--   local update = require("update")
--   local info = update.check()            -- what's online vs what's installed
--   update.install(info, function(done, total, path) ... end)
--
-- Updates come from GitHub. Each install keeps a copy of the manifest it came
-- from in /system/manifest.txt; the "build" line in it changes whenever any
-- file does, so even untagged development changes show up as an update.
-- Accounts, settings and user files (/etc, /usr) are never touched.
local U = {}

U.REPO = "MADDXSTUDIOS/Phoenix-OS"
local LOCAL = "/system/manifest.txt"
local CONFIG = "/etc/update.cfg"

-- Only these places are ever written or cleaned up by an update.
local function managed(path)
    return path == "startup.lua" or path:match("^system/") or path:match("^lib/") or path:match("^apps/")
end

-- The file list: "# version = x", "# build = x", "# hash <path> <fingerprint>"
-- (one per file, so only changed files need downloading), then the paths.
local function parse(text)
    local m = { files = {}, hashes = {} }
    for line in (text or ""):gmatch("[^\r\n]+") do
        local key, value = line:match("^#%s*(%w+)%s*=%s*(%S+)")
        local hpath, hval = line:match("^#%s*hash%s+(%S+)%s+(%x+)%s*$")
        if hpath then
            m.hashes[hpath] = hval
        elseif key then
            m[key] = value
        elseif line:match("%S") and not line:match("^#") then
            m.files[#m.files + 1] = line
        end
    end
    return m
end
U.parse = parse

local function readFile(path)
    if not fs.exists(path) then return nil end
    local f = fs.open(path, "r")
    local data = f.readAll()
    f.close()
    return data
end

function U.installed()
    return parse(readFile(LOCAL))
end

-- Which branch to update from. "main" is the normal one; another branch (say "dev")
-- gets you work in progress.
-- Only development builds can follow another branch; releases always use main.
-- (Programs see this as phoenix.dev; the system's own update check as sys.dev.)
local function isDev()
    if phoenix then return phoenix.dev == true end
    return sys ~= nil and sys.dev == true
end

function U.getBranch()
    if not isDev() then return "main" end
    local cfg = textutils.unserialize(readFile(CONFIG) or "") or {}
    return type(cfg.branch) == "string" and cfg.branch or "main"
end

function U.setBranch(branch)
    if not isDev() then return false, "Only development builds can change branch" end
    if type(branch) ~= "string" or not branch:match("^[%w._/-]+$") then return false, "Bad branch name" end
    local f, err = fs.open(CONFIG, "w")
    if not f then return false, err end
    f.write(textutils.serialize({ branch = branch }))
    f.close()
    return true
end

local function get(url, binary)
    local res, err = http.get(url, nil, binary)
    if not res then return nil, err end
    local body = res.readAll()
    res.close()
    return body
end

-- GitHub's raw file server caches a branch for a few minutes, so a fresh push can
-- look like "no update". Asking the API for the branch's latest commit and
-- downloading from that commit avoids the cache. If the API is unreachable
-- (it allows 60 requests an hour per server), fall back to the branch itself.
local function resolve(branch)
    local body = get("https://api.github.com/repos/" .. U.REPO .. "/commits/" .. textutils.urlEncode(branch))
    local sha = body and body:match('"sha"%s*:%s*"(%x+)"')
    return sha or branch, sha
end

-- Returns { available, version, build, commit, branch, base, manifest, current } or nil, error.
-- quick = true (the background checks): skip asking GitHub's API for the latest
-- commit, which only allows 60 requests an hour per connection, and read the branch's
-- file list directly (GitHub may serve a copy up to 5 minutes old). Installing always
-- does the full check, so it gets exactly the newest files.
function U.check(branch, quick)
    if not http then return nil, "The http API is switched off on this server" end
    branch = branch or U.getBranch()
    local ref, sha = branch, nil
    if not quick then ref, sha = resolve(branch) end
    local base = "https://raw.githubusercontent.com/" .. U.REPO .. "/" .. ref .. "/"
    -- on the branch itself, a throwaway ?cb= gets past GitHub's few-minute cache
    -- (the same trick as the announcements)
    local bust = sha and "" or ("?cb=" .. tostring(os.epoch and os.epoch("utc") or os.time()))
    local text, err = get(base .. "manifest.txt" .. bust)
    if not text then return nil, "Couldn't reach the update server: " .. tostring(err) end
    local m = parse(text)
    if #m.files == 0 then return nil, "The update file list is empty" end
    local current = U.installed()
    return {
        available = m.build == nil or m.build ~= current.build,
        version = m.version, build = m.build, commit = sha and sha:sub(1, 7), branch = branch,
        base = base, manifest = text, files = m.files, hashes = m.hashes, current = current,
    }
end

-- Download everything first, then write, so a failed download changes nothing.
-- progress(done, total, path) is called as files arrive. Returns true or nil, error.
-- Inside Phoenix the install is handed to the system, which is the only thing
-- allowed to change system files without asking.
function U.install(info, progress)
    if phoenix and phoenix.installUpdate then return phoenix.installUpdate(info, progress) end
    local got, err = U.download(info, progress)
    if not got then return nil, err end
    return U.apply(info, got)
end

-- Which files an update needs: only new or changed ones, when both file lists have
-- fingerprints; everything when info.full is set (Repair) or the installed list has
-- none (installed by an older version).
local function lists(files, path)
    for _, f in ipairs(files or {}) do if f == path then return true end end
    return false
end

function U.changed(info)
    local new, old = info.hashes or {}, (info.current and info.current.hashes) or {}
    if info.full or next(old) == nil or next(new) == nil then return info.files, true end
    -- Going back to a version from before packing: every file comes down again as plain
    -- text, because that version can't read packed files.
    if not lists(info.files, "lib/pack.lua") and lists(info.current and info.current.files, "lib/pack.lua") then
        return info.files, true
    end
    local out = {}
    for _, path in ipairs(info.files) do
        if not new[path] or new[path] ~= old[path] or not fs.exists("/" .. path) then out[#out + 1] = path end
    end
    return out, false
end

-- Checks a download against its fingerprint, where it can (the system's own copy of
-- this library has sys.sha256; programs hand installing to the system anyway).
local sha = type(sys) == "table" and sys.sha256 or nil

function U.download(info, progress)
    local got = {}
    -- the packer first, so a new one is used for everything after it
    local want = {}
    for _, path in ipairs((U.changed(info))) do
        if path == "lib/pack.lua" then table.insert(want, 1, path) else want[#want + 1] = path end
    end
    for i, path in ipairs(want) do
        if not managed(path) then return nil, "Refusing to write " .. path end
        if progress then progress(i - 1, #want, path) end
        local body, err = get(info.base .. path, true)
        if not body then return nil, "Failed on " .. path .. ": " .. tostring(err) end
        local expect = info.hashes and info.hashes[path]
        if sha and expect and sha.hex(body):sub(1, #expect) ~= expect then
            return nil, path .. " didn't download properly. Nothing was changed; try again."
        end
        got[path] = U.prepare(path, body, got["lib/pack.lua"], lists(info.files, "lib/pack.lua"))
    end
    if progress then progress(#want, #want, nil) end
    return got
end

-- Lets CC see the program is still alive during long jobs (else it stops it).
local function breathe()
    os.queueEvent("phoenix_breathe")
    os.pullEvent("phoenix_breathe")
end

-- The packer: the one just downloaded if this update changes it, else the installed one.
local packer
local function getPacker(fresh)
    if fresh then
        local fn = load(fresh, "@pack.lua", "t", _ENV)
        local ok, P = pcall(fn or error)
        if ok and type(P) == "table" then return P end
    end
    if packer then return packer end
    local ok, P = pcall(dofile, "/lib/pack.lua")
    if ok and type(P) == "table" then packer = P end
    return packer
end

-- What actually goes on the disk for a downloaded file: Lua slimmed (a third smaller),
-- and Phoenix's own code packed on top (about half again). Done while downloading, so
-- writing the update afterwards is quick and all in one go.
-- canPack: the version being installed has the unpacker (lib/pack.lua). Without it,
-- nothing is packed, so going back to an older version always works.
function U.prepare(path, body, freshPacker, canPack)
    if not path:match("%.lua$") then return body end
    body = U.slim(body)
    if canPack == false then return body end
    local P = getPacker(freshPacker)
    if P and P.packable(path) then
        local ok, packed = pcall(P.pack, body, breathe)
        if ok and type(packed) == "string" and P.unpack(packed) == body then body = packed end
    end
    return body
end

-- Slims a Lua file for installing: comments and indentation out, line breaks kept (so
-- error messages still give the right line numbers). Strings are never touched.
function U.slim(src)
    local out, i, n = {}, 1, #src
    local function code(run)
        out[#out + 1] = (run:gsub("\n[ \t]+", "\n"):gsub("[ \t]+\n", "\n"))
    end
    while i <= n do
        local c = src:sub(i, i)
        if c == "-" and src:sub(i + 1, i + 1) == "-" then
            local eq = src:match("^%-%-%[(=*)%[", i)
            if eq then
                local _, e = src:find("]" .. eq .. "]", i + 4 + #eq, true)
                out[#out + 1] = (src:sub(i, e or n):gsub("[^\n]", ""))
                i = (e or n) + 1
            else
                i = src:find("\n", i, true) or n + 1
            end
        elseif c == '"' or c == "'" then
            local j = i + 1
            while j <= n do
                local d = src:sub(j, j)
                if d == "\\" then j = j + 2
                elseif d == c or d == "\n" then break
                else j = j + 1 end
            end
            out[#out + 1] = src:sub(i, j)
            i = j + 1
        elseif c == "[" and src:match("^%[=*%[", i) then
            local eq = src:match("^%[(=*)%[", i)
            local _, e = src:find("]" .. eq .. "]", i + 2 + #eq, true)
            out[#out + 1] = src:sub(i, e or n)
            i = (e or n) + 1
        else
            local j = src:find("[%-\"'%[]", i + 1) or n + 1
            code(src:sub(i, j - 1))
            i = j
        end
    end
    return (table.concat(out):gsub("^[ \t]+", ""))
end

-- Write what U.download fetched. Nothing in here waits, so it runs in one go.
-- (Files were slimmed and packed by U.prepare as they downloaded; the fingerprints in
-- the file list are of the full files on GitHub, and updates compare file lists, not disks.)
-- Going back to a Phoenix that can't read packed apps (before Phoenix Software's
-- Store apps were packed): turn any packed app files in /opt back into normal ones.
local function unpackApps(info, got, oldPacker)
    local fresh = got["lib/pack.lua"]
    local keepsPacker = lists(info.files, "lib/pack.lua")
    local readsApps
    if fresh then readsApps = fresh:find("function P.readable", 1, true) ~= nil
    else readsApps = keepsPacker and oldPacker and oldPacker.readable ~= nil end
    if readsApps or not oldPacker or not fs.isDir("/opt") then return end
    -- (reading a packed file here already gives its normal text, so writing that
    -- straight back is all it takes; a plain file is rewritten unchanged)
    local function walk(dir)
        for _, name in ipairs(fs.list(dir)) do
            local path = dir .. "/" .. name
            if fs.isDir(path) then walk(path)
            elseif name:match("%.lua$") then
                local f = fs.open(path, "rb")
                local text = f and f.readAll()
                if f then f.close() end
                if text and not oldPacker.isPacked(text) then
                    local w = fs.open(path, "wb")
                    if w then w.write(text) w.close() end
                end
            end
        end
    end
    pcall(walk, "/opt")
end

function U.apply(info, got)
    local okP, oldPacker = pcall(dofile, "/lib/pack.lua")
    pcall(unpackApps, info, got, okP and type(oldPacker) == "table" and oldPacker or nil)
    for path, body in pairs(got) do
        if not managed(path) then return nil, "Refusing to write " .. path end
        local f, err = fs.open("/" .. path, "wb")
        if not f then return nil, "Couldn't write " .. path .. ": " .. tostring(err) end
        f.write(body)
        f.close()
    end
    -- Remove files the new version no longer has.
    local keep = {}
    for _, path in ipairs(info.files) do keep[path] = true end
    for _, path in ipairs(info.current.files) do
        if not keep[path] and managed(path) and fs.exists("/" .. path) then fs.delete("/" .. path) end
    end
    local f = fs.open(LOCAL, "w")
    f.write(info.manifest)
    f.close()
    return true
end

-- "0.1.1 (1a2b3c)" style text for showing to people: version and the start of the build.
function U.describe(m)
    if not m.version then return "unknown" end
    return m.version .. (m.build and (" (" .. m.build:sub(1, 6) .. ")") or "")
end

-- When a build was made (UTC), for telling builds with the same version apart: "18 Dec 23:40".
local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
function U.when(m)
    local y, mo, d, hh, mm = tostring(m and m.date or ""):match("^(%d+)%-(%d+)%-(%d+)T(%d+):(%d+)")
    if not y then return nil end
    return tonumber(d) .. " " .. (MONTHS[tonumber(mo)] or mo) .. " " .. hh .. ":" .. mm
end

return U
