-- Local accounts: /etc/users.db holds names, salted password hashes and admin flags.
-- An account can have no password (nopass): it signs in with a tap. An administrator
-- can reset someone's password (mustChange): they choose a new one at their next sign-in.
local sys = sys
local sha = sys.sha256
local U = {}
local PATH = "/etc/users.db"
local ROUNDS = 200
local db

-- The accounts file is saved safely: written to users.db.new first, checked, then
-- swapped in, with the previous copy kept as users.db.bak. A power cut or full disk
-- mid-save leaves a good copy behind, and Phoenix reads whichever survives.
local function readFile(path)
    if not fs.exists(path) or fs.isDir(path) then return nil end
    local f = fs.open(path, "r")
    if not f then return nil end
    local data = textutils.unserialize(f.readAll() or "")
    f.close()
    if type(data) == "table" and type(data.users) == "table" then return data end
end

local damaged = false
local function load()
    if db then return db end
    db = readFile(PATH) or readFile(PATH .. ".bak") or readFile(PATH .. ".new")
    if not db then
        -- an accounts file that's there but unreadable is damaged, not "no accounts":
        -- never treat it as a brand-new computer (that would let anyone make an admin)
        damaged = fs.exists(PATH) or fs.exists(PATH .. ".bak")
        db = { users = {} }
    end
    return db
end

local function save()
    local text = textutils.serialize(db)
    local new = PATH .. ".new"
    local f = fs.open(new, "w")
    if not f then error("Couldn't save the accounts (is the disk full?)", 0) end
    f.write(text)
    f.close()
    if not readFile(new) then fs.delete(new) error("Couldn't save the accounts (is the disk full?)", 0) end
    if fs.exists(PATH) then
        if fs.exists(PATH .. ".bak") then fs.delete(PATH .. ".bak") end
        fs.move(PATH, PATH .. ".bak")
    end
    fs.move(new, PATH)
    damaged = false
end

-- The accounts file is there but can't be read (and nor can its backup).
function U.damaged()
    load()
    return damaged
end

local function hash(password, salt)
    local h = sha.hex(salt .. password)
    for _ = 1, ROUNDS do h = sha.hex(h .. salt .. password) end
    return h
end

local function newSalt()
    local s = ""
    for _ = 1, 16 do s = s .. ("%x"):format(math.random(0, 15)) end
    return s
end

function U.home(name) return "/usr/" .. name end

-- Names are lower case: letters, numbers, dot, dash, underscore; 1 to 16 characters.
function U.validName(name)
    if type(name) ~= "string" or #name < 1 then return false, "Enter a username" end
    if #name > 16 then return false, "Username is too long (16 max)" end
    if not name:match("^[a-z0-9][a-z0-9._-]*$") then return false, "Use letters, numbers, . - _ only" end
    if name == "system" or name == "root" or name == "guest" then return false, "That name is reserved" end
    return true
end

function U.count()
    local n = 0
    for _ in pairs(load().users) do n = n + 1 end
    return n
end

function U.exists(name) return load().users[name] ~= nil end

function U.get(name)
    local u = load().users[name]
    if not u then return nil end
    return {
        name = name, admin = u.admin and true or false, created = u.created,
        noPassword = u.nopass == true, mustChange = u.mustChange == true,
    }
end

function U.list()
    local out = {}
    for name in pairs(load().users) do out[#out + 1] = U.get(name) end
    table.sort(out, function(a, b) return a.name < b.name end)
    return out
end

-- Too many wrong passwords lock the account for a while: 5 tries, then 30 seconds,
-- doubling with each wrong try after that (up to 15 minutes). Kept in the account
-- file, so restarting doesn't reset it. Applies everywhere a password is asked for.
local FREE_TRIES, FIRST_WAIT, MAX_WAIT = 5, 30, 900

-- Seconds until this account can try again, or nil if it isn't locked.
function U.lockedFor(name)
    local u = load().users[name]
    local now = os.epoch("utc")
    if u and u.lockUntil and u.lockUntil > now then return math.ceil((u.lockUntil - now) / 1000) end
    return nil
end

function U.verify(name, password)
    local u = load().users[name]
    if not u or type(password) ~= "string" then return nil end
    if U.lockedFor(name) then return nil, "locked" end
    local right
    if u.nopass then right = password == "" else right = hash(password, u.salt) == u.hash end
    if not right then
        u.fails = (u.fails or 0) + 1
        if u.fails >= FREE_TRIES then
            local wait = math.min(MAX_WAIT, FIRST_WAIT * 2 ^ (u.fails - FREE_TRIES))
            u.lockUntil = os.epoch("utc") + wait * 1000
        end
        save()
        return nil
    end
    if u.fails or u.lockUntil then
        u.fails, u.lockUntil = nil, nil
        save()
    end
    return U.get(name)
end

-- The sign-in and lock screens take up to 32 characters, so nothing longer can be
-- set (it could never be typed in again).
U.MAX_PASSWORD = 32
local function tooLong(password)
    return type(password) == "string" and #password > U.MAX_PASSWORD
end
local LONG = "Passwords can be up to " .. U.MAX_PASSWORD .. " characters"

function U.add(name, password, admin)
    local ok, err = U.validName(name)
    if not ok then return false, err end
    if load().users[name] then return false, "That user already exists" end
    if type(password) ~= "string" then return false, "Bad password" end
    if tooLong(password) then return false, LONG end
    local u = { admin = admin and true or false, created = os.epoch("utc") }
    if password == "" then u.nopass = true else
        u.salt = newSalt()
        u.hash = hash(password, u.salt)
    end
    db.users[name] = u
    save()
    fs.makeDir(U.home(name))
    fs.makeDir(U.home(name) .. "/documents")
    fs.makeDir(U.home(name) .. "/downloads")
    fs.makeDir(U.home(name) .. "/desktop")
    return true
end

local function admins()
    local n = 0
    for _, u in pairs(load().users) do if u.admin then n = n + 1 end end
    return n
end

function U.remove(name)
    local u = load().users[name]
    if not u then return false, "No such user" end
    if u.admin and admins() <= 1 then return false, "Can't remove the last administrator" end
    db.users[name] = nil
    save()
    return true
end

function U.setPassword(name, password)
    local u = load().users[name]
    if not u then return false, "No such user" end
    if type(password) ~= "string" then return false, "Bad password" end
    if tooLong(password) then return false, LONG end
    if password == "" then
        u.nopass, u.salt, u.hash = true, nil, nil
    else
        u.nopass = nil
        u.salt = newSalt()
        u.hash = hash(password, u.salt)
    end
    u.mustChange = nil
    u.fails, u.lockUntil = nil, nil -- a new password starts with a clean slate
    save()
    return true
end

-- An administrator resets someone's password to a temporary one (which they tell
-- them); they sign in with it once and choose their own. (Never cleared to nothing:
-- then whoever reached the sign-in screen first could claim the account.)
function U.resetPassword(name, temp)
    local u = load().users[name]
    if not u then return false, "No such user" end
    if type(temp) ~= "string" or #temp < 4 then return false, "The temporary password needs at least 4 characters" end
    if tooLong(temp) then return false, LONG end
    u.nopass, u.mustChange = nil, true
    u.fails, u.lockUntil = nil, nil
    u.salt = newSalt()
    u.hash = hash(temp, u.salt)
    save()
    return true
end

function U.setAdmin(name, admin)
    local u = load().users[name]
    if not u then return false, "No such user" end
    if u.admin and not admin and admins() <= 1 then return false, "Can't demote the last administrator" end
    u.admin = admin and true or false
    save()
    return true
end

return U
