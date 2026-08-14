-- Finds the gen1recomp checkout so a suite can run from THIS repo.
--
-- The mod ships standalone -- main.lua requires nothing from the engine, so
-- the distributed .modpkg is self-contained.  Its TESTS are a different
-- matter: they drive the real BattleState, the real damage formula and the
-- real type chart, because testing an AI against a reimplementation of the
-- engine only proves the reimplementation agrees with itself.
--
-- So the suites need the engine on package.path.  Resolution order:
--
--   1. GEN1RECOMP env var          -- explicit, wins over everything
--   2. ../gen1recomp               -- the usual sibling-checkout layout
--   3. ../../gen1recomp            -- one level deeper
--   4. this file's own repo root   -- when the mod is symlinked INTO
--                                     gen1recomp/mods/, which is the
--                                     recommended dev setup
--
-- A suite that cannot find it should skip, not fail: the mod itself is fine
-- without the engine, and a contributor without a checkout should still be
-- able to run `modkit validate`.

local Bootstrap = {}

local function exists(path)
  local f = io.open(path, "r")
  if f then f:close() return true end
  -- directories do not open on every platform; probe a known file instead
  local probe = io.open(path .. "/src/core/Data.lua", "r")
  if probe then probe:close() return true end
  return false
end

local function isGameRoot(path)
  if not path or path == "" then return false end
  return exists(path .. "/src/core/Data.lua")
end

-- Where is this file?  Lua gives the script path in arg[0] for the running
-- suite; walking up from there finds a mod symlinked into mods/.
local function scriptDir()
  local a = arg and arg[0]
  if not a then return nil end
  return a:match("^(.*)/[^/]+$")
end

function Bootstrap.findGame()
  local candidates = {}

  local env = os.getenv("GEN1RECOMP")
  if env then candidates[#candidates + 1] = env end

  -- Common sibling names.  The checkout does not have to be called
  -- "gen1recomp" -- what identifies it is src/core/Data.lua, checked below --
  -- but naming the usual ones first avoids a directory scan in the common
  -- case.
  for _, name in ipairs({ "gen1recomp", "gen1recomp_smartai", "pokemon-love2d" }) do
    candidates[#candidates + 1] = "../" .. name
    candidates[#candidates + 1] = "../../" .. name
  end

  -- symlinked into gen1recomp/mods/smart_ai -> walk up to the game root
  local dir = scriptDir()
  if dir then
    candidates[#candidates + 1] = dir .. "/../../.."
    candidates[#candidates + 1] = dir .. "/../.."
  end

  candidates[#candidates + 1] = "."

  for _, path in ipairs(candidates) do
    if isGameRoot(path) then return path end
  end

  -- Last resort: scan the parent directory for anything that looks like a
  -- checkout.  Folder names drift (this repo has already been renamed once),
  -- and a rename should not silently turn every suite into a skip.
  local pipe = io.popen('ls -1 .. 2>/dev/null')
  if pipe then
    for name in pipe:lines() do
      local path = "../" .. name
      if isGameRoot(path) then pipe:close() return path end
    end
    pipe:close()
  end

  return nil
end

-- Put the engine on package.path and return its root, or nil when absent.
function Bootstrap.setup()
  local root = Bootstrap.findGame()
  if not root then return nil end
  package.path = root .. "/?.lua;" .. root .. "/?/init.lua;" .. package.path
  -- the mod's own tests/ modules resolve from the repo root either way
  package.path = "./?.lua;./?/init.lua;" .. package.path
  return root
end

-- WHERE IS THE MOD ITSELF?
--
-- The suites load the mod through the SDK, which takes a path.  In-repo that
-- is "mods/smart_ai"; standalone the mod IS the repo root, so the path is
-- ".".  Getting this wrong is silent -- loadMod on a missing directory
-- reports zero errors and merges nothing, so every behavioural assertion
-- fails with a confusing "wrong move chosen" rather than "mod not found".
function Bootstrap.modPath()
  -- standalone: manifest.json sits beside us
  local f = io.open("manifest.json", "r")
  if f then f:close() return "." end
  return "mods/smart_ai"
end

-- The line every suite opens with.  Returns the engine root, or prints a
-- skip notice and returns nil.
function Bootstrap.require(what)
  local root = Bootstrap.setup()
  if not root then
    print(("skipped: no gen1recomp checkout found (%s needs the engine).\n"
      .. "  set GEN1RECOMP=/path/to/gen1recomp, or clone it beside this repo")
      :format(what or "this suite"))
    return nil
  end
  return root
end

return Bootstrap
