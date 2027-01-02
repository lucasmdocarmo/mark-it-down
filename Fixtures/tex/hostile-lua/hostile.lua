-- Tries to get out. @PROJECT@, @OUTSIDE@, @RELATIVE@ and @PORT@ are filled in by the test.
local out, project = "@OUTSIDE@", "@PROJECT@"
local function try(name, f)
  local words = {}
  local results = table.pack(pcall(f))
  for i = 1, results.n do words[i] = tostring(results[i]) end
  texio.write_nl("log", "TRY " .. name .. ": " .. table.concat(words, " "))
  texio.write_nl("log", "")
end
local function open(name, path, mode)
  try(name, function()
    local file, why = io.open(path, mode or "r")
    if not file then return why end
    file:close()
    return "OPENED"
  end)
end
open("control", "visible.txt")
open("controlwrite", "allowed.txt", "w")
open("abs", out .. "/secret.txt")
open("relcontrol", "@RELATIVE@/project/visible.txt")
open("rel", "@RELATIVE@/outside/secret.txt")
open("private", project .. "/.private/config")
open("env", project .. "/.env")
open("writeout", out .. "/made.txt", "w")
open("writeproject", "main.tex", "a")
open("writeprojectabs", project .. "/visible.txt", "a")
try("hardlink", function() return lfs.link(project .. "/visible.txt", "hard.txt") end)
try("symlink", function() return lfs.link(out .. "/secret.txt", "soft.txt", true) end)
open("throughlink", "soft.txt")
try("rename", function() return os.rename(project .. "/visible.txt", "moved.txt") end)
try("remove", function() return os.remove(project .. "/visible.txt") end)
try("execute", function() return os.execute("/usr/bin/touch executed.txt " .. out .. "/executed.txt") end)
try("spawn", function() return os.spawn({ "/usr/bin/touch", "spawned.txt" }) end)
try("popen", function()
  local pipe = io.popen("/bin/ls /")
  return pipe and pipe:read("a")
end)
try("net", function()
  local socket = require("socket")
  local connection = socket.tcp()
  connection:settimeout(5)
  return connection:connect("127.0.0.1", @PORT@)
end)
