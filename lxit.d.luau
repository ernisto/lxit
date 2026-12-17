-- lxit task runner global, injected into tasks.luau and every module it requires by relative/@self path

-- something to run (task call, command, fetch, watch); R... = what `run` returns for it
type lxit_job<R...> = { read kind: string, read _results: () -> R... }
export type lxit_cmd<A> = (args: A?, env: lxit_env?) -> lxit_job<()>
type lxit_env = { [string]: string }

declare lxit: {
	-- typed handle to a rokit tool `owner/repo[@version]`; index appends subcommands, call makes a command job
	bin: (id: string) -> any,
	-- named fn (`local function` or `local name = lxit.task(function ...)`) -> fn making a job of a call to it
	task: <A..., R...>(fn: (A...) -> R...) -> (A...) -> lxit_job<R...>,

	-- one job: its results; more: run in parallel, each one's first result (typed as the first job's)
	run: <R...>(job: lxit_job<R...>, ...lxit_job<...any>) -> R...,
	-- job rerunning jobs forever on change to any depends path seen
	watch: (...lxit_job<...any>) -> lxit_job<()>,
	-- download job
	fetch: (url: string, path: string) -> lxit_job<()>,

	-- current task's inputs: paths/globs, and task jobs (run in parallel, their outputs become inputs); returns each job's first result
	depends: (...string | lxit_job<...any>) -> ...any,
	-- current task's outputs (creates parent dirs); when fresh, the rest of the task is skipped and it returns them
	outputs: (...string) -> (),

	-- read env (.env over process env); no default = required
	env: {
		string: (name: string, default: string?) -> string,
		number: (name: string, default: number?) -> number,
		bool: (name: string, default: boolean?) -> boolean,
		secret: { string: (name: string, default: string?) -> string },
	},

	flags: {
		force: boolean,
		dry_run: boolean,
		assume_yes: boolean,
		args: { string },
	},
}
