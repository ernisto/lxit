local print_task = require './print_task'

-- vars
export type exec = {
	ok: boolean,
	exitcode: number,
	stdout: string,
	stderr: string,
	read: (self: exec) -> (string, string),
}
type result = { ok: boolean, exitcode: number, stdout: string, stderr: string }

local labels: { [any]: string } = setmetatable({}, { __mode = 'k' }) :: any
local unread: { [exec]: true } = setmetatable({}, { __mode = 'k' }) :: any
-- execs `run` handed to a task (ROOT: outside any task), reported at its next lxit call or close
local pending: { [any]: { exec } } = setmetatable({}, { __mode = 'k' }) :: any
local ROOT = table.freeze {}

-- functions
-- the caller handles its output: lxit won't report it, nor fail on its exit code
local function read(self: exec): (string, string)
	unread[self] = nil
	return self.stdout, self.stderr
end

local function new(label: string, result: result): exec
	local exec = table.freeze {
		ok = result.ok,
		exitcode = result.exitcode,
		stdout = result.stdout,
		stderr = result.stderr,
		read = read,
	}
	labels[exec] = label
	unread[exec] = true
	return exec
end

local function track(owner: print_task.owner?, results: { n: number, [number]: any })
	local key = owner or ROOT
	for i = 1, results.n do
		if not labels[results[i]] then continue end

		pending[key] = pending[key] or {}
		table.insert(pending[key], results[i])
	end
end

-- unread failed execs print their output and fail the task; `returned` ones go on to the caller
local function report(owner: print_task.owner?, returned: { n: number, [number]: any }?)
	local key = owner or ROOT
	local execs = pending[key]
	if not execs then return end
	pending[key] = nil

	local kept = {}
	for i = 1, if returned then returned.n else 0 do
		local value = (returned :: any)[i]
		if labels[value] then kept[value] = true end
	end

	local failure
	for _, exec in execs do
		if not unread[exec] or exec.ok or kept[exec] then continue end
		unread[exec] = nil

		local message = `exited with {exec.exitcode}`
		print_task.print_result(owner, labels[exec], exec.stdout .. exec.stderr)
		failure = failure or message
	end
	if failure then error(failure, 0) end
end

-- module
return table.freeze {
	new = new,
	track = track,
	report = report,
}
