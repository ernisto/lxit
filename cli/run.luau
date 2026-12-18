local fs = require '@std/fs'
local luau = require '@std/luau'
local path = require '@std/path'
local process = require '@std/process'

local analyze = require './analyze'
local env = require '../utils/env'
local print_task = require '../lib/print_task'
local x = require '../lib'

-- vars
local BOLD_YELLOW = '\27[1m\27[33m'
local GREEN = '\27[32m'
local YELLOW = '\27[33m'
local DIM = '\27[2m'
local RED = '\27[31m'
local RESET = '\27[0m'
local ENTRY = 'lxit'
local TASKS_PATH = 'tasks.luau'

type tasks = { [string]: (...any) -> x.job }
type command = 'run' | 'watch'
type row = { label: string, args: string?, description: string, details: { string }? }

local COMMANDS: { row } = table.freeze {
	{ label = 'run', args = ' <TASK> [ARGS]...', description = `{DIM}run a task once{RESET}` },
	{ label = 'watch', args = ' <TASK> [ARGS]...', description = `{DIM}rerun a task when its depends change{RESET}` },
}
local OPTIONS: { row } = table.freeze {
	{ label = '-y, --yes', description = `{DIM}install missing tools without asking{RESET}` },
	{ label = '-f, --force', description = `{DIM}rerun every step, ignore freshness{RESET}` },
	{ label = '    --dry-run', description = `{DIM}print the call tree, run nothing{RESET}` },
	{ label = '    --deep', description = `{DIM}show children of fresh tasks{RESET}` },
}

-- help
-- call parens green (they belong to the name), `|` and `?` dim, the rest plain
local function color_punctuation(text: string): string
	return (
		text:gsub('[()|?]', function(mark)
			return (if mark == '(' or mark == ')' then GREEN else DIM) .. mark .. RESET
		end)
	)
end

