local env = require '../utils/env'
local flags = require './flags'

-- vars
local INDENT = '  '
local WHITE = '\27[37m'
local DIM = '\27[2m'
local YELLOW = '\27[33m'
local GREEN = '\27[32m'
local RED = '\27[31m'
local BLUE = '\27[34m'
local RESET = '\27[0m'
-- escaped: `lute compile` drops non-ASCII source chars
local DOT = '\u{B7}'
local CROSS = '\u{2717}'
local CHECK = '\u{2713}'
local ELLIPSIS = '\u{2026}'

-- only what printing needs; task_graph nodes fit it structurally
export type owner = { call: string, depth: number, parent: any }
-- step: the finished command this line is; context: a command re-printed above its output unless it's the line above
type line = { owner: owner?, header: boolean, text: string?, step: string?, context: string? }
export type step_status = 'fresh' | 'dry' | 'run'
export type outcome = 'done' | 'failed'

local STEP_MARKS: { [step_status]: string } = table.freeze {
	fresh = `{DIM}{DOT}`,
	-- dry run marks what would run like a run, it just doesn't
	dry = `{WHITE}>`,
	run = `{WHITE}>`,
}

-- printed headers -> whether drawn fresh, or 'pending' while freshness is undecided
local headers: { [owner]: boolean | 'pending' } = setmetatable({}, { __mode = 'k' }) :: any
-- topmost undecided node -> written lines waiting on its freshness
local held: { [owner]: { line } } = {}
-- headers already on screen
local written: { [owner]: true } = setmetatable({}, { __mode = 'k' }) :: any
-- failed tasks; a header drawn after its task failed shows it
local outcomes: { [owner]: outcome } = setmetatable({}, { __mode = 'k' }) :: any
-- tasks with a step that ran (or would, dry) somewhere below them
local ran: { [owner]: true } = setmetatable({}, { __mode = 'k' }) :: any
-- errors already printed under their failed step
local reported: { [any]: true } = {}

local last_owner: owner?
local last_step: string?

-- describe
local function describe(value: any): string
	return if type(value) == 'function'
		then (debug.info(value, 'n') or '') ~= '' and debug.info(value, 'n') or 'fn'
		elseif type(value) == 'table' then '{...}'
		else tostring(value)
end

local function describe_call(name: string, ...: any): string
	local args = table.pack(...)
	local count = args.n
	while count > 0 and args[count] == nil do
		count -= 1
	end

	local parts = {}
	for i = 1, count do
		table.insert(parts, describe(args[i]))
	end

	return `{name}({table.concat(parts, ', ')})`
end

-- lines
local function header_mark(node: owner): (string, string)
	local outcome = outcomes[node]
	if outcome == 'failed' then return RED, CROSS end
	if headers[node] == true then return DIM, DOT end
	return YELLOW, '~'
end

local function header_text(node: owner): string
	local color, mark = header_mark(node)
	return `{string.rep(INDENT, node.depth)}{color}{mark} {node.call}{RESET}`
end

local function is_within(inner: owner?, outer: owner): boolean
	local cursor = inner
	while cursor do
		if cursor == outer then return true end
		cursor = cursor.parent
	end
	return false
end

local function topmost_pending(owner: owner?): owner?
	local found
	local cursor = owner
	while cursor do
		if headers[cursor] == 'pending' then found = cursor end
		cursor = cursor.parent
	end
	return found
end

-- headers draw when the first line under them hits the screen (held lines wait on undecided ones)
local function draw_header(node: owner)
	if written[node] then return end
	if node.parent then draw_header(node.parent) end

	written[node] = true
	print(env.redact(header_text(node)))
end

-- a line not continuing the last line's task (parallel branches interleave): every task above it again, coloured
local function print_stack(owner: owner)
	local chain = {}
	local cursor: owner? = owner
	while cursor do
		table.insert(chain, 1, cursor)
		cursor = cursor.parent
	end

	for _, node in chain do
		written[node] = true
		print(env.redact(header_text(node)))
	end
end

local function write_line(line: line)
	local holder = topmost_pending(line.owner)
	if holder then
		held[holder] = held[holder] or {}
		return table.insert(held[holder], line)
	end

	local owner = line.owner
	if line.context and owner == last_owner and line.context == last_step then return end

	-- a fresh task hides its fresh children; a stale one below still draws the path to it
	local parent = owner and owner.parent
	if not flags.deep and line.header and owner and headers[owner] == true and parent and headers[parent] == true then
		return
	end

	local anchor = owner
	while anchor and not written[anchor] do
		anchor = anchor.parent
	end
	if line.header and anchor == owner then return end

	if anchor and not is_within(last_owner, anchor) then print_stack(anchor) end
	if owner then draw_header(owner) end
	if not line.header then print(env.redact(line.text :: string)) end
	last_owner = owner
	last_step = line.step
