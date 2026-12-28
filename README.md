# Factory

[![CI](https://github.com/robi42/factory/actions/workflows/ci.yml/badge.svg)](https://github.com/robi42/factory/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Runs on Herdr](https://img.shields.io/badge/runs%20on-Herdr-8b5cf6.svg)](https://herdr.dev/tui/)

A simple, lean software factory on [Herdr](https://herdr.dev/tui/): one task in, one reviewed branch out.

Factory takes a coding task through a plan, a build and a review of each, by Claude Code
and Codex side by side in Herdr, a terminal workspace manager for AI coding agents, and
stops for your approval of the plan and of the build. The CLI is `factory`; `fy` is the
alias used below.

- **Claude Code** plans (Fable 5.2) and builds (Opus 5.6), each in its own Herdr pane, the
  planner's prompt line purple and the builder's cyan. The plan states the design in a few
  lines: what changes, responsibilities, interfaces.
- **Codex** reviews (GPT-6.3 Astra, with web search) in a third pane. Models and their
  effort (`max` for the planner, `xhigh` for the others) are defaults; knobs change them.
- **Reviews are dual.** The plan is checked by Codex and by the builder who has to
  execute it; the build by Codex and by the planner who wrote the plan. Reviewers look
  for bugs, missed requirements, shortcuts, security and design problems. Both must approve.
- **[Beads](https://beads.gascity.com/)** (`bd`), a lightweight issue tracker,
  is the task queue and the memory: tasks are beads, with ids like `ap-k3x`, and agents
  leave `bd remember` notes that later runs see. The database is pushed to the repo's Git
  remote, as `refs/dolt/data`, so it survives the machine; on a public repo anyone can
  read the tasks and notes there, unless Beads gets a private repo of its own (see
  [Optional extras](#optional-extras)) or `FACTORY_BD_PUSH=0` keeps Factory from pushing
  them.
- **Checks are mechanical, not prose.** The gate is your repo's own definition of done,
  tests and lint and whatever else, and Factory runs it itself. The guardrails are
  Factory's own checks on the branch: no suppressions, skipped tests or swallowed errors
  added, no code change without a test, no build artifacts, no protected files touched.
- **You stay in the loop** where it counts: the planner may ask you questions, you
  approve every plan and every build, in dialogs in the agents' panes, and you merge.

![A Herdr workspace at the build approval of a Rust task that reports the broken relative links in Markdown files: the builder (Opus 5.5, left) has checked its work against the plan, committed it and asks for your approval in its dialog; the planner (Fable 5.2, top right) and the Codex reviewer (GPT-6.2-Astra, bottom right) have reviewed the build, and both approve](assets/screenshot.png)

*A Rust task at its build approval: the builder (left) asks for yours in its dialog, after
the planner (top right) and the Codex reviewer (bottom right) both approved. The tabs beside
the task's own come from an optional [workspace script](#optional-extras).*

Every task gets its own Git worktree and Herdr workspace, so you can watch or step in; the
tab with its agents bears the task's bead id, unless you named it.
The agents are your normal `claude` and `codex` sessions, so your skills, MCP servers,
hooks, `CLAUDE.md` and `AGENTS.md` apply unchanged; a run adds no instruction files.
The planner and the builder also run as you, in Claude Code's auto mode and not in a
sandbox, and the gate runs their code as you: [Sandboxing](#sandboxing) says how to
isolate a run. Whenever an agent stops for a question or an approval you get a Herdr toast.

Status: early. Built and used by one person on Arch Linux, with Claude Max 20x and Codex
on ChatGPT Plus; expect rough edges elsewhere. The first three tasks `fy stats` recorded,
features of a Rust and Qt desktop app at 2,300 to 5,200 added lines each, were all
merged. On average the agents worked on each for about 5 hours and read 213M tokens,
nearly all of them cached.

## How a run goes

1. **Plan.** The planner explores the repo and writes `plan.md`. If the task is ambiguous
   in a way that changes the design, or several features in one, it asks you first. For a
   change to how something looks, moves or responds, which no test judges, it plans pictures
   or timings of the result, which the builder saves for the reviewers and for you; the
   pictures go on the pull request too.
2. **Plan review.** Codex and the builder each review the plan. If either objects, the
   planner revises and both check the revision, up to `FACTORY_PLAN_ROUNDS` rounds; an
   objection in the last round still gets its revision.
3. **Your approval.** You see the plan and the last review's verdicts; approve, send a
   note back, which starts the rounds over, ask for another review round, or abort.
4. **Build.** The builder implements the plan and commits. A first turn that changes
   nothing, as when the builder lacks code the plan builds on, hands the task over.
5. **Gate and guardrails.** Factory runs the gate itself and checks the branch; a failure
   goes back to the builder. If the builder's turn then changes nothing the failed
   guardrails check, as when a locked signer refuses its commit, Factory has it ask you
   what only you can settle, and if that changes nothing either, hands the task over and
   names the checks.
6. **Code review.** Codex and the planner each review the diff. Anything but two approvals
   sends it back to step 4, up to `FACTORY_ROUNDS` times.
7. **Your approval.** Look at the branch; approve, send a note back, which starts the
   rounds over, or abort.
8. **Done.** Memories stored. With `--pr` the branch is rebased onto the base (the builder
   resolves conflicts), checked again, pushed, a pull request opened, and a GitHub Copilot
   review requested and acted on until it is clean or recommends approval. What the
   builder commits from here on passes the gate and the guardrails, not the reviewers or
   your approval: you see it in the pull request. Then the bead is closed and a toast
   sent. Merging stays yours; `fy clean` tidies up afterwards.

## Requirements

- Linux with Bash 4.4 or newer (macOS with a newer Bash and GNU coreutils is untested).
- [Herdr TUI](https://herdr.dev/tui/), Herdr's terminal app: Factory drives its `herdr`
  command, which Herdr's desktop app and herdr-core (`hc`) do not provide.
- [Claude Code](https://code.claude.com/docs) and [Codex](https://github.com/openai/codex).
- [mise](https://mise.jdx.dev), which installs the dev tools and
  [Beads](https://beads.gascity.com/) (`bd`) from `mise.toml`; `jq`, `git` 2.31
  or newer, `flock` (util-linux) for `fy next` and `fy queue`, `perl` for times in
  `fy stats` that leave out the machine's sleep, and `gh` for pull requests (2.99 or newer
  to put pictures on them), with a Copilot subscription for the Copilot review they get
  (`--no-copilot` skips it).

## Install

1. Install the requirements above with their own installers, run `herdr` once so its
   server is up, and log in to `claude`, `codex` and, for pull requests, `gh`. If your
   commits are signed through an agent that can stop to ask you, as 1Password's does, the
   builder's commits wait for you there; left unanswered, the commit fails, and the
   builder asks you to unlock the signer. The tasks' commits may not need your signature
   at all (see [Optional extras](#optional-extras)).
2. Clone and install the tools Factory manages:
   ```sh
   git clone https://github.com/robi42/factory.git ~/Projects/factory
   cd ~/Projects/factory                       # or wherever you keep repos
   mise install                                # just, shfmt, shellcheck, bats, codespell, bd
   ln -s "$PWD/factory" ~/.local/bin/factory   # the name Factory's messages use
   ln -s "$PWD/factory" ~/.local/bin/fy        # the alias the agents, the dialogs and this README use
   ```
3. Make `bd`, and `fy` for the `!fy` commands, resolve from a fresh login shell, because
   Claude Code runs its commands from one: `bd` through mise's global config, `fy` through
   `~/.local/bin` on that shell's PATH. Where a repo already has tasks from bd 1.2, on this
   machine or another, follow [Moving a repo's tasks to bd 1.3](docs/bd-1.3.md) instead of
   the first line below: bd 1.3 migrates what bd 1.2 then cannot read.
   ```sh
   mise use -g github:gastownhall/beads@1.3.4   # the bd that Factory's mise.toml pins
   # in ~/.bash_profile, unless ~/.local/bin is on its PATH already:
   export PATH="$HOME/.local/bin:$PATH"
   ```
   Anything your gate needs (`just`, language toolchains) has the same requirement. Keep
   `bd` at the version Factory pins: an older bd refuses a database a newer one has
   migrated, so a release that moves the pin says in the changelog how to follow.
4. Check: `fy doctor` reports the tools a run, `fy next` and pull requests need, the git
   version, whether the Herdr server answers, the guardrails file, and whether `bd` and
   `fy` resolve from a login shell, with that `bd`'s version and whether it is the one
   Factory pins; fix what it marks MISSING and run it again.

## First task

On a small repo of yours, from the branch you have checked out:

1. `fy init ~/src/app` sets up Beads there and writes `.factory/gate` from the repo's
   convention (see [The gate](#the-gate)), and an `AGENTS.md` stub with a `CLAUDE.md`
   link to it where the repo has neither. Read the gate and run it once with
   `bash .factory/gate`. Each task gets a fresh worktree, so the gate must install what it
   needs: for npm, `npm ci && npm test` where `fy init` writes `npm test`. Commit what
   `fy init` wrote, since runs need the gate committed, and push it if you will want a
   pull request. On a public remote, put `FACTORY_BD_PUSH=0` in `.factory/env` first,
   unless the tasks may be public.
2. `fy run ~/src/app "Add a --version flag"` files the task as a bead and runs it in this
   terminal, which shows each step. In Herdr a workspace opens for it, its tab named after
   the bead id: the builder's pane on the left, the planner's and the reviewer's on the
   right.
3. Answer the planner if it asks you something, then approve the plan in its dialog, and
   later the build in the builder's. A Herdr toast tells you whenever one waits for you.
4. The reviewed branch is `factory/<bead-id>-<title-slug>`. Merge it yourself, or, while
   the task's agents are still up, open a pull request for it with
   `fy pr ~/src/app <bead-id>`, adding `--no-copilot` without a Copilot subscription;
   `fy clean ~/src/app` tidies up after the merge.

## Use

```sh
# once per repo
fy init    ~/src/app                         # lean bd init, short prefix, gate, AGENTS.md stub
bd -C ~/src/app bootstrap --yes              # ...or, in a fresh clone of one, its tasks from origin

# tasks
fy add     ~/src/app "Add CSV export" "..."  # file a task
fy add     ~/src/app                         # ...or compose title and description in $EDITOR
fy tasks   ~/src/app                         # open tasks: in progress, then next's order
fy tasks   ~/src/app --all                   # ...or every task, as bd list shows them

# runs
fy next    ~/src/app                         # claim the next ready bead and run it
fy run     ~/src/app "Fix flaky login test"  # a one-off, also filed as a bead
fy queue   ~/src/app                         # work through everything that is ready
fy queue   ~/src/app 3                       # ...at most three tasks
fy next    --pr --auto ~/src/app             # open a PR when approved; skip both approvals
fy run     --fresh ~/src/app ap-k3x          # rerun from scratch instead of resuming

# while a run waits for your approval: its dialog in the agent's pane, or from any terminal
fy approve ~/src/app ap-k3x                  # add --allow-protected when the plan must touch protected files
fy reject  ~/src/app ap-k3x 'keep it in one module'
fy abort   ~/src/app ap-k3x

# ...or in any of the task's panes that shows no dialog, where the task is the one there
!fy approve
!fy reject 'keep it in one module'

# afterwards
fy pr      ~/src/app ap-k3x                  # check, push and open a PR for a branch a run left behind; needs its builder agent alive
fy pr      --no-copilot ~/src/app ap-k3x     # ...without the Copilot review
fy clean   ~/src/app                         # drop workspaces, worktrees and branches of merged tasks
fy clean   ~/src/app ap-k3x --force          # ...or of one task you abandoned
fy check   <worktree> main                   # gate + guardrails on a branch, no agents
fy stats   ~/src/app                         # how its tasks went: rounds, failures, notes
fy status                                    # live Factory agents in Herdr
```

`fy init` writes a short `AGENTS.md` (with `CLAUDE.md` linking to it) only when a repo
has neither. Keep it to what the code cannot tell a new engineer: how to verify, layout
where not obvious, rules and reasons. Workflow lives in the prompts, not there.

### Parallel tasks

Run several tasks at once by starting `fy next` (or `fy run`) in separate terminals or
Herdr panes. Each task has its own worktree, workspace and agents; `fy next` claims its
bead atomically, so two starts never pick the same one. `fy queue` itself is sequential
on purpose: one approval prompt at a time per terminal is enough. Watch for two things when
running in parallel: heavy gates compete for CPU, and branches that touch the same files
get rebased when their pull request is opened, conflicts going to the builder, so the
second one pays for the overlap.

### The human gates

Each approval asks you in a question dialog in the agent's pane, the planner's for the
plan and the builder's for the build: pick Approve or Abort (for the plan also Approve,
allow protected paths, which lists the ones the plan names, and Another review round), or
type a note to have it revised. The note arrives as you typed it, with no shell in
between, and ctrl+g opens your editor for a longer one. Keys typed in that pane go to the
dialog: Enter picks the highlighted option, Approve until you move; press Esc on the
dialog first to type there or to talk to the agent.

The approval also takes your answer, whichever comes first, and closes the dialog when it
does: in Factory's terminal, at its prompt; from any terminal, as
`fy approve <repo> <bead-id>`, `fy reject` or `fy abort`; or after a `!` in one of the
task's panes that shows no dialog, which Claude Code and Codex run as a shell command
rather than through the agent: `!fy approve`, `!fy reject '<note>'`, `!fy abort`. A shell
reads such a command before Factory does, so put a note in single quotes, which keep
backticks and `$` as typed; write an apostrophe in them as `'\''`. An agent that runs
without Factory's dialog hook, one an older Factory started or one Herdr restored while
the run went on, shows no dialog: answer in one of these ways. A run without a terminal
waits for the dialog or the commands, which say so when nothing waits for them. The
agents point you to these commands when you tell them a decision in words, and may not
run them themselves. `--auto` skips both approvals; the planner's questions still wait for
your answer. For runs nobody watches, run Factory as a user of its own
(`extras/factory-user/`).

Every answer you give on a task, the planner's questions included, is recorded: in
Factory's state for the task, which the planner reads as `.factory/run/decisions.md`, as a
comment on the bead, and in the pull request's description.

**Questions.** When the task is ambiguous in a way that changes the design, the planner
asks you in its own question dialog, with options where they help, and goes on with your
answers; a toast tells you it waits for your input, and it waits as long as you need. If
you dismiss the dialog, Factory has the planner plan with stated assumptions, which you
see at approval; its Chat about this option does not wait for a chat either, so discuss
the plan at approval or revise it with a note. It also offers to cut a task that is several
features in one. If you agree, the bead becomes the first part, which the run goes on with,
its old text kept in a comment; each further part gets a bead that waits for the one
before it, for `fy next` once that is merged.

**Plan approval.** Factory prints the plan, how the last review round of it went, whether
the plan changed since, and where the round's notes are, and waits; the planner's dialog
says how that round went as well. Answer there, or in Factory's terminal with a letter and
Enter: `a` approve, `p` approve and allow the protected paths the plan names (`fy approve
--allow-protected`), `r` revise with a note, `v` another review round, `b` abort; any
other answer asks again. A note goes to the planner and starts the rounds over: up to
`FACTORY_PLAN_ROUNDS` more, both reviewers checking the plan against your notes and answers
too, until both approve. Another review round does the same with the plan as it is, as for a
last revision nobody has reviewed, or one of yours. The plan comes back with a short note on
what changed and why, and you are asked again; to have it back sooner, stop the run with
Ctrl-C and rerun it. For a change no reviewer needs to see, edit `plan.md`, or talk to the
planner in its pane after Esc on its dialog, first; the builder reads the file. The plan
ends saying whether the build must change protected paths, `Protected paths: none` or
which, so you know whether to allow them; Factory warns when it does not, and shows beside
`p` the paths it reads there. With them allowed, the build may change those, a directory
with the files under it, and no others; the pull request lists them.

**Build approval.** Once the gate, guardrails and both reviewers are happy, Factory prints
the branch's commits and diff stat and waits the same way: the builder's dialog, or `a`
approve, `r` revise with a note, `b` abort. A note goes to the builder and starts the
rounds over: up to `FACTORY_ROUNDS` more of gate, guardrails and reviews, as the reviewers
often object to what it changed, until both approve and you are asked again. Where the
plan asked for pictures or timings of the result, Factory lists them and marks those made
before the last commit. Look at them and at the worktree, or talk to the builder in its
pane after Esc on its dialog, first if you like.

**Merge.** On approval the bead is closed, unless bd keeps it open for an open blocker or
child, which Factory then tells you, and you get a toast; the branch, named
`factory/<bead-id>-<title-slug>` and checked out under Herdr's worktree directory as
`<repo>/factory-<bead-id>`, is yours to merge. Otherwise the bead stays in progress
with a comment saying why, and the workspace stays open. Once merged (squash merges count
when the pull request shows as merged), `fy clean` removes the workspace, worktree and
branch and Factory's state for the task, and closes the bead. It judges a branch merged
against the base the task kept. A task whose bead is still open is kept unless its pull
request shows as merged; close the bead, or drop the task with `fy clean <repo> <bead-id>
--force`. Until a task's branch is merged, the tasks it blocks in bd wait for it: bd has
them ready once its bead is closed, but they would start without its code, so `fy next`
and `fy queue` skip them, naming its pull request, and `fy run` stops on one before
claiming its bead.

### Pull requests and Copilot

<img align="right" width="50%" src="assets/screenshot-copilot.png" alt="The builder's pane during a Copilot round: Factory's prompt hands over the comments and asks for reasons instead of changes where the builder disagrees; the builder reruns clippy, finds both claims wrong, records the answer in a code comment so it is not raised again, and reports done">

With `--pr` (or `FACTORY_PR=1`) an approved branch is first rebased onto origin's base
branch, the builder resolving any conflicts and the gate and guardrails running again if
the rebase changed anything, then pushed and a pull request opened with `gh`: the task as
summary, the checks as a list, the plan folded away. By default Factory then requests a
GitHub Copilot code review, hands the builder every Copilot comment still open, those of
earlier reviews too, gates, pushes, posts one summary comment and resolves the threads it
addressed, and asks again, up to `FACTORY_COPILOT_ROUNDS` times, until a review of the
head commit is clean or recommends approval (its nits left open), or until the builder
answers a round without changing anything. Copilot never approves formally, only in its
review text. Fixes that do not reach the pull request, left uncommitted when the signer
was locked, or failing the gate, hand the task over instead of closing it; `fy pr` checks
and pushes them once they are committed. `--no-copilot` (or `FACTORY_COPILOT=0`) turns it
off.

Last, the pictures and videos the builder saved of the result go on the pull request as a
comment; a rerun adds those that are new or changed. An upload cannot be taken back, and on
a public repo everyone can see it.

A run with `--pr` checks at its start, before it claims a bead, that origin takes a push
without a prompt (a dry-run push, which sends nothing), so that a missing credential stops
it there rather than at the push hours later. A base that is no branch on origin, such as
one merged and deleted there, stops it too, before `fy run` claims its bead; `fy next` and
`fy queue` have claimed theirs by then. The run stops before the rebase when origin's base
does not hold the commit the branch was measured from, such as a commit on your base
branch that you have not pushed. Factory pushes exactly the commit the gate and the
guardrails passed on. A branch that moved on since, as by a fixup you committed by hand,
is checked again before the push, by `fy pr` and by a rerun, which also takes the build
through another round of reviews and your approval.

<br clear="all">

### Run artifacts

They live in `.factory/run/` inside the worktree, ignored by Git: `plan.md`,
`decisions.md` (your answers, with the time, which Factory writes there before each planner
turn), `hooks-plan.json` and `hooks-build.json` (the agents' settings: the dialog hooks and
what the agents may not run), `plan-review-N.md` (Codex), `plan-review-N-build.md`
(builder), `review-N.md` (Codex), `review-N-plan.md` (planner), `response-N.md` (builder's
pushback), `plan-changes.md` (what the planner changed after your note; shown once at the
approval prompt, then removed), `copilot-N.md` and `copilot-N-response.md` (Copilot's
comments and the builder's pushback), `gate-N.log` (also `gate-pr.log` and
`gate-copilot-N.log`), `look/` (the pictures and timings of the result, where the plan
asks for them), and `env.sh` (the PATH the panes' shells start with).

Factory keeps what you decide, and how far the run got, out of the worktree, in its own
state for the task:
`${XDG_STATE_HOME:-~/.local/state}/factory/tasks/<repo>-<hash>/<bead-id>/` holds your
answers and waiver, the resume point (`state`, which `--fresh` clears), `base`, the
commit the branch is measured from, which a rerun keeps, and `gate-pass`, the commit the
gate last passed on with nothing else in the worktree, its log and its command: a rerun
skips the gate on that commit; remove the file to have the gate run again. `fy clean`
removes the directory with the task. Beside the tasks' state, `events.jsonl` keeps what
the runs of the repo's tasks did, a JSON line an event: the runs, each with the agents'
models and the versions of Factory, Herdr, Claude Code and Codex it started on, the
agents' turns, the limits and outages they waited out, the gate, the guardrails, the
reviewers' verdicts and your answers, with the time each took and the tokens the agents
used. `fy clean` leaves it, and `fy stats` sums it up.

### Stats

`fy stats <repo>` shows a row for each of the latest 20 tasks: its outcome and Factory
version, its plan and build rounds, how often the gate and the guardrails failed, the
reviewers' objections, your notes, the time the agents, the gate and you took while the
machine was awake, and the tokens the agents read and wrote. Under the same columns come
the means per finished task for each Factory version, each naming how many tasks it counts
and how many of them were done; then how long limits and outages held the agents up; the
guardrails that failed, by check; and your latest notes, each on one line, cut to fit the
terminal. What goes wrong again and again shows there, to be turned into a guardrail, a
check in the gate, or a memory. The means hint at whether a change to Factory, its prompts
or its models helped, but each version's are of other tasks. To see what a change did, run
one task again from the same base, in a copy of the repo without the memories its first
run left, and compare the two rows.

## How it drives the agents

There is no daemon and no protocol: one foreground Bash process per task talks to Herdr
over its socket CLI. It creates the worktree workspace and panes, starts `claude` and
`codex` in them, sends each prompt with `herdr agent prompt`, and waits on Herdr's agent
lifecycle (`working`, `idle`, `blocked`). It reads an agent's screen only for dialogs: the
startup dialogs it clears, and Claude Code's question dialogs, which Herdr's detection
rules can take for an idle agent, so that it neither types into one nor counts it as the
end of a turn. It also waits for the prompt box of an agent it restarted, which Herdr
reports ready while its session still loads. Handoffs between roles are files in the
worktree's `.factory/run/`: the plan, the reviews with a verdict line, the gate log. Each
agent also replies with what it wrote, so its pane shows the plan or the review; a review
ends with its step and round (`PLAN REVIEW round 1`, `CODE REVIEW round 2`) above the
verdict. Factory never trusts an agent's word for "done": it checks the file exists, runs
the gate itself, and inspects the diff.

Because the state is the worktree, Beads and Factory's own state for the task (see Run
artifacts), the orchestrator is disposable. Kill it or Ctrl-C it: the agents, worktree and
workspace stay, the bead gets a note saying at which step it was interrupted, and `fy run`
with the bead id resumes: it reopens the workspace, closing none of your own panes there,
adopts the agents still alive in it, starts any that is gone (its CLI quit, as for a
switch of accounts) again in its own pane with a new session, and picks up after the last
completed milestone: a written plan, at its next review round; a reviewed plan waiting for
your approval; an approved plan; or an approved build, reusing an open pull request, and
checked again first if the branch has moved on since. `--fresh` starts over. A new task
starts from your checkout's branch, its base, or from origin's copy of it where yours is
only behind, so that it has what was merged on origin since you last pulled. A rerun keeps
the task's base, whatever branch your checkout is on by then; `--fresh` takes the
checkout's anew. After a restart of Herdr's server (a reboot, an update), Herdr brings the
agents back with their sessions but without the arguments Factory started them with; the
rerun starts each such agent again with them, its session resumed, so it keeps its
effort, model, permissions and dialog hook. Where Codex's background server still holds
the reviewer's session, as it does for 30 minutes after the Codex in it quits, the
reviewer goes on in a fork of the session, which keeps its history.

Known startup dialogs (trust prompts, Codex's hook review and transcript overlay) are
cleared from the screen automatically, and a pane whose shell swallowed the startup command
gets a Ctrl-C and a retry; a block it does not recognise becomes a toast, and long waits
print a heartbeat every five minutes so a thirty-minute gate is visibly a wait, not a hang.
An agent still working, or waiting for your answer, after an hour gets you a toast and more
time; only a turn that has stalled by then fails the run.

A usage limit, a broken connection or a failing service ends an agent's turn, but not the
run: Factory reads the error from the agent's session, tells you, and has the agent go on
where it stopped once the limit is reset, or after a minute and then less and less often
until it works. An agent that has gone on meanwhile, by itself, as Claude Code does after a
limit, or because you prompted it, is not prompted again. One you quit, as Codex needs for a
switch of accounts, ends the run, and a rerun starts it anew. A lost login, or a model your
account lacks, stops the run by name: waiting would not help.

## The gate

The gate is your repo's definition of done: the checks the project itself defines, tests,
lint, types, coverage, whatever you would run before merging by hand. It is owned by the
repo and language-specific; Factory only runs it, and never takes an agent's word for it.
It is resolved once per run, in this order, and printed at start:

1. `FACTORY_GATE`, any shell command.
2. `.factory/gate` in the repo, run as `bash .factory/gate`: a committed script, protected
   from the agents. `fy init` writes one from the repo's convention for you to review.
3. The repo's own convention, detected: `bin/test`, `just ci`, a Makefile `ci`, `check`
   or `test` target, or the language default for Cargo, npm, pyproject, Go, Mix, Gradle,
   Maven.
4. Otherwise the run refuses to start and says what to add.

After each build or revision the gate runs in the worktree, output to
`.factory/run/gate-N.log`; exit code zero means pass. On failure the builder gets the
last forty lines and one round to fix, rerun and commit. Guardrails run only after the
gate passes, and reviews only after both: the reviewers read the gate's log instead of
running the gate again. Before the bead is closed Factory checks again that the gate
passed on the branch's tip and that the guardrails hold.
The gate does not run again on a commit it already passed on, as on a rerun, while its
command is the same and the worktree had no file changed or added, nor an ignored one at a
protected path, when it passed and has none now: Factory says so, and that round's log
names the one of the pass.

### What belongs in a gate

Everything language-specific, and everything you would otherwise have to say in prose:

- **Tests**, with a coverage threshold if you want coverage enforced. Factory does not
  check coverage itself; for instance, a `--fail-under` in the gate does.
- **Formatting and lint** as errors, not warnings, so a run cannot go green on a nit.
- **Type checks and static analysis**, including security scanners.
- **Custom rules** for the shortcuts you have seen agents take in this codebase:
  semgrep patterns, "no default values", "no skipped tests", banned constructs.
- **Architecture tests** (ArchUnit, Konsist, dependency-cruiser, pytestarch and the
  like) when a module boundary matters. This is where design rules become mechanical.
- **Fixtures that prove the gate itself fails** on bad input. A gate that has never
  been seen to go red is a guess.

Three properties matter more than the tool list. The gate must fail loudly or not at
all: a missing tool is a failure, never a skip. It must run the same way locally and in
CI, so the agents cannot pass here and fail there. And it should be fast enough to run
after every build round, or split into a fast part and a full part the way `bin/test`
and `bin/check-fast` do in a well-kept repo.

### A good starting point

For a new project, [AI Guardrails](https://github.com/florianbuetow/ai-guardrails) by
Florian Bütow ships copier blueprints for Python, Java, Go, Rust, Kotlin, Scala, Clojure,
Elixir, C++, TypeScript and shell that already contain all of the above behind one
`just ci`: formatting, lint, type checks, security scan, dependency hygiene, spell check,
custom semgrep rules, coverage thresholds, architecture tests, and a pre-commit hook that
runs the same thing. Factory detects `just ci` on its own, so a repo scaffolded from a
blueprint needs no gate setup at all, and Factory's own guardrail patterns are adapted
from the same rules. For an existing project, borrowing a blueprint's `justfile` and
`config/semgrep/` is the quickest way to a strict gate.

Commit hooks are the project's business, not Factory's. Factory installs none and does not
need any, since it runs the gate itself on the committed branch; but a repo's hooks do run
for the builder's commits, because worktrees share them, and fast ones give the builder
feedback before the gate does. Keep them fast and leave the slow checks to the gate.

Factory stays language-agnostic; whatever the gate says is done, is done.

## Guardrails

Where the gate asks "does it work", the guardrails ask "was it done honestly". They are
Factory's own checks, language-agnostic and the same for every repo, run on the branch
after the gate passes and before review. They, the reviewers and the build's approval read
the branch from where it forks off its base, a commit Factory records and moves on only
when it rebases the branch for a pull request, or when the branch took in newer commits of
its base that origin holds; a base ref that no longer holds that commit, as when your
`main` was rewritten, stops the run. Newer commits only your `main` holds, as a fix of
yours the builder merges before you push it, are measured from on each check but not
recorded, as in a repo without an origin: rewriting that fix stops nothing, and until the
builder merges `main` again the branch's copy of the old fix counts as its own. Each
check's name, as `fy stats` and a hand-over give it, follows it in parentheses.

- No added line matches `guardrails.txt` (`lines`): suppressions such as `noqa` or
  `eslint-disable`, skipped tests, `|| true`, and `+Subproject commit`, the line of a
  submodule added or pointed at another commit, which is yours to do after the merge.
  Adapted from [AI Guardrails](https://github.com/florianbuetow/ai-guardrails). A repo's
  own `.factory/guardrails.txt` replaces the list: copy the default and edit it. A pattern
  sees each added line of a text file outside `.factory/` with diff's `+` in front (`^\+`
  anchors it); a renamed file's lines count only where it changed, a binary file has
  none, and a pattern grep cannot read fails the check.
- A change to code files also touches a test file (`tests`; `FACTORY_REQUIRE_TESTS=0`
  relaxes it). In Rust a `#[test]` or an assertion added to the changed file will do; a
  branch that only deletes or moves files needs none.
- At least one commit, no build artifact committed, and nothing uncommitted but in
  `.factory/run/` or your own `.factory/env` in the repo's main checkout (`commits`,
  `artifacts`, `clean`); a task whose checkout reads as changed stops before any agent
  works.
- No protected path changed: `.factory/` but `.factory/run/`, and each pathspec in
  `.factory/protected`, where a line git cannot read fails the check (`protected`). You
  waive it at plan approval for the paths the plan names, as when a task adds the gate.
- No ignored file at a protected path, which the gate would read unseen, such as an
  ignored `.mise.local.toml`, waiver or not (`ignored`).
- No symlink to a place the branch does not hold, waiver or not; one to a directory, the
  worktree's top included, only with the waiver, as a path the plan names (`symlinks`).
- Nothing committed in `.factory/run/` (`run_dir`), and a diff git can read (`readable`).
- A worktree git reads as the top of its checkout (`top`), one the task repo lists.
- The planner and the reviewers leave the code untouched: what one of their turns changes,
  an ignored file at a protected path included, is sent back once, and a turn that commits
  or checks out stops the run.

The guardrails catch the honest mistakes and shortcuts of an agent doing its job. They are
not containment: an agent's shell runs as you, so one set on beating them can write
Factory's state for the task, your answers in it included, the repo's git dir and config,
commits on your `main`, and what lies outside the worktree or out of git's view. Isolate
the run against that (see Sandboxing), and read the pull request's diff before you merge.
Not supported: a sparse checkout, whose missing files read as deleted; a worktree on a
filesystem without executable bits, where every executable file reads as changed.

## Sandboxing

Only the Codex reviewer runs in a sandbox, Codex's `workspace-write`: its commands write
only in the worktree, the repo's `.beads` and temp dirs, have no network, and it never
asks to run one outside. It needs no more, as reviewers read the gate's log rather than
run the gate.

The planner and the builder run as you, in Claude Code's auto mode
(`FACTORY_CLAUDE_PERMISSIONS`), whose classifier blocks actions it judges risky, and with
Factory, `gh` and `git push` denied them: checks on what they do, not a sandbox. The gate
runs as you too, on the builder's code.

Factory does not turn on Claude Code's own sandbox. The builder writes its commits into
the repo's `.git`, outside its worktree; signs them through your signing agent's socket if
you sign yours, and on Linux, letting that socket through lets every Unix socket through;
and fills build caches in your home. More to the point, whatever a sandbox stopped the
builder from doing, it could write into a test, which the gate then runs as you. To
isolate a run, run Factory, Herdr and the agents in a VM or a container, or as a user that
holds only the credentials a run needs, as `extras/factory-user/` sets up.

## Knobs

| env | default |
|---|---|
| `FACTORY_PLAN_MODEL` | `claude-fable-5-2` |
| `FACTORY_BUILD_MODEL` | `claude-opus-5-6` |
| `FACTORY_REVIEW_MODEL` | `gpt-6.3-astra` |
| `FACTORY_PLAN_EFFORT` | `max` (`low`, `medium`, `high`, `xhigh`, `max`) |
| `FACTORY_BUILD_EFFORT` | `xhigh` (the same levels) |
| `FACTORY_REVIEW_EFFORT` | `xhigh` (the same levels, and `ultra`) |
| `FACTORY_PLAN_ROUNDS` | `5` plan review rounds (always at least one); a note of yours starts them over |
| `FACTORY_ROUNDS` | `3` build / review rounds; a note of yours starts them over |
| `FACTORY_CLAUDE_PERMISSIONS` | `auto` (any Claude Code permission mode) |
| `FACTORY_GATE` | discovered: `.factory/gate`, then the repo's convention |
| `FACTORY_REQUIRE_TESTS` | `1`: code changes must also touch a test file |
| `FACTORY_APPROVAL` | `ask`; `auto` skips the plan and build approvals (`--auto`) |
| `FACTORY_PR` | `0`; `1` opens a pull request (`--pr`) |
| `FACTORY_COPILOT` | `1`; `0` skips the Copilot review loop (`--no-copilot`) |
| `FACTORY_COPILOT_ROUNDS` | `3` Copilot review rounds |
| `FACTORY_BD_PUSH` | `1`: push the Beads database to its sync remote after tasks, adds, PRs and cleans |
| `FACTORY_FRESH` | `0`; `1` starts over instead of resuming (`--fresh`) |
| `FACTORY_WORKSPACE_SCRIPT` | none; a command run once in each workspace Factory makes for a task (see Optional extras) |

`fy help` prints the current values, and `fy help <repo>` those with the repo's
`.factory/env` applied.

A repo can commit its own defaults in `.factory/env`, one `FACTORY_NAME=value` per line,
blank lines and `#` comments allowed; Factory reads it from the top of the checkout, and a
name there that is no knob stops the command. The file is parsed, never sourced: values
are taken verbatim, with no quotes and no expansion. Precedence is flags, then the
environment, then `.factory/env`, then the defaults above. Like the gate, the file is
protected from the agents.

## Optional extras

None required; each was worth it in practice. Anything you install into Claude Code or
Codex applies to every run.

**Library docs and GitHub code search, for all agents.**

```sh
claude plugin install context7@claude-plugins-official
claude mcp add --scope user --transport http grep_app https://mcp.grep.app
codex mcp add context7 --url https://mcp.context7.com/mcp
codex mcp add grep_app --url https://mcp.grep.app
```

Without `--scope user`, Claude Code adds a server for the repo you are in only. Context7's
plugin gives the Claude Code agents nothing until you have signed in to it once, through
`/mcp`.

Codex runs without approvals in Factory, so give grep.app a pass in `~/.codex/config.toml`:

```toml
[mcp_servers.grep_app]
url = "https://mcp.grep.app"
default_tools_approval_mode = "approve"
```

**Language servers for the Claude Code agents.** One plugin per language you build in,
for instance the ones below; each expects its server binary on the PATH of a fresh login
shell. The official marketplace has more (C/C++, C#, Swift, Lua, PHP).

```sh
claude plugin install pyright-lsp@claude-plugins-official        # needs pyright
claude plugin install ruby-lsp@claude-plugins-official           # needs ruby-lsp (gem install ruby-lsp)
claude plugin install typescript-lsp@claude-plugins-official     # needs typescript-language-server
claude plugin install gopls-lsp@claude-plugins-official          # needs gopls
claude plugin install rust-analyzer-lsp@claude-plugins-official  # needs rust-analyzer
claude plugin install kotlin-lsp@claude-plugins-official         # needs kotlin-lsp
claude plugin install metals-lsp@factory-extras                  # Scala; needs metals, see below
claude plugin install jdtls-lsp@claude-plugins-official          # needs jdtls and JAVA_HOME
mise use -g 'npm:pyright' 'npm:typescript-language-server' 'npm:typescript' 'go:golang.org/x/tools/gopls'
```

`jdtls` cannot start through a mise `java` shim; point `JAVA_HOME` at a real JDK in your
login profile, e.g. `export JAVA_HOME="$(mise where java@21)"`. Scala has no official
plugin, so `extras/claude-marketplace` in this repo ships `metals-lsp`: install Metals with
`cs install metals`, register the marketplace once with
`claude plugin marketplace add <path to extras/claude-marketplace>`, then install as above.
Codex has no language server support; the gate covers that side.

**A code graph for large codebases.** [CodeGraph](https://github.com/colbymchenry/codegraph)
indexes a checkout into a local symbol graph that all agents query through one MCP tool,
which saves many file-by-file reads on big repos; on small ones the language servers above
already cover it. `codegraph install` wires it into both `claude` and `codex`. Its index is
per checkout and is not built on its own, so give each Factory worktree one, for instance
from a Claude Code `SessionStart` hook or the first line of your gate:

```sh
[ -d .codegraph ] || codegraph init
```

**A compiler cache for Cargo builds.** A task's worktree starts with an empty `target/`, so
each task pays for a full build, a long one with C++ behind a build script.
`extras/cargo-sccache/` puts [sccache](https://github.com/mozilla/sccache) in front of the
compilers, so that a new worktree gets much of its dependencies' compiled code from the
cache; its README has the setup. Do not give the worktrees one `target/` instead
(`CARGO_TARGET_DIR`, `build.target-dir`): Cargo does not tell checkouts apart, so a task
can pass its gate on another task's binaries.

**GitHub for the Codex reviewer.** GitHub's remote MCP server, authenticated with a
token in an environment variable (Herdr panes are non-login shells, so `.bashrc`). Make
it a fine-grained token that can only read (contents, issues, pull requests): one that
can write lets the agent change your repositories on GitHub.

```sh
codex mcp add github --url https://api.githubcopilot.com/mcp/ \
  --bearer-token-env-var CODEX_GITHUB_PERSONAL_ACCESS_TOKEN
```

The builder side gets the same through `claude plugin install github@claude-plugins-official`,
which reads its token from `GITHUB_PERSONAL_ACCESS_TOKEN`. Make that one read-only as
well: the planner and the builder both load the plugin, and Factory's deny rule refuses
them `gh`, not MCP tools.

**Unsigned commits on the tasks' branches.** GitHub makes a commit of its own of a squash
merge and signs it, so where you merge that way your signatures on a task's commits go
nowhere, while a locked signer holds each of them up. Unless a rule on the repo asks for
them, turn them off in Factory's worktrees alone:

```sh
mkdir -p ~/.config/git
git config --global 'includeIf.gitdir:.git/worktrees/factory-*.path' '~/.config/git/factory-unsigned'
git config --file ~/.config/git/factory-unsigned commit.gpgSign false
```

**Desktop notifications.** Factory's toasts (plan or build ready, questions, blocked,
needs you, done) are Herdr notifications, so where they appear is Herdr's `[ui.toast]
delivery` setting: `herdr` shows them inside Herdr only, `system` hands them to the
desktop's notification service so an approval request reaches you on another workspace,
`terminal` asks the terminal you attach from to show one, and `off` shows none. Set it in
`~/.config/herdr/config.toml` and apply with `herdr server reload-config`.

**Pane names on Omarchy.** Factory names its panes build, plan and review, and Herdr
draws a pane's name on its frame. Omarchy's stock Herdr config draws tmux's dividers
instead, with no outer frame, so only the review pane, under the planner's, shows its
name. Herdr's defaults frame every pane: set `pane_outer_borders = true` and
`pane_gaps = true` under `[ui]` in the same file, and apply them the same way.

**Herdr agent integrations.** `herdr integration install claude` switches Herdr from
screen heuristics to hook-based state for Claude Code, which makes idle and blocked
detection more reliable; `codex` did so for Codex until Herdr 0.9.5, which reads Codex's
screen again. Factory handles the known startup dialogs either way, and hands
one it cannot clear to you, waiting for your answer as long as you need.

**Beads housekeeping.** `fy init` sets `beads.role` so Beads stops warning, and gives the
beads a short prefix from the repo's name: the initials of several words (AllesBuien
`ab-…`), else a word's first and last character (Blik `bk-…`); `--prefix` picks another.
Left to itself, bd inherits the prefix of a `.beads` in a directory above, such as a Gas
Town's `hq`, and `bd rename-prefix` renames an existing one. Factory takes a bead id only
as lowercase letters and digits on either side of one hyphen, starting with a letter
(`ab-x7k`), and a child's numbers after dots (`ab-x7k.1`); `fy run` files anything else,
and an id bd does not know, as the title of a new task.

**A private repo for the tasks.** On a public code repo, the tasks and the agents' notes
can live in a private repo of their own, as Factory pushes wherever Beads does. That repo
needs a first commit, since Dolt does not push into an empty one, and the code repo needs
the change `bd config set` makes to `.beads/config.yaml`, which bd does not commit: a fresh
clone without it would start an empty database and push its tasks to the code repo again.

```sh
gh repo create you/app-beads --private --add-readme
bd -C ~/src/app dolt remote remove origin
bd -C ~/src/app dolt remote add origin git+https://github.com/you/app-beads.git
bd -C ~/src/app config set sync.remote git+https://github.com/you/app-beads.git
bd -C ~/src/app dolt push
git -C ~/src/app commit -m 'chore: the tasks live in app-beads' .beads/config.yaml
git -C ~/src/app push
git -C ~/src/app push origin --delete refs/dolt/data refs/heads/__dolt_remote_info__
```

The last line drops the copy the code repo held until then; run it before that repo goes
public. `bd bootstrap --yes` in a fresh clone then takes the tasks from the private repo,
for anyone with access to it.

**Rendered Markdown at the prompts.** With [glow](https://github.com/charmbracelet/glow) on
your PATH, the plan is rendered in the terminal instead of
printed as-is. The look is glow's own: its config (`glow config`) picks the style, a
built-in one or a JSON of your own, for example a Nord one to match your terminal theme.

**Tabs of your own beside the agents.** `FACTORY_WORKSPACE_SCRIPT` names a command, set in
your environment or a repo's `.factory/env`, that Factory runs once in each workspace it
makes for a task, when the agents are up there: in the worktree, with the workspace's id,
the worktree and the task's id as its arguments. A failure is told, and the run goes on.
`extras/workspace-tabs/tabs` opens mine, each behind the agents' tab: the plan and the
reviews in glow (`r` in its file list lists files written since), the changes not
committed yet in hunk, the history in tig, the code in nvim, and a shell to try the build
in before approving it.

```sh
export FACTORY_WORKSPACE_SCRIPT=~/Projects/factory/extras/workspace-tabs/tabs
```

![The glow tab of that Rust task's workspace: the plan on the left; on the right the builder's review of the plan above Codex's, which ends in its verdict](assets/screenshot-glow.png)

## Why so lean

Factory is a single Bash script of about four thousand lines, and that is the point.
Current models plan, build and review well when given a clear task, a real codebase and
a hard definition of done; what they need from a harness is less than the frameworks of
a year ago assumed. So Factory bets on a few things:

- **Short prompts over rulebooks.** Each role gets a paragraph: the task, the gate, where
  to write. Long instruction files drift, contradict each other, and get skimmed. DHH
  reports the same from the other side: the system prompt Anthropic ships for Opus 5
  shrank by 80% because the model "was actually being damaged by overly prescriptive
  humans".
- **Mechanical gates over instructions.** "Do not skip tests" is a sentence an agent can
  ignore; a guardrail that rejects the diff is not. Whatever can be checked, is checked.
- **Two model families over one.** A second reviewer from a different family catches
  different mistakes, at the cost of one extra turn. Beyond two, returns diminish and
  dialogs multiply.
- **Your own tools over a toolbox.** The agents are plain `claude` and `codex` sessions;
  every skill, MCP server and hook you already use applies. Factory itself adds only its
  settings to the planner's and the builder's sessions (`--settings`): the dialog hooks
  and a deny rule for `git push`, `gh` and Factory itself.
- **Humans at the points that matter.** Approving the plan, approving the build, and
  merging. Everything in between runs on its own, and every stop becomes a toast.
- **State in the repo's orbit.** Tasks and memories live in Beads beside the code and
  travel with the Git remote; run artifacts live in the worktree and disappear with it.

When a step turns out not to pull its weight, it goes. The plan interview, the design
check and the tests-required rule each earned their place on a real task first.

## Inspiration

Factory borrows deliberately, and leaves out even more deliberately.

- [Oh My OpenAgent](https://github.com/code-yeongyu/oh-my-openagent) showed the value of
  distinct roles on distinct models: a planner that interviews, an executor, a plan critic
  and a plan consultant before anything is built, and a loop that does not stop until the
  work is done. Factory keeps the roles, the interview, the dual plan review and the loop,
  and drops the harness around them.
- [Gas Town](https://github.com/gastownhall/gastown) and
  [Beads](https://beads.gascity.com/) showed that agents need a work ledger
  that outlives a session: tasks, comments and memories in a database beside the code,
  pushed with it. Factory uses Beads as is and skips the town.
- [AI Guardrails](https://github.com/florianbuetow/ai-guardrails) showed that the rules
  worth having are the ones a machine checks: a strict gate, forbidden patterns, no silent
  defaults. Factory's guardrails and its own CI follow that model.
- [DHH on the Lex Fridman Podcast](https://www.youtube.com/watch?v=NYFGCESmikA) (#501,
  [transcript](https://lexfridman.com/dhh-2-transcript/)) showed the working style
  Factory is built for: state the problem, not the recipe; several models in panes side
  by side; agents reviewing pull requests and reporting back; the human reviewing the shape
  of everything and the lines of what is critical. Omarchy Quattro shipped that way with
  no line written by hand.

## Contributing

Issues are welcome, most of all about a run that went wrong: say what you ran and what
happened, and add what you can share of the task's `.factory/run/` and of its lines in
`events.jsonl`. A change needs such a failure behind it, or a mistake an agent is likely to
make, and a new step, check or knob has to earn its place on a real task first. So for
more than a fix, open an issue before a pull request. A pull request has to pass `just ci`.

## Develop

```sh
just ci      # shfmt, shellcheck, bash -n, guardrails applied to ourselves, codespell, bats
just outdated # the tools in mise.toml that have newer releases, to check before a release
```

Commits follow [Conventional Commits](https://www.conventionalcommits.org/): `feat:`,
`fix:`, `docs:`, `test:`, `chore:`, with an optional scope such as `docs(readme):`.

## License

MIT, see `LICENSE`.