local function print_rows(title: string, rows: { row })
	local width = 0
	for _, row in rows do
		width = math.max(width, #row.label + #(row.args or ''))
	end

	print(`\n{BOLD_YELLOW}{title}:{RESET}`)
	for _, row in rows do
		local args = row.args or ''
		local padding = string.rep(' ', width - #row.label - #args)
		print(`  {GREEN}{row.label}{RESET}{color_punctuation(args)}{padding}  {row.description}`)
		for _, detail in row.details or {} :: { string } do
			print(`    {detail}`)
		end
	end
end

local function await_env_color(var: analyze.env_var): string
	return if env.await_is_set(var.name) then DIM elseif var.optional then YELLOW else RED
end

local function await_format_env(vars: { analyze.env_var }): string
	if #vars == 0 then return '' end

	local parts = {}
	for _, var in vars do
		table.insert(parts, `{await_env_color(var)}{var.name}{if var.optional then '?' else ''}{RESET}`)
	end
	return `{DIM}(needs env: {RESET}{table.concat(parts, ' ')}{DIM}){RESET}`
end

local function format_params(params: { analyze.param }): string
	local parts = {}
	for _, param in params do
		table.insert(parts, `{param.name}{if param.optional then '?' else ''}`)
	end
	return `({table.concat(parts, ', ')})`
end

-- one `- name: a | b` line (choices dim) per literal-union param
local function format_choices(params: { analyze.param }): { string }
	local lines = {}
	for _, param in params do
		if not param.choices then continue end

		table.insert(lines, `{DIM}-{RESET} {param.name}{DIM}: {table.concat(param.choices, ' | ')}{RESET}`)
	end
	return lines
end

local function await_describe_task(signature: analyze.signature): string
	local parts = {}
	if signature.doc then table.insert(parts, `{DIM}{signature.doc}{RESET}`) end

	local needs = await_format_env(signature.env)
	if needs ~= '' then table.insert(parts, needs) end
	return table.concat(parts, ' ')
end

local function await_env_rows(signatures: { analyze.signature }): { row }
	local by_name: { [string]: analyze.env_var } = {}
	for _, signature in signatures do
		for _, var in signature.env do
			local seen = by_name[var.name]
			by_name[var.name] = if seen and not seen.optional then seen else var
		end
	end

	local names = {}
	for name in by_name do
		table.insert(names, name)
	end
	table.sort(names)

	local rows = {}
	for _, name in names do
		local var = by_name[name]
		local missing = if env.await_is_set(name) then '' else ` {RED}not defined{RESET}`
		table.insert(rows, { label = name, description = `{var.kind}{missing}` })
	end
	return rows
end

local function await_print_help(tasks: tasks)
	local names = {}
	for name in tasks do
		table.insert(names, name)
	end
	table.sort(names)

	local signatures = analyze.await_read_signatures(TASKS_PATH)
	local task_rows, task_signatures = {}, {}
	for _, name in names do
		local signature = signatures[name]
		local params = if signature and #signature.params > 0 then signature.params else nil
		local args = if params then format_params(params) else nil
		local details = if params then format_choices(params) else nil
		local description = if signature then await_describe_task(signature) else ''
		table.insert(task_rows, { label = name, args = args, description = description, details = details })
		if signature then table.insert(task_signatures, signature) end
	end

	print(`{BOLD_YELLOW}Usage:{RESET} {GREEN}{ENTRY}{RESET} [OPTIONS] <COMMAND> <TASK> [ARGS]...`)
	print_rows('Commands', COMMANDS)
	print_rows('Options', OPTIONS)
	print_rows('Env vars', await_env_rows(task_signatures))
	print_rows('Tasks', task_rows)
end

local function await_fail(tasks: tasks, message: string): never
	print(`{RED}{message}{RESET}\n`)
	await_print_help(tasks)
	process.exit(1)
	error 'unreachable'
end

-- cli
local function await_cli(tasks: tasks)
	local command, name = x.flags.args[1], x.flags.args[2]
	if not command then return await_print_help(tasks) end

	if command ~= 'run' and command ~= 'watch' then await_fail(tasks, `unknown command: {command}`) end
	if not name then await_fail(tasks, `{command} needs a task`) end

	local make = tasks[name] or await_fail(tasks, `unknown task: {name}`)
	local job = make(table.unpack(x.flags.args, 3))
	if (command :: command) == 'watch' then job = x.watch(job) end

	local ok, err = pcall(x.run, job)
	if ok then return end

	if not print_task.was_reported(err) then print(env.redact(`{RED}{err}{RESET}`)) end
	process.exit(1)
end

-- modules
-- ponytail: lute _G is readonly, so tasks.luau and every module it requires by relative, @self or config alias path
-- load with their own env holding `lxit` (no cycles); other requires (@std, @lute, unresolved aliases) go to lute's
-- require. A relative alias is taken from the project root (cwd), where lxit runs.
local RUNTIME_ALIASES = table.freeze { std = true, lute = true }
local loaded: { [string]: any } = {}
local await_load: (path: string) -> any

local function join(base: string, relative: string): string
	local parts = {}
	for segment in (`{base}/{relative}`):gmatch '[^/]+' do
		if segment == '..' and #parts > 0 and parts[#parts] ~= '..' then
			table.remove(parts)
		elseif segment ~= '.' then
			table.insert(parts, segment)
		end
	end
	return table.concat(parts, '/')
end

local function parent_dir(path: string): string
	return path:match '^(.*)/[^/]*$' or '.'
end

local function find_module(path: string): string?
	for _, candidate in { `{path}.luau`, `{path}/init.luau`, path } do
		if fs.exists(candidate) and fs.metadata(candidate).type == 'file' then return candidate end
	end
	return nil
end

-- `@name/rest` through the .luaurc / .config.luau aliases `from` sees, if `name` points to files on disk; @std and
-- @lute are the runtime's own (their aliases only point type checkers at typedefs)
local function try_resolve_alias(from: string, spec: string): string?
	local name, rest = spec:match '^@([^/]+)/?(.*)$'
	if not name or RUNTIME_ALIASES[name:lower()] then return nil end

	-- old solver (luau-lsp) can't read `read` properties of the typedef
	local aliases: { [string]: { value: string } } = (luau.resolveConfig(from) :: any).aliases
	local alias = aliases[name:lower()]
	if not alias or alias.value:match '^@' then return nil end

	local home = alias.value:match '^~/(.*)$'
	local root = if home then `{path.format(process.homedir())}/{home}` else alias.value
	return find_module(if rest ~= '' then `{root}/{rest}` else root)
end

local function await_resolve(from: string, spec: string): string
	local dir = parent_dir(from)
	local is_init = from:match '^init%.luau$' or from:match '/init%.luau$'
	local self_relative = spec:match '^@self/(.*)$'
	-- `./` in an init.luau is relative to its folder's parent, `@self/` to its folder
	local base = if self_relative or not is_init then dir else parent_dir(dir)
	local path = join(base, self_relative or spec)
	return find_module(path) or error(`cannot require '{spec}' from {from}: no {path}.luau or {path}/init.luau`, 0)
end

local function module_require(from: string): (spec: string) -> any
	return function(spec)
		if spec:match '^%.%.?/' or spec:match '^@self/' then return await_load(await_resolve(from, spec)) end
		local aliased = try_resolve_alias(from, spec)
		return if aliased then await_load(aliased) else (require :: any)(spec)
	end
end

function await_load(path: string): any
	if loaded[path] == nil then
		local module_env = setmetatable({ lxit = x, require = module_require(path) }, { __index = _G })
		loaded[path] = luau.load(luau.compile(fs.readFileToString(path)), path, module_env :: any)()
	end
	return loaded[path]
end

-- run
await_cli(await_load(TASKS_PATH))
