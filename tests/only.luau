--[[
	Runs only some of the spec files, which is quicker than the whole suite:
	  lune run tests/only.luau save_spec security_spec
	Names are the files in tests/ ending in _spec, without ".luau".
	(The unit tests at the top of run.luau only run with the full suite.)
]]

local process = require("@lune/process")
local H = require("./harness")

if #process.args == 0 then
	print("Usage: lune run tests/only.luau <spec> [<spec> ...]   e.g. save_spec security_spec")
	process.exit(2)
end
for _, name in ipairs(process.args) do
	H.runSpec(name, require("./" .. name))
end
H.finish()