end

-- every line prints at once; a block (step start, result + output, text) is written without yielding, so none mix
local emit = write_line

-- print
local function resolve(node: owner, fresh: boolean)
	headers[node] = fresh
	local lines = held[node]
	held[node] = nil
	if not lines then return end
	for _, line in lines do
		write_line(line)
	end
end

-- a live step can't wait: its ancestors resolve now, and since it runs they end stale anyway
local function resolve_ancestors(node: owner?)
	local holder = topmost_pending(node)
	while holder do
		resolve(holder, false)
		holder = topmost_pending(node)
	end
end

-- lazy, idempotent; ancestors first; fresh = nil queues the header until its node decides (lines under it wait)
local function print_header(node: owner, fresh: boolean?)
	local drawn = headers[node]
	if drawn ~= nil then
		if drawn == 'pending' and fresh ~= nil then resolve(node, fresh) end
		return
	end
	if node.parent then print_header(node.parent) end

	headers[node] = if fresh == nil then 'pending' else fresh
	emit { owner = node, header = true }
end

local function print_step(node: owner?, status: step_status, label: string)
	if node then
		print_header(node)
		-- a fresh task hides its steps
		if status == 'fresh' and headers[node] == true and not flags.deep then return end
	end

	local depth = if node then node.depth + 1 else 0
	local text = `{string.rep(INDENT, depth)}{STEP_MARKS[status]} {label}{RESET}`
	emit { owner = node, header = false, text = text }

	if status == 'fresh' then return end
	local cursor = node
	while cursor do
		ran[cursor] = true
		cursor = cursor.parent
	end

	-- a started step shows at once, with every task above it
	if status == 'run' then resolve_ancestors(node) end
end

local function print_failure(node: owner?, label: string, err: any)
	local indent = string.rep(INDENT, if node then node.depth + 1 else 0)
	emit { owner = node, header = false, text = `{indent}{RED}{CROSS} {label}{RESET}` }
	for message in tostring(err):gmatch '[^\n]+' do
		emit { owner = node, header = false, text = `{indent}{INDENT}{RED}{message}{RESET}` }
	end

	reported[err] = true
end

-- text inside a task's block, `levels` below its header; `\r` progress redraws keep their last frame
local function print_output(node: owner?, text: string, levels: number)
	local indent = string.rep(INDENT, (if node then node.depth else -1) + levels)
	local body = text:gsub('\r\n', '\n'):gsub('\n+$', '')
	if body == '' then return end

	for _, line in body:split '\n' do
		emit { owner = node, header = false, text = `{indent}{line:match '[^\r]*$'}{RESET}` }
	end
end

-- a command that ran ended: under its task stack, green `✓`, or red `✗` and why
local function print_finish(node: owner?, label: string, failure: string?)
	local indent = string.rep(INDENT, if node then node.depth + 1 else 0)
	local mark = if failure then `{RED}{CROSS}` else `{GREEN}{CHECK}`
	emit { owner = node, header = false, text = `{indent}{mark} {label}{RESET}`, step = label }
	if failure then
		emit { owner = node, header = false, text = `{indent}{INDENT}{RED}{failure}{RESET}`, step = label }
		reported[failure] = true
	end
end

-- a finished command's output, later: under the stack down to that command
local function print_result(node: owner?, label: string, output: string)
	local indent = string.rep(INDENT, if node then node.depth + 1 else 0)
	local text = `{indent}{DIM}{BLUE}{CROSS} {label} {ELLIPSIS}{RESET}`
	emit { owner = node, header = false, text = text, step = label, context = label }
	print_output(node, output, 2)
end

local function was_reported(err: any): boolean
	return reported[err] == true
end

-- no closing line: 'done' (did its own stale work) stays `~`; nil draws fresh unless a step below it ran
local function print_close(node: owner, outcome: outcome?)
	if outcome == 'failed' then outcomes[node] = outcome end
	print_header(node, outcome == nil and not ran[node])
end

-- module
return table.freeze {
	describe_call = describe_call,
	print_header = print_header,
	print_close = print_close,
	print_failure = print_failure,
	print_output = print_output,
	print_finish = print_finish,
	print_result = print_result,
	was_reported = was_reported,
	print_step = print_step,
}
