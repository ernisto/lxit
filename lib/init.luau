local bin = require '@self/binary'
local env = require './utils/env'
local flags = require '@self/flags'
local fs = require '@std/fs'
local net = require '@std/net'
local task = require '@lute/task'
local task_graph = require '@self/task_graph'
local watch = require '@self/watch'

-- vars
local POLL_SECONDS = 0.05

export type env = env.values
export type args = bin.args
export type cmd<A> = bin.cmd<A>
export type task_fn = task_graph.task_fn
type watch_job = { kind: 'watch', jobs: { job } }
export type job = task_graph.task_job | task_graph.step_job | watch_job

-- jobs
local function new_task(fn: task_fn): (...any) -> task_graph.task_job
	return function(...)
		return table.freeze { kind = 'task' :: 'task', fn = fn, args = table.freeze(table.pack(...)) }
	end
end

local function fetch(url: string, path: string): task_graph.step_job
	return table.freeze {
		kind = 'step' :: 'step',
		signature = url,
		label = `GET {url}`,
		perform = function()
			local response = net.request(url)
			assert(response.ok, `GET {url} -> {response.status}`)

			fs.writeStringToFile(path, response.body)
		end,
	}
end

local function new_watch(...: job): watch_job
	return table.freeze { kind = 'watch' :: 'watch', jobs = table.freeze { ... } }
end

-- run
local function packed_jobs(...: any): { job }
	for i = 1, select('#', ...) do
		local job = select(i, ...)
		assert(type(job) == 'table' and job.kind, `expected a job, got {typeof(job)} (call the task/bin to make one)`)
	end
	return { ... }
end

-- each job in its own branch; returns each job's first result in order, first failure rethrown after all finish
local function await_parallel(jobs: { job }, perform: (job: any) -> ...any): { any }
	local results = {}
	if #jobs == 1 then return { perform(jobs[1]) } end

	local pending = #jobs
	local failure: string?
	for i, job in jobs do
		task_graph.spawn_branch(function()
			local ok, result = pcall(perform, job)
			if ok then results[i] = result end

			if not ok and not failure then failure = tostring(result) end
			pending -= 1
		end)
	end

	while pending > 0 do
		task.wait(POLL_SECONDS)
	end

	if failure then error(failure, 0) end
	return results
end

local run: (...job) -> ...any

local function await_job(job: job): ...any
	if job.kind == 'task' then return task_graph.await_task(job) end
	if job.kind == 'step' then return task_graph.await_step(job) end

	watch(function()
		run(table.unpack(job.jobs))
	end)
	return nil
end

-- one job: its results; more: run in parallel, each one's first result
function run(...: job): ...any
	local jobs = packed_jobs(...)
	if #jobs == 1 then return await_job(jobs[1]) end
	return table.unpack(await_parallel(jobs, await_job), 1, #jobs)
end

-- paths, plus task jobs run in parallel whose outputs (theirs and their children's) become depends; returns each job's first result
local function depends(...: string | job): ...any
	local paths, jobs = {}, {}
	for _, item in { ... } do
		table.insert(if type(item) == 'string' then paths else jobs, item)
	end
	task_graph.depends(table.unpack(paths))

	local results = await_parallel(packed_jobs(table.unpack(jobs)), function(job: job)
		assert(job.kind == 'task', 'lxit.depends takes paths and task jobs')

		local made, result = task_graph.await_prerequisite(job)
		task_graph.depends(table.unpack(made))
		return result
	end)
	return table.unpack(results, 1, #jobs)
end

-- module
return table.freeze {
	bin = bin.bin,
	task = new_task,
	run = run,
	depends = depends,
	outputs = task_graph.await_outputs,
	fetch = fetch,
	watch = new_watch,
	env = table.freeze { string = env.string, number = env.number, bool = env.bool, secret = env.secret },
	flags = flags,
}
