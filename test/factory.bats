#!/usr/bin/env bats
bats_require_minimum_version 1.5.0
# Unit tests for factory's functions; Herdr, Beads, gh and the agents are stubbed.

setup() {
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 # the fixtures' git ignores this machine's config
  local git_env
  mapfile -t git_env < <(git rev-parse --local-env-vars)
  unset "${git_env[@]}" "${!FACTORY_@}" HERDR_PANE_ID # a hook's GIT_DIR or GIT_INDEX_FILE, the knobs the shell exported, a Herdr pane's id
  # shellcheck source=../factory
  source "$BATS_TEST_DIRNAME/../factory"
  FACTORY_REQUIRE_TESTS=0 # the fixtures below change code without tests on purpose
  TMP=$(mktemp -d)
  export XDG_STATE_HOME=$TMP/state   # Factory's own task state, kept off this machine's
  export XDG_CONFIG_HOME=$TMP/config # and git's global ignore and attributes
  TASK_STATE=$TMP/task               # a run's, as task_context names it
  toast() { :; }                     # no desktop notifications from the tests
  glow() { cat "$1"; }               # nor this machine's glow and its config
  pause_for_pane_reply() { :; }      # nor the pause for an agent's reply in its pane
  # the human's answers go to a file the tests read, not to a bead; the real one is kept
  eval "real_$(declare -f record_answer)"
  record_answer() { printf '%s\n' "$2" >>"$TMP/recorded"; }
  # a run records no version of this machine's Herdr, Claude Code and Codex; the real one is kept
  eval "real_$(declare -f tool_version)"
  tool_version() { :; }
}

teardown() {
  rm -rf "$TMP"
}

# make_repo: one commit on main, then a work branch. Sets REPO.
make_repo() {
  REPO="$TMP/repo"
  git init -q -b main "$REPO"
  git -C "$REPO" config user.email t@example.invalid
  git -C "$REPO" config user.name t
  mkdir -p "$REPO/.factory"
  printf '#!/bin/sh\nexit 0\n' >"$REPO/.factory/gate"
  printf 'echo hi\n' >"$REPO/run.sh"
  git -C "$REPO" add -A
  git -C "$REPO" commit -qm base
  git -C "$REPO" checkout -qb work
}

# merge_work: main takes the work branch, so that the next change's base has what it holds
merge_work() {
  git -C "$REPO" checkout -q main
  git -C "$REPO" merge -q work
  git -C "$REPO" checkout -q work
}

# add_submodule path: a submodule at path, of a repo with one empty commit
add_submodule() {
  git init -q "$TMP/lib"
  git -C "$TMP/lib" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m lib
  git -C "$REPO" -c protocol.file.allow=always submodule add -q "$TMP/lib" "$1"
}

# add_origin: a bare clone of REPO becomes its origin remote
add_origin() {
  git clone -q --bare "$REPO" "$TMP/origin.git"
  git -C "$REPO" remote add origin "$TMP/origin.git"
}

# upstream path content message: a commit on origin's main that writes the file, made in a clone
# of origin at $TMP/other, as a teammate's merged change would be
upstream() {
  [[ -d $TMP/other ]] || git clone -q -b main "$TMP/origin.git" "$TMP/other"
  printf '%s' "$2" >"$TMP/other/$1"
  git -C "$TMP/other" add -- "$1"
  git -C "$TMP/other" -c user.name=t -c user.email=t@example.invalid commit -qm "$3"
  git -C "$TMP/other" push -q origin main
}

# task_worktree: a factory/toy-9 checkout with its run dir, as a waiting run has it
task_worktree() {
  git -C "$REPO" checkout -q main
  git -C "$REPO" worktree add -q -b factory/toy-9 "$TMP/wt-9"
  mkdir -p "$TMP/wt-9/.factory/run"
}

# task_opened: the toy-9 task once its run has the worktree open (task_context, then
# open_task_workspace on Herdr's answer), with a gate that passes at once
task_opened() {
  task_worktree
  TASK_ID=toy-9 TASK_TITLE=t
  task_context "$REPO"
  open_workspace() { WS=w9 WT=$TMP/wt-9 BUILD_PANE=p9; }
  open_task_workspace "$REPO" 2>/dev/null
  run_gate() { :; }
}

# as_task bead-id: TASK_ID and TASK_STATE, as a run of that task in REPO has them
as_task() {
  TASK_ID=$1
  TASK_STATE=$(task_state "$REPO" "$1")
}

# waive [path...]: the human allowed protected paths at the plan's approval, the ones given as
# the plan named them, where Factory keeps them for the run
waive() {
  local p
  mkdir -p "$TASK_STATE"
  : >"$TASK_STATE/allow-protected"
  for p in "$@"; do printf '%s\n' "$p" >>"$TASK_STATE/allow-protected"; done
}

# the globals human_gate reads for its messages
fake_task() {
  TASK_ID=toy-1
  TASK_TITLE=t
}

# fake_state: TASK_STATE, Factory's state for the fake task, in the test's own dir
fake_state() { TASK_STATE=$TMP/state; }

# plan_ready: a plan waiting for the human, as plan_phase hands it to human_gate; a plan round
# only says that it ran
plan_ready() {
  fake_task
  FACTORY_APPROVAL=ask
  WT=$TMP
  mkdir -p "$TASK_STATE" # where the gate takes its answers
  printf 'the plan\n' >"$TMP/plan.md"
  hands_off() { "${@:4}"; } # the turn alone: its checks read a git repo, which this is not
  tree_state() { :; }       # its snapshot of the tree, which is no git repo here
  plan_round() {            # both reviewers approve
    printf 'plan round %s\n' "$1"
    PLAN_VERDICT="APPROVE APPROVE"
  }
}

# gate_opens [kind]: wait until the gate in $TASK_STATE listens for the plan (or the build), as a
# human in a pane would: an answer sent before would be one the gate drops as stale. After a
# minute it gives up and lets the answer go, so that a gate that never opens fails its test
# instead of hanging it; on a busy machine a gate can take many seconds to open.
gate_opens() {
  local _
  for _ in $(seq 600); do
    grep -qs "^${1:-plan} " "$TASK_STATE/waiting" && return 0
    sleep 0.1
  done
}

# hint_marked: the gate's word to a run without a terminal on where to answer (no_terminal_hint)
# also leaves $TMP/hinted, which hint_seen waits for, up to a minute, as a human in a pane
# waits to be asked. The gate says it once its stdin is at its end: an answer that came
# before would be taken first, and a test that checks the hint would find none.
hint_marked() {
  eval "real_$(declare -f no_terminal_hint)"
  no_terminal_hint() {
    real_no_terminal_hint "$@"
    : >"$TMP/hinted"
  }
}
hint_seen() {
  local _
  for _ in $(seq 600); do
    [[ -e $TMP/hinted ]] && return 0
    sleep 0.1
  done
}

# the branch globals the gates and guards read, as task_context and open_workspace set them,
# and the base Factory records as it takes up the worktree
on_work_branch() {
  WT=$REPO
  BASE=main
  BRANCH=work
  TASK_REPO=$REPO
  TASK_ID=${TASK_ID:-toy-1}
  record_base
}

commit_all() {
  git -C "$REPO" add -A
  git -C "$REPO" commit -qm "$1"
}

# resolve_task, task_context and compose_task set globals; print them so tests can assert on
# output. They sit above the tests: a global assigned in a test body and read further down the
# file is a lost subshell change to shellcheck (SC2031).
composed() {
  compose_task 2>/dev/null
  printf '%s\n---\n%s' "$TASK_TITLE" "$TASK_DESC"
}

resolved() {
  resolve_task "$@" 2>/dev/null
  printf '%s: %s\n---\n%s' "$TASK_ID" "$TASK_TITLE" "$TASK_DESC"
}

context_of() {
  task_context "$1"
  printf '%s\n' "$GATE" "$BASE" "$BRANCH" "$PLAN_AGENT $BUILD_AGENT $REVIEW_AGENT"
}

@test "is_bead_id: prefix-hash, and a child's numbers after dots" {
  is_bead_id toy-bx4
  is_bead_id bd-a3f8e9
  is_bead_id ab-x7k.1 # a child, as bd create --parent names one
  is_bead_id ab-x7k.1.2
  run ! is_bead_id "Add a farewell function"
  run ! is_bead_id "toy"
  run ! is_bead_id ab-x7k.
  run ! is_bead_id ab-x7k.x
}

@test "verdict_of: the last VERDICT line" {
  printf 'notes\nVERDICT: REVISE\nmore\nVERDICT: APPROVE\n' >"$TMP/r.md"
  [ "$(verdict_of "$TMP/r.md")" = APPROVE ]
  printf 'VERDICT:REVISE\n' >"$TMP/r.md"
  [ "$(verdict_of "$TMP/r.md")" = REVISE ]
  printf 'no verdict here\n' >"$TMP/r.md"
  run ! verdict_of "$TMP/r.md"
  run ! verdict_of "$TMP/missing.md"
}

@test "resolve_gate: env wins, then .factory/gate, then just ci, else error" {
  make_repo
  FACTORY_GATE="make check" run resolve_gate "$REPO"
  [ "$output" = "make check" ]
  unset FACTORY_GATE
  [ "$(resolve_gate "$REPO")" = "bash .factory/gate" ]
  rm "$REPO/.factory/gate"
  printf 'ci:\n\ttrue\n' >"$REPO/justfile"
  [ "$(resolve_gate "$REPO")" = "just ci" ]
  rm "$REPO/justfile"
  run resolve_gate "$REPO"
  [ "$status" -ne 0 ]
  [[ $output == *"no gate"* ]]
}

@test "protected_globs: all of .factory/ but the run dir, plus .factory/protected" {
  make_repo
  printf '# keep\nsrc/legacy/*\n\n' >"$REPO/.factory/protected"
  run protected_globs "$REPO"
  [ "${lines[0]}" = ".factory" ]
  [ "${lines[1]}" = ":(exclude).factory/run" ]
  [ "${lines[2]}" = "src/legacy/*" ]
  [ "${#lines[@]}" -eq 3 ]
}

@test "load_repo_env: .factory/env fills unset knobs, the environment wins, bad lines die" {
  make_repo
  printf '# repo defaults\n\nFACTORY_ROUNDS=5\nFACTORY_PR=1\nFACTORY_GATE=just test # verbatim\n' >"$REPO/.factory/env"
  ENV_KNOBS=FACTORY_PR
  FACTORY_ROUNDS=3
  FACTORY_PR=0
  unset FACTORY_GATE
  load_repo_env "$REPO"
  [ "$FACTORY_ROUNDS" = 5 ]
  [ "$FACTORY_PR" = 0 ]
  [ "$FACTORY_GATE" = "just test # verbatim" ]
  run load_repo_env "$TMP/nowhere"
  [ "$status" -eq 0 ]
  printf 'export FACTORY_ROUNDS=5\n' >"$REPO/.factory/env"
  run load_repo_env "$REPO"
  [ "$status" -eq 1 ]
  [[ $output == *"expected FACTORY_NAME=value"* ]]
  printf 'FACTORY_HOME=/elsewhere\n' >"$REPO/.factory/env"
  run load_repo_env "$REPO"
  [ "$status" -eq 1 ]
  [[ $output == *"not a knob"* ]]
  # from any dir of the checkout; a name that is no knob stops the command
  mkdir -p "$REPO/sub"
  printf 'FACTORY_ROUNDS=7\n' >"$REPO/.factory/env"
  load_repo_env "$REPO/sub"
  [ "$FACTORY_ROUNDS" = 7 ]
  printf 'FACTORY_REQUIRE_TEST=0\n' >"$REPO/.factory/env"
  run load_repo_env "$REPO"
  [ "$status" -eq 1 ]
  [[ $output == *"FACTORY_REQUIRE_TEST is not a knob (see factory help)"* ]]
  # a command that reads no knob leaves the file alone; one that reads them says what it set
  printf 'FACTORY_ROUNDS=5\n' >"$REPO/.factory/env"
  run main stats "$REPO"
  [[ $output == *"no runs of the tasks of $REPO recorded yet"* ]]
  [[ $output != *"knobs from"* ]]
  run main pr "$REPO"
  [[ $output == *"knobs from $REPO/.factory/env: FACTORY_ROUNDS"* ]]
  # factory add reads one, whether to push the beads
  mkdir "$REPO/.beads"
  printf 'FACTORY_BD_PUSH=0\n' >"$REPO/.factory/env"
  bd() { printf '%s\n' "$*" >>"$TMP/bd.log"; }
  run main add "$REPO" "A title"
  [ "$status" -eq 0 ]
  [[ $output == *"knobs from $REPO/.factory/env: FACTORY_BD_PUSH"* ]]
  grep -q 'create A title' "$TMP/bd.log"
  run -1 grep -q 'sync.remote' "$TMP/bd.log"
}

@test "check_knobs: the defaults pass, ultra only for the reviewer; a typo in an effort, the approval, a flag or a count dies" {
  run check_knobs
  [ "$status" -eq 0 ]
  FACTORY_PLAN_EFFORT=max FACTORY_BUILD_EFFORT=low FACTORY_REVIEW_EFFORT=ultra FACTORY_APPROVAL=auto run check_knobs
  [ "$status" -eq 0 ]
  FACTORY_BUILD_EFFORT=ultra run check_knobs
  [ "$status" -eq 1 ]
  [[ $output == *"FACTORY_BUILD_EFFORT=ultra: not an effort level (low, medium, high, xhigh, max)"* ]]
  FACTORY_REVIEW_EFFORT='high xhigh' run check_knobs
  [ "$status" -eq 1 ]
  [[ $output == *"(low, medium, high, xhigh, max, ultra)"* ]]
  FACTORY_APPROVAL=Ask run check_knobs # anything but ask would pass both gates unasked
  [ "$status" -eq 1 ]
  [[ $output == *"FACTORY_APPROVAL=Ask: ask or auto"* ]]
  FACTORY_PR=true run check_knobs
  [ "$status" -eq 1 ]
  [[ $output == *"FACTORY_PR=true: 0 or 1"* ]]
  FACTORY_ROUNDS=0 run check_knobs
  [ "$status" -eq 1 ]
  [[ $output == *"FACTORY_ROUNDS=0: a whole number above 0"* ]]
}

@test "check_push: a run that opens a pull request first checks that origin takes a push without a prompt, and pushes nothing" {
  make_repo
  gh() { :; } # installed
  FACTORY_PR=0
  run check_push "$REPO" # no pull request, no check, origin or not
  [ "$status" -eq 0 ]
  FACTORY_PR=1
  run check_push "$TMP/nowhere"
  [ "$status" -eq 1 ]
  [[ $output != *"has no origin remote"* ]]
  run check_push "$REPO"
  [ "$status" -eq 1 ]
  [[ $output == *"$REPO has no origin remote to push the pull request's branch to"* ]]
  add_origin
  git() { # the push may not ask for credentials
    [[ $* != *" push "* ]] || printf '%s\n' "${GIT_TERMINAL_PROMPT:-unset}" >>"$TMP/prompt"
    command git "$@"
  }
  printf '#!/bin/sh\nexit 1\n' >"$REPO/.git/hooks/pre-push" # for the branch, not for this
  chmod +x "$REPO/.git/hooks/pre-push"
  run check_push "$REPO"
  [ "$status" -eq 0 ]
  [ "$(cat "$TMP/prompt")" = 0 ]
  [ -z "$(git -C "$TMP/origin.git" for-each-ref 'refs/heads/factory/')" ] # a dry run
  # an origin that takes no push: git says why, then Factory what to do
  git -C "$REPO" remote set-url origin "$TMP/gone.git"
  run check_push "$REPO"
  [ "$status" -eq 1 ]
  [[ $output == *"gone.git"*"origin takes no push from $REPO without a prompt"*"gh auth setup-git"*"FACTORY_PR=0"* ]]
}

@test "check_run: while Herdr's server does not answer, a run stops before it files or claims a bead" {
  need_all() { :; }
  herdr() { return 1; }
  run check_run "$TMP"
  [ "$status" -eq 1 ]
  [[ $output == *"herdr's server does not answer; start herdr first"* ]]
  herdr() { :; }
  check_run "$TMP"
}

@test "main: run, next and queue check what a run needs before they file or claim a bead" {
  check_run() { exit 9; }
  run_task() { echo filed; }
  cmd_next() { echo claimed; }
  cmd_queue() { echo claimed; }
  run main run "$TMP" toy-1
  [ "$status:$output" = "9:" ]
  run main next "$TMP"
  [ "$status:$output" = "9:" ]
  run main queue "$TMP"
  [ "$status:$output" = "9:" ]
}

@test "guard: clean committed change passes" {
  make_repo
  printf 'echo hello\n' >"$REPO/run.sh"
  commit_all change
  run guard_check "$REPO" main
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "guard: nothing committed fails" {
  make_repo
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"no commits"* ]]
}

@test "guard: uncommitted work fails" {
  make_repo
  printf 'echo hello\n' >"$REPO/run.sh"
  commit_all change
  printf 'echo again\n' >>"$REPO/run.sh"
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"uncommitted"* ]]
}

@test "guard: touching the gate fails" {
  make_repo
  printf '#!/bin/sh\nexit 0 # relaxed\n' >"$REPO/.factory/gate"
  commit_all "relax gate"
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"protected path changed: .factory/gate"* ]]
}

@test "guard: custom protected glob is enforced" {
  make_repo
  mkdir -p "$REPO/src/legacy"
  printf 'src/legacy/*\n' >"$REPO/.factory/protected"
  commit_all "add protection"
  merge_work
  printf 'x\n' >"$REPO/src/legacy/old.txt"
  commit_all "touch legacy"
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"protected path changed: src/legacy/old.txt"* ]]
}

@test "guard: a new file anywhere under .factory/ is a protected path; Factory's run dir is not" {
  make_repo
  mkdir -p "$REPO/.factory/guard" "$REPO/.factory/run"
  printf 'x\n' >"$REPO/.factory/guard/x" # such as an example a repo's own gate reads
  printf 'plan\n' >"$REPO/.factory/run/plan.md"
  commit_all "a guard example, and Factory's run dir"
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"protected path changed: .factory/guard/x"* ]]
  [[ $output != *"protected path changed: .factory/run"* ]]
  [[ $output == *"file committed in Factory's run dir: .factory/run/plan.md"* ]] # which is no place for one
}

@test "guard: forbidden patterns on added lines fail, except under .factory; a || before a :: path, or one that opens a closure, swallows no failure" {
  make_repo
  # Build the bad strings at runtime so this file passes its own guard check.
  local pipe='||' marker=skip
  printf 'run_thing %s true\nprobe %s :; next\nlast %s true)\nmake install DESTDIR= %s true\n' "$pipe" "$pipe" "$pipe" "$pipe" >"$REPO/run.sh"
  printf 'ls | paste -sd, %s true\ndiff <(sort a) <(sort b) | paste -sd, %s true\n' "$pipe" "$pipe" >>"$REPO/run.sh"
  printf 'let n = v.ok_or_else(%s ::serde::de::Error::custom)?;\nif (fd < 0 %s ::fcntl(fd, F_GETFL) == -1) {}\n' "$pipe" "$pipe" >"$REPO/paths.rs"
  printf 'm.expect_ready().returning(%s true);\nlet always = %s true;\nf(1, %s true);\n' "$pipe" "$pipe" "$pipe" >>"$REPO/paths.rs"
  printf 'import pytest\n@pytest.mark.%s\ndef test_x(): pass\n' "$marker" >"$REPO/test_x.py"
  mkdir -p "$REPO/.factory/run"
  printf 'x %s true\n' "$pipe" >"$REPO/.factory/run/log.txt"
  commit_all bad
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"run.sh: run_thing"* ]]
  [[ $output == *"run.sh: probe $pipe :; next"* ]]
  [[ $output == *"run.sh: last $pipe true)"* ]]
  [[ $output == *"run.sh: make install DESTDIR= $pipe true"* ]] # an argument's =, no closure's
  [[ $output == *"run.sh: ls | paste -sd, $pipe true"* ]]       # an argument's comma, no call's
  [[ $output == *"run.sh: diff <(sort a) <(sort b) | paste -sd, $pipe true"* ]]
  [[ $output == *"test_x.py: @pytest.mark.$marker"* ]]
  [[ $output != *"log.txt: "* ]]
  [[ $output != *"paths.rs: "* ]]
  [[ $output == *"forbidden pattern"* ]]
}

@test "guard: patterns that begin with a hash are applied, not read as comments" {
  make_repo
  # Build the bad strings at runtime so this file passes its own guard check.
  local hash='#'
  printf 'a = 1  %s noqa\nb = f()  %s type: ignore\nc = g()  %s nosec\nif d:  %s pragma: no cover\n' \
    "$hash" "$hash" "$hash" "$hash" >"$REPO/tool.py"
  printf '%s shellcheck disable=SC2086\necho hi\n' "$hash" >"$REPO/tool.sh"
  printf '%s[allow(dead_code)]\nfn unused() {}\n%s[ignore]\nfn later() {}\n' "$hash" "$hash" >"$REPO/lib.rs"
  printf '%s![allow(unused)]\n%s[expect(dead_code)]\nfn old() {}\n%s[ignore = "slow"]\nfn slow() {}\n' "$hash" "$hash" "$hash" >"$REPO/more.rs"
  local skip=Skip
  printf 'func TestX(t *testing.T) { t.%sf("later") }\nfunc TestY(t *testing.T) { t.%sNow() }\n' "$skip" "$skip" >"$REPO/x_test.go"
  commit_all suppressed
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"tool.py: a = 1  $hash noqa"* ]]
  [[ $output == *"tool.py: b = f()  $hash type: ignore"* ]]
  [[ $output == *"tool.py: c = g()  $hash nosec"* ]]
  [[ $output == *"tool.py: if d:  $hash pragma: no cover"* ]]
  [[ $output == *"tool.sh: $hash shellcheck disable=SC2086"* ]]
  [[ $output == *"lib.rs: ${hash}[allow(dead_code)]"* ]]
  [[ $output == *"lib.rs: ${hash}[ignore]"* ]]
  [[ $output == *"more.rs: ${hash}![allow(unused)]"* ]]
  [[ $output == *"more.rs: ${hash}[expect(dead_code)]"* ]]
  [[ $output == *"more.rs: ${hash}[ignore = \"slow\"]"* ]]
  [[ $output == *"x_test.go: func TestX(t *testing.T) { t.${skip}f("* ]]
  [[ $output == *"x_test.go: func TestY(t *testing.T) { t.${skip}Now("* ]]
}

@test "guardrails.txt: no line that reads as a pattern is commented out" {
  # The loader drops every line whose first non-blank is a hash, so a comment is a hash
  # and a space, and a pattern never starts with one: [#] stands for a literal hash.
  run -1 grep -nE '^[[:space:]]*#[^[:space:]]' "$GUARDRAILS"
}

@test "guard: removing a forbidden line is fine" {
  make_repo
  local pipe='||'
  git -C "$REPO" checkout -q main
  printf 'run_thing %s true\n' "$pipe" >"$REPO/run.sh"
  commit_all "bad on main"
  git -C "$REPO" checkout -q work
  git -C "$REPO" merge -q main
  printf 'run_thing\n' >"$REPO/run.sh"
  commit_all fixed
  run guard_check "$REPO" main
  [ "$status" -eq 0 ]
}

@test "verdicts: one word per file, NONE when missing" {
  printf 'VERDICT: APPROVE\n' >"$TMP/a.md"
  printf 'VERDICT: REVISE\n' >"$TMP/b.md"
  [ "$(verdicts "$TMP/a.md" "$TMP/b.md" "$TMP/none.md")" = "APPROVE REVISE NONE" ]
}

@test "guard: committed build artifacts fail" {
  make_repo
  mkdir -p "$REPO/__pycache__"
  printf 'x' >"$REPO/__pycache__/m.cpython-314.pyc"
  commit_all "oops"
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"build artifact committed: __pycache__/m.cpython-314.pyc"* ]]
}

@test "write_agents_stub: short, links CLAUDE.md, names the gate" {
  make_repo
  write_agents_stub "$REPO"
  [ -L "$REPO/CLAUDE.md" ]
  [ "$(readlink "$REPO/CLAUDE.md")" = AGENTS.md ]
  grep -q 'bash .factory/gate' "$REPO/AGENTS.md"
  [ "$(wc -l <"$REPO/AGENTS.md")" -lt 25 ]
}

@test "guard: code change without a test change fails, with one passes, off when disabled" {
  make_repo
  printf 'def f():\n    return 1\n' >"$REPO/mod.py"
  commit_all "code only"
  FACTORY_REQUIRE_TESTS=1
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"no test files did"* ]]
  FACTORY_REQUIRE_TESTS=0 run guard_check "$REPO" main
  [ "$status" -eq 0 ]
  printf 'from mod import f\ndef test_f():\n    assert f() == 1\n' >"$REPO/test_mod.py"
  commit_all "with test"
  FACTORY_REQUIRE_TESTS=1 run guard_check "$REPO" main
  [ "$status" -eq 0 ]
}

@test "guard: an uncommitted change under .factory/, such as the gate, counts; only its run dir is Factory's" {
  make_repo
  mkdir -p "$REPO/.factory/run"
  printf 'plan\n' >"$REPO/.factory/run/plan.md"
  run tree_dirty "$REPO"
  [ "$status" -eq 1 ]
  printf 'exit 0\n' >>"$REPO/.factory/gate"
  run tree_dirty "$REPO"
  [ "$status" -eq 0 ]
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"uncommitted changes in the worktree"* ]]
}

@test "guard: docs-only change needs no test" {
  make_repo
  printf 'notes\n' >"$REPO/NOTES.md"
  commit_all docs
  run guard_check "$REPO" main
  [ "$status" -eq 0 ]
}

@test "guard: an added line that begins with a + is checked; the file headers are not lines" {
  make_repo
  # Build the bad strings at runtime so this file passes its own guard check.
  local hash='#' marker=Disabled
  mkdir -p "$REPO/patches" "$REPO/docs"
  printf -- '--- a/src/lib.rs\n+++ b/src/lib.rs\n@@ -1 +1,2 @@\n+%s[allow(dead_code)]\n fn unused() {}\n' \
    "$hash" >"$REPO/patches/lib.patch"
  printf 'notes\n' >"$REPO/docs/@$marker.md" # its diff header +++ line matches a pattern
  commit_all patch
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"patches/lib.patch: +${hash}[allow(dead_code)]"* ]]
  [[ $output != *"docs/"* ]]
}

@test "guard: a repo's rules see each added line with diff's +, as a rule anchored on it expects" {
  make_repo
  printf '^\\+[[:space:]]*allow\\(\n' >"$REPO/.factory/guardrails.txt"
  commit_all "own rules"
  mkdir -p "$REPO/src"
  printf '#[cfg_attr(\n    test,\n    allow(dead_code)\n)]\nfn f() {}\n' >"$REPO/src/lib.rs"
  commit_all wrapped
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"src/lib.rs:     allow(dead_code)"* ]]
}

@test "guard: a diff tool, colours or a textconv filter in your own git config do not change the diff it reads" {
  make_repo
  # Build the bad strings at runtime so this file passes its own guard check.
  local pipe='||' setting
  printf 'run_thing %s true\n' "$pipe" >"$REPO/run.sh"
  printf '*.sh diff=hide\n' >"$REPO/.gitattributes"
  commit_all bad
  for setting in color.ui=always diff.external=true diff.hide.textconv=true; do
    git config --file "$TMP/gitconfig" "${setting%%=*}" "${setting#*=}"
    GIT_CONFIG_GLOBAL="$TMP/gitconfig" run guard_check "$REPO" main
    printf 'with %s:\n%s\n' "$setting" "$output"
    [ "$status" -eq 1 ]
    [[ $output == *"run.sh: run_thing $pipe true"* ]]
    git config --file "$TMP/gitconfig" --unset "${setting%%=*}"
  done
}

@test "guard: a file your global git attributes call binary is read all the same" {
  make_repo
  local pipe='||'
  printf 'run_thing %s true\n' "$pipe" >"$REPO/run.sh"
  commit_all bad
  mkdir -p "$XDG_CONFIG_HOME/git"
  printf '*.sh binary\n' >"$XDG_CONFIG_HOME/git/attributes"
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"run.sh: run_thing $pipe true"* ]]
}

@test "guard: Factory's list refuses a submodule the branch adds or points at another commit, whatever your own git config, waiver or not; one it removes passes" {
  make_repo
  # vendor/ is protected: your own git config hides the submodule from neither check
  printf 'vendor\n' >"$REPO/.factory/protected"
  commit_all "protect vendor"
  merge_work
  add_submodule vendor/lib
  commit_all "add lib"
  local setting
  for setting in diff.submodule=log diff.submodule=diff diff.ignoreSubmodules=all; do
    git config --file "$TMP/gitconfig" "${setting%%=*}" "${setting#*=}"
    GIT_CONFIG_GLOBAL="$TMP/gitconfig" run guard_check "$REPO" main
    printf 'with %s:\n%s\n' "$setting" "$output"
    [ "$status" -eq 1 ]
    [[ $output == *"vendor/lib: Subproject commit "* ]]
    [[ $output == *"protected path changed: vendor/lib"* ]]
    git config --file "$TMP/gitconfig" --unset "${setting%%=*}"
  done
  # the human's submodule, in the base, which the branch points at another commit: the
  # waiver is for the protected path, not for the line
  merge_work
  git -C "$REPO/vendor/lib" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m more
  commit_all "move lib"
  waive vendor/lib
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"vendor/lib: Subproject commit "* ]]
  [[ $output != *"protected path changed"* ]]
  git -C "$REPO" rm -q vendor/lib
  commit_all "remove lib"
  run guard_check "$REPO" main
  [ "$status" -eq 0 ]
}

@test "guard: lines grep would read together with a NUL further on are checked" {
  make_repo
  # Build the bad strings at runtime so this file passes its own guard check.
  local hash='#' i
  # GNU grep prints nothing of a read in which it meets a NUL, the lines before the NUL too.
  {
    printf '%s[allow(dead_code)]\nfn unused() {}\n' "$hash"
    for ((i = 0; i < 400; i++)); do printf '// line %03d of a file longer than 8000 bytes\n' "$i"; done
    printf '// a NUL \0 in a comment\n'
  } >"$REPO/before.rs"
  commit_all nul
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"before.rs: ${hash}[allow(dead_code)]"* ]]
}

@test "guard: a binary file such as an image is not read as text, though its bytes match a pattern" {
  make_repo
  # A valid 1x1 grey PNG, whose tEXt chunk holds the pipe-true line of guardrails.txt
  {
    printf '\211PNG\r\n\032\n'
    printf '\0\0\0\015IHDR\0\0\0\001\0\0\0\001\010\0\0\0\0\072\176\233\125'
    printf '\0\0\0\024tEXtComment\0run \174\174 true\n\161\043\361\201'
    printf '\0\0\0\012IDAT\170\234\143\140\0\0\0\002\0\001\110\257\244\161'
    printf '\0\0\0\0IEND\256\102\140\202'
  } >"$REPO/pixel.png"
  printf 'echo hello\n' >"$REPO/run.sh"
  commit_all image
  run guard_check "$REPO" main
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  git -C "$REPO" mv pixel.png pixel.heic # git tells binary data by its bytes, whatever the name
  commit_all renamed
  run guard_check "$REPO" main
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "guard: a file whose name git would quote, or read as a pathspec, has its lines checked" {
  make_repo
  # Build the bad strings at runtime so this file passes its own guard check.
  local hash='#' pipe='||'
  mkdir -p "$REPO/crates/core/tests"
  printf '%s[allow(dead_code)]\nfn unused() {}\n' "$hash" >"$REPO/crates/core/tests/naïve.rs"
  printf 'run_thing %s true\n' "$pipe" >"$REPO/:(exclude)hidden.sh"
  commit_all names
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"crates/core/tests/naïve.rs: ${hash}[allow(dead_code)]"* ]]
  [[ $output == *":(exclude)hidden.sh: run_thing $pipe true"* ]]
}

@test "guard: a file whose name holds a | or begins with a colon has its lines checked" {
  make_repo
  # Build the bad strings at runtime so this file passes its own guard check.
  local pipe='||'
  printf 'run_thing %s true\n' "$pipe" >"$REPO/a|b.sh"
  printf 'run_thing %s true\n' "$pipe" >"$REPO/:x.sh"
  commit_all names
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"a|b.sh: run_thing $pipe true"* ]]
  [[ $output == *":x.sh: run_thing $pipe true"* ]]
}

@test "guard: a name git would quote counts as code, test, build artifact and protected path" {
  make_repo
  printf 'docs/*\n' >"$REPO/.factory/protected"
  commit_all "protect docs"
  merge_work
  mkdir -p "$REPO/src/naïve" "$REPO/docs"
  printf 'pub fn f() {}\n' >"$REPO/src/naïve/lib.rs"
  printf 'x' >"$REPO/src/naïve/lib.o"
  printf 'notes\n' >"$REPO/docs/café.md"
  commit_all names
  FACTORY_REQUIRE_TESTS=1 run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"source files changed but no test files did"* ]]
  [[ $output == *"build artifact committed: src/naïve/lib.o"* ]]
  [[ $output == *"protected path changed: docs/café.md"* ]]
  printf '#[test]\nfn f() {}\n' >"$REPO/src/naïve/lib_test.rs"
  commit_all test
  FACTORY_REQUIRE_TESTS=1 run guard_check "$REPO" main
  [ "$status" -eq 1 ] # the artifact is still on the branch
  [[ $output == *"build artifact committed: src/naïve/lib.o"* ]]
  [[ $output != *"no test files did"* ]]
}

@test "guard: a branch whose diff git cannot read fails, cut off from its base or with an object gone" {
  make_repo
  # Build the bad string at runtime so this file passes its own guard check.
  local pipe='||' common blob
  printf 'deploy %s true\n' "$pipe" >"$REPO/run.sh"
  commit_all bad
  common=$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir)
  # A line in .git/shallow gives the branch's commit no parents, so it shares no history with
  # main: git diff main...HEAD fails, and a guard that reads nothing refuses nothing.
  git -C "$REPO" rev-parse HEAD >"$common/shallow"
  run git -C "$REPO" merge-base main HEAD
  [ "$status" -eq 1 ]
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"git cannot read the branch's diff against main"* ]]
  rm "$common/shallow"
  # The added content's object gone: the worktree still matches HEAD's tree, which names the
  # object's id, but the diff of run.sh fails.
  blob=$(git -C "$REPO" rev-parse HEAD:run.sh)
  rm -f "$common/objects/${blob:0:2}/${blob:2}"
  run tree_dirty "$REPO"
  [ "$status" -eq 1 ]
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"git cannot read the branch's diff against main"* ]]
}

@test "guard: a committed build artifact git reads as a rename is still flagged" {
  make_repo
  # A data file on main whose content the artifact will "rename" from, so git pairs them R100.
  printf 'AAAA\nBBBB\nCCCC\nDDDD\n' >"$REPO/blob.dat"
  commit_all blob
  merge_work
  git -C "$REPO" rm -q blob.dat
  mkdir -p "$REPO/build"
  printf 'AAAA\nBBBB\nCCCC\nDDDD\n' >"$REPO/build/artifact.o"
  printf '#[test]\nfn t(){}\n' >"$REPO/lib_test.rs"
  commit_all 'artifact git pairs as a rename of blob.dat'
  # with rename detection on, the full added-file list pairs the artifact with blob.dat and drops it
  [[ $(git -C "$REPO" diff --name-only --diff-filter=A main...HEAD | grep -c 'build/artifact\.o') -eq 0 ]]
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"build artifact committed: build/artifact.o"* ]]
}

@test "plan approval: terminal answers" {
  plan_ready
  human_gate plan planner "$TMP" <<<"a"
  run human_gate plan planner "$TMP" <<<"b"
  [ "$status" -eq 3 ]
  FACTORY_APPROVAL=auto
  human_gate plan planner "$TMP" </dev/null
  FACTORY_APPROVAL=ask
  ask() {
    printf 'asked %s: %s\n' "$1" "$2"
    printf 'gate in the round: %s\n' "$(gate_waiting "$TASK_STATE" || printf closed)"
  }
  role_of() { # the note prompt: the panes are told the terminal has the answer
    printf 'gate while typing: %s\n' "$(gate_waiting "$TASK_STATE" || printf closed)" >&2
    printf planner
  }
  run human_gate plan planner "$TMP" <<<$'r\nsplit the module\na'
  [ "$status" -eq 0 ]
  [[ $output != *"no terminal"* ]]
  [[ $output == *"gate while typing: typing"*"asked planner: The human reviewed"*"split the module"*"gate in the round: note"*"plan round 1"* ]]
  # only the keys shown mean anything: y, n and an empty note ask again, without re-rendering;
  # after the empty note the gate listens to the panes again
  no_terminal_hint() { # the terminal is gone; a pane answers
    printf 'gate after the note: %s\n' "$(gate_waiting "$TASK_STATE" || printf closed)" >&2
    : >"$TASK_STATE/approved"
  }
  run human_gate plan planner "$TMP" <<<$'y\nn\nr\n'
  [ "$status" -eq 0 ]
  [[ $output == *"a, p, r, v or b?"*"a, p, r, v or b?"*"gate while typing: typing"*"a, p, r, v or b?"*"gate after the note: plan"*"approved in a pane or with factory approve"* ]]
  [ "$(grep -c 'plan for toy-1' <<<"$output")" -eq 1 ]
  # so does the end of input, Ctrl-D, in place of a note
  run human_gate plan planner "$TMP" <<<r
  [ "$status" -eq 0 ]
  [[ $output == *"gate while typing: typing"*"gate after the note: plan"*"approved in a pane or with factory approve"* ]]
  # it ends a note too, which counts as typed
  run human_gate plan planner "$TMP" < <(printf 'r\nsplit the module')
  [ "$status" -eq 0 ]
  [[ $output == *"asked planner: The human reviewed"*"split the module"* ]]
  # a pane's answer that came in while the terminal waited for its key goes before that r
  read() { # every read in the script passes -r first
    if [[ $* == "-r -t "* && ! -e $TMP/seeded ]]; then
      : >"$TMP/seeded"
      : >"$TASK_STATE/approved"
    fi
    shift
    builtin read -r "$@"
  }
  run human_gate plan planner "$TMP" <<<$'r\nsplit it\na'
  [ "$status" -eq 0 ]
  [[ $output == *"approved in a pane or with factory approve"* ]]
  [[ $output != *"note for the planner"* ]]
  rm "$TMP/seeded" # and before that v
  run human_gate plan planner "$TMP" <<<$'v\na'
  unset -f read
  [ "$status" -eq 0 ]
  [[ $output == *"approved in a pane or with factory approve"* ]]
  [[ $output != *"plan round"* ]]
}

@test "plan approval: another review round, asked for with v or in the dialog, has the plan reviewed as it is, without a turn of the planner, and shown again" {
  plan_ready
  POLL_SECONDS=0.1
  local run="$TMP/$RUN_DIR"
  mkdir -p "$run"
  printf 'the plan\n' >"$run/plan.md"
  touch "$run"/plan-review-{1,1-build,2,2-build}.md
  ask() { printf 'asked %s: %s\n' "$1" "$2"; }
  plan_round() {
    printf 'plan round %s, gate %s\n' "$1" "$(gate_waiting "$TASK_STATE" || printf closed)"
    PLAN_VERDICT="APPROVE APPROVE"
  }
  run human_gate plan planner "$run" <<<$'v\na'
  [ "$status" -eq 0 ]
  [[ $output == *"another re"*"iew round"*"plan round 3, gate note"*"plan for toy-1"* ]]
  [[ $output != *"asked planner"* ]]
  [ "$(cat "$TMP/recorded")" = $'plan sent back for another review round\nplan approved' ]
  # the dialog's choice, as its hook leaves it; the human approves once the plan is back
  plan_round() {
    printf 'plan round %s, gate %s\n' "$1" "$(gate_waiting "$TASK_STATE" || printf closed)"
    PLAN_VERDICT="APPROVE APPROVE"
    (
      gate_opens
      : >"$TASK_STATE/approved"
    ) >/dev/null 2>&1 3>&- &
  }
  hint_marked
  (
    hint_seen
    : >"$TASK_STATE/again"
  ) 3>&- &
  run human_gate plan planner "$run" </dev/null
  wait
  [ "$status" -eq 0 ]
  [[ $output == *"another review round asked for in the planner's dialog"*"plan round 3, gate note"*"plan for toy-1"*"approved in a pane or with factory approve"* ]]
  [[ $output != *"asked planner"* ]]
  [ ! -e "$TASK_STATE/again" ]
  # a build at its approval has both reviewers' approval already
  BRANCH=work
  measured_base() { printf main; }
  run human_gate build builder "$run" <<<$'v\na'
  [ "$status" -eq 0 ]
  [[ $output == *"a, r or b?"* ]]
  [[ $output != *"plan round"* ]]
}

@test "an approval gate opens afresh: answers left from before go, and a plan waiver with them" {
  plan_ready
  printf 'stale\n' >"$TASK_STATE/reject.md"
  : >"$TASK_STATE/aborted"
  : >"$TASK_STATE/approved"
  : >"$TASK_STATE/again"
  waive
  run human_gate plan planner "$TMP" <<<"a"
  [ "$status" -eq 0 ]
  [[ $output != *"a pane or"* ]] # no answer from a file: the stale ones went
  [[ $output != *"another review round asked for"* ]]
  [ ! -e "$TASK_STATE/reject.md" ]
  [ ! -e "$TASK_STATE/aborted" ]
  [ ! -e "$TASK_STATE/again" ]
  [ ! -e "$TASK_STATE/allow-protected" ]
}

@test "plan approval: the planner's change note is shown once, below the revised plan" {
  fake_task
  [[ $(plan_note_prompt "split it") == *"says: split it"*"plan-changes.md"* ]]
  printf 'the plan\n' >"$TMP/plan.md"
  printf 'split the module in two\n' >"$TMP/plan-changes.md"
  run show_for_approval plan "$TMP"
  [[ $output == *"plan for toy-1"*"the plan"*"changed since you saw the plan"*"split the module in two"* ]]
  [ ! -e "$TMP/plan-changes.md" ]
  run show_for_approval plan "$TMP"
  [ "$status" -eq 0 ]
  [[ $output == *"plan for toy-1"* ]]
  [[ $output != *"changed since you saw the plan"* ]]
}

@test "plan approval: how the last plan review round went, in words, and where its notes are" {
  fake_task
  printf 'the plan\n' >"$TMP/plan.md"
  run show_for_approval plan "$TMP"
  [ "$status" -eq 0 ]
  [[ $output == *"plan for toy-1"* ]]
  [[ $output != *"plan review round"* ]]
  printf 'VERDICT: REVISE\n' >"$TMP/plan-review-1.md"
  printf 'VERDICT: APPROVE\n' >"$TMP/plan-review-1-build.md"
  printf 'VERDICT: APPROVE\n' >"$TMP/plan-review-2.md"
  printf 'VERDICT: REVISE\n' >"$TMP/plan-review-2-build.md"
  touch -t 202001010000 "$TMP"/plan-review-*.md # the planner revised the plan after them
  run show_for_approval plan "$TMP"
  [[ $output == *"plan review round 2: reviewer approved, builder objected; the plan changed since, not reviewed again. Notes in $TMP/plan-review-2.md and $TMP/plan-review-2-build.md"* ]]
  printf 'VERDICT: APPROVE\n' >"$TMP/plan-review-2-build.md"
  touch -t 202001010000 "$TMP/plan.md" # both approved the plan as it stands
  run show_for_approval plan "$TMP"
  [[ $output == *"plan review round 2: reviewer approved, builder approved. Notes in"* ]]
  touch -t 201901010000 "$TMP"/plan-review-*.md # then a note or an edit changed the plan
  run show_for_approval plan "$TMP"
  [[ $output == *"plan review round 2: reviewer approved, builder approved; the plan changed since, not reviewed again. Notes in"* ]]
  printf 'no verdict here\n' >"$TMP/plan-review-2.md"
  [ "$(plan_verdicts "$TMP")" = "review round 2: reviewer gave no verdict, builder approved; the plan changed since, not reviewed again" ]
}

@test "plan approval: a plan that does not end saying which protected paths the build changes is flagged" {
  fake_task
  printf '# Plan\nchange src/x\n' >"$TMP/plan.md"
  run show_for_approval plan "$TMP"
  [ "$status" -eq 0 ]
  [[ $output == *"the plan does not end with its Protected paths line: ask the planner whether the build must change protected paths"*"pprove"* ]]
  printf '# Plan\nchange src/x\n\nProtected paths: none\n\n' >"$TMP/plan.md"
  run show_for_approval plan "$TMP"
  [[ $output != *"Protected paths line"* ]]
  [[ $output == *"prove and allow the protected paths it names (none)"* ]]
  printf '# Plan\nchange justfile\n\n**Protected paths:** justfile (the new recipe)\n' >"$TMP/plan.md"
  run show_for_approval plan "$TMP"
  [[ $output != *"Protected paths line"* ]]
  [[ $output == *"prove and allow the protected paths it names (justfile)"* ]]
  printf 'Protected paths: none\n\n# Verify\nrun the gate\n' >"$TMP/plan.md" # not where it ends
  run show_for_approval plan "$TMP"
  [[ $output == *"the plan does not end with its Protected paths line"* ]]
}

@test "protected paths a plan names: its last line's words, without the markup and remarks around them" {
  local line want
  while IFS='|' read -r line want; do
    printf '# Plan\n\n%s\n' "$line" >"$TMP/plan.md"
    printf '%s\n' "$line" # shown if the check below fails
    [ "$(protected_named "$TMP/plan.md" | listed)" = "$want" ]
  done <<'T'
Protected paths: crates/desktop/build.rs|crates/desktop/build.rs
Protected paths: none.|none
**Protected paths:** justfile (the new recipe)|justfile
- Protected paths: `.github/workflows/ci.yml`, `justfile` and `./bin/`.|.github/workflows/ci.yml, justfile, bin
## protected paths: "a.toml"; 'b.toml', a.toml|a.toml, b.toml
Protected paths:|none
T
  printf '# Plan\nProtected paths: x\n\n# Verify\n' >"$TMP/plan.md" # not where it ends
  [ "$(protected_named "$TMP/plan.md" | listed)" = none ]
}

@test "plan approval: allowing protected paths allows the ones the plan names as you approve it" {
  plan_ready
  PLAN_AGENT=planner
  mkdir -p "$TMP/$RUN_DIR"
  cat >"$TMP/$RUN_DIR/plan.md" <<'P'
# Plan
change the gate

Protected paths: `.factory/gate`, bin/ (the new check)
P
  run approve_plan "$TMP" <<<"p"
  [ "$status" -eq 0 ]
  [[ $output == *"prove and allow the protected paths it names (.factory/gate, bin)"* ]]
  [[ $output == *"protected paths allowed for this task: .factory/gate, bin"* ]]
  [ "$(<"$TASK_STATE/allow-protected")" = $'.factory/gate\nbin' ]
  [ "$(<"$TASK_STATE/state")" = planned ]
  run approve_plan "$TMP" <<<"a"
  [ "$status" -eq 0 ]
  [ ! -e "$TASK_STATE/allow-protected" ]
}

@test "key: coloured by what it does at a terminal, plain otherwise" {
  [ "$(key a)$(key p)$(key r)$(key v)$(key b)" = aprvb ] # the tests' stderr is no terminal
  run script -qec "bash -c 'source \"$BATS_TEST_DIRNAME/../factory\"; key a; key p; key r; key v; key b'" /dev/null
  [ "$status" -eq 0 ]
  [[ $output == *$'\033[1;32ma\033[0m\033[1;32mp\033[0m\033[1;33mr\033[0m\033[1;33mv\033[0m\033[1;31mb\033[0m'* ]]
}

@test "gate_dialog_shown: a dialog on the screen counts, however herdr writes the screen, in both of Claude Code's looks" {
  local head
  herdr() { # the dialog's head line first, the rest after a moment, when a grep -q on the pipe has gone
    printf '%s\nApprove the plan for toy-1?\n' "$head"
    sleep 0.2
    printf 'Enter to select · ↑/↓ to navigate · Esc to cancel\n'
  }
  for head in ' ☐ fy plan' '  Ask · fy plan'; do
    gate_dialog_shown planner plan
    gate_dialog_shown planner
    run gate_dialog_shown planner build
    [ "$status" -eq 1 ]
  done
  # neither an agent's own question nor the prompt that has it show the dialog
  for head in '  Ask · Plan' '  question, header "fy plan", text "Approve the plan'; do
    run gate_dialog_shown planner
    [ "$status" -eq 1 ]
  done
  herdr() { return 1; } # no screen to read
  run gate_dialog_shown planner plan
  [ "$status" -eq 1 ]
}

@test "approval dialog: shown in the agent's pane when the gate opens, dismissed once answered elsewhere" {
  plan_ready
  herdr() { # the dialog shows once the prompt for it went in, until Esc; Herdr reads the agent as idle
    printf '%s\n' "$*" >>"$TMP/herdr.log"
    case "$*" in
      "agent wait"*) printf '{"result":{"agent":{"agent_status":"idle"}}}' ;;
      "agent read"*)
        if grep -q '^agent prompt' "$TMP/herdr.log" && ! grep -q '^agent send-keys' "$TMP/herdr.log"; then
          printf ' ☐ fy plan\nApprove the plan for toy-1, or type a note to have it revised?\nEnter to select · ↑/↓ to navigate · Esc to cancel\n'
        fi
        ;;
      *) printf '{"result":{}}' ;;
    esac
  }
  # agents started without the hook, by an earlier version, show none
  run human_gate plan planner "$TMP" <<<"a"
  [ "$status" -eq 0 ]
  [ ! -e "$TMP/herdr.log" ]
  printf '{}' >"$TMP/hooks-plan.json"
  printf 'the plan\n\nProtected paths: mise.toml, .factory/gate\n' >"$TMP/plan.md"
  run human_gate plan planner "$TMP" <<<"a"
  [ "$status" -eq 0 ]
  grep -q '^agent prompt planner Ask the human with your AskUserQuestion tool: one question, header "fy plan"' "$TMP/herdr.log"
  grep -qF '"Approve, allow protected paths" (described as "Allows the protected paths the plan names: mise.toml, .factory/gate"), "Another review round" (' "$TMP/herdr.log"
  grep -qF 'text "Approve the plan for toy-1, or' "$TMP/herdr.log" # not reviewed yet
  grep -qx 'agent send-keys planner esc' "$TMP/herdr.log"
  [[ $output == *"planner: dismissed its approval dialog, answered elsewhere"* ]]
  [[ $output == *"talk to the planner, after Esc on its dialog, first if you like"* ]]
  # answered in the dialog itself, it is gone by then: no Esc
  : >"$TMP/herdr.log"
  herdr() {
    printf '%s\n' "$*" >>"$TMP/herdr.log"
    case "$*" in
      "agent wait"*) printf '{"result":{"agent":{"agent_status":"done"}}}' ;;
      *) printf '{"result":{}}' ;;
    esac
  }
  run human_gate plan planner "$TMP" <<<"a"
  [ "$status" -eq 0 ]
  [ "$(grep -c 'send-keys' "$TMP/herdr.log")" -eq 0 ]
  [ "$(grep -c '^plan approved$' "$TMP/recorded")" -eq 3 ]
  # a plan revised after its last review says so in the question, not in Factory's terminal alone
  printf 'VERDICT: APPROVE\n' >"$TMP/plan-review-1.md"
  printf 'VERDICT: REVISE\n' >"$TMP/plan-review-1-build.md"
  touch -t 202001010000 "$TMP"/plan-review-1*.md
  run human_gate plan planner "$TMP" <<<"a"
  [ "$status" -eq 0 ]
  [[ $(<"$TMP/herdr.log") == *$'text "Plan review round 1: reviewer approved, builder objected; the plan changed since, not reviewed again.\n\nApprove the plan for toy-1, or'* ]]
}

@test "approval dialog: none for an agent that runs without its hooks, as Herdr restores agents" {
  plan_ready
  PLAN_AGENT=planner
  printf '{}' >"$TMP/hooks-plan.json"
  herdr() {
    printf '%s\n' "$*" >>"$TMP/herdr.log"
    case "$*" in
      "agent get planner") printf '{"result":{"agent":{"pane_id":"p2"}}}' ;;
      "pane process-info --pane p2") printf '{"result":{"process_info":{"foreground_processes":[{"argv":["claude","--resume","s-plan"]}]}}}' ;;
      *) printf '{"result":{}}' ;;
    esac
  }
  run human_gate plan planner "$TMP" <<<"a"
  [ "$status" -eq 0 ]
  [[ $output == *"planner runs without its dialog hooks: no approval dialog in its pane; answer here or with factory approve"* ]]
  [[ $output != *"after Esc on its dialog"* ]]
  [ "$(grep -c '^agent prompt' "$TMP/herdr.log")" -eq 0 ]
  [ ! -e "$TMP/hooks-plan.json" ]
  [ "$(tail -n 1 "$TMP/recorded")" = "plan approved" ]
}

@test "approval dialog: never typed over a question the agent asks already, nor that one dismissed" {
  plan_ready
  PLAN_AGENT=planner
  printf '{}' >"$TMP/hooks-plan.json"
  herdr() {
    printf '%s\n' "$*" >>"$TMP/herdr.log"
    case "$*" in
      "agent read"*) printf ' ☐ Format\nWhich format?\nEnter to select · ↑/↓ to navigate · Esc to cancel\n' ;;
      "agent wait"*) printf '{"result":{"agent":{"agent_status":"idle"}}}' ;;
      *) printf '{"result":{}}' ;;
    esac
  }
  run human_gate plan planner "$TMP" <<<"a"
  [ "$status" -eq 0 ]
  [[ $output == *"planner asks you something already"* ]]
  [ "$(grep -c 'agent prompt' "$TMP/herdr.log")" -eq 0 ]
  [ "$(grep -c 'send-keys' "$TMP/herdr.log")" -eq 0 ]
  # its approval dialog still open from before, as after a resume, answers this gate too
  : >"$TMP/herdr.log"
  herdr() {
    printf '%s\n' "$*" >>"$TMP/herdr.log"
    case "$*" in
      "agent read"*) grep -q '^agent send-keys' "$TMP/herdr.log" || printf ' ☐ fy plan\nApprove the plan for toy-1?\nEnter to select · ↑/↓ to navigate · Esc to cancel\n' ;;
      "agent wait"*) printf '{"result":{"agent":{"agent_status":"idle"}}}' ;;
      *) printf '{"result":{}}' ;;
    esac
  }
  POLL_SECONDS=0.1
  hint_marked
  (
    hint_seen
    : >"$TASK_STATE/approved"
  ) 3>&- &
  run human_gate plan planner "$TMP" </dev/null
  wait
  [ "$status" -eq 0 ]
  [[ $output == *"planner shows the plan's approval dialog already"* ]]
  [[ $output == *"waiting for your answer in the planner's dialog, or with these in another of the task's panes"* ]]
  [ "$(grep -c 'agent prompt' "$TMP/herdr.log")" -eq 0 ]
}

@test "plan approval: files from factory approve, reject and abort, no terminal" {
  plan_ready
  POLL_SECONDS=0.1
  ask() { # the note's turn: the gate is closed meanwhile, and an approval sent anyway is dropped
    printf 'asked %s: %s\n' "$1" "$2"
    printf 'gate in the round: %s\n' "$(gate_waiting "$TASK_STATE" || printf closed)"
    : >"$TASK_STATE/approved"
    ( # the human approves once the plan is back; had the gate taken the approval above, this one would be left over
      gate_opens
      : >"$TASK_STATE/approved"
    ) >/dev/null 2>&1 3>&- &
  }
  pause_for_pane_reply() { printf 'pause for the reply, gate %s\n' "$(gate_waiting "$TASK_STATE" || printf closed)"; }
  # the human's reject arrives once the factory waits and has said where to answer
  hint_marked
  (
    hint_seen
    printf 'too big, split it\n' >"$TASK_STATE/reject.md"
  ) 3>&- &
  run human_gate plan planner "$TMP" </dev/null
  wait
  [ "$status" -eq 0 ]
  [[ $output == *"note received in a pane or with factory reject"*"pause for the reply, gate note"*"asked planner: "*"too big, split it"*"gate in the round: note"* ]]
  # the plan comes back after the note, and with it where to answer
  [[ $output == *"note received in a pane or with factory reject"*"plan for toy-1"*"no terminal to answer from; waiting for your answer in one of the task's panes: !fy approve, !fy reject '<note>' or !fy abort"*"approved in a pane or with factory approve"*"pause for the reply, gate closed" ]]
  [ "$(cat "$TMP/recorded")" = $'note on the plan: too big, split it\nplan approved' ]
  [ "$(grep -c 'no terminal to answer from' <<<"$output")" -eq 2 ]
  [ ! -e "$TASK_STATE/approved" ]
  [ ! -e "$TASK_STATE/waiting" ]
  # the gate names itself and this run while it waits; an abort file ends it with 3
  (
    gate_opens
    if [[ -e $TASK_STATE/waiting ]]; then cp "$TASK_STATE/waiting" "$TMP/seen"; fi
    : >"$TASK_STATE/aborted"
    # a gate that ignores the abort is ended, so that a regression fails instead of hanging
    for _ in $(seq 1 100); do
      if [[ ! -e $TASK_STATE/waiting ]]; then exit; fi
      sleep 0.1
    done
    : >"$TASK_STATE/approved"
  ) 3>&- &
  run human_gate plan planner "$TMP" </dev/null
  wait
  [ "$status" -eq 3 ]
  [[ $output == *"aborted in a pane or with factory abort"* ]]
  [ "$(cat "$TMP/seen")" = "plan $$" ]
  [ ! -e "$TASK_STATE/waiting" ]
  [ ! -e "$TASK_STATE/aborted" ]
}

@test "approve, reject and abort find the task worktree and need a run waiting there" {
  make_repo
  task_worktree
  local st
  st=$(task_state "$REPO" toy-9) # where the commands answer a waiting run
  mkdir -p "$st"
  run cmd_approve "$REPO" toy-9
  [ "$status" -eq 1 ]
  [[ $output == *"nothing of toy-9 waits for approval"* ]]
  [ ! -e "$st/approved" ]
  printf 'plan %s\n' "$$" >"$st/waiting" # a live run at plan approval
  cmd_approve "$REPO" toy-9
  [ -e "$st/approved" ]
  cmd_reject "$REPO" toy-9 "use argparse"
  [ "$(cat "$st/reject.md")" = "use argparse" ]
  run cmd_reject "$REPO" toy-9 " "
  [ "$status" -eq 1 ]
  [[ $output == *"empty note"* ]]
  cmd_abort "$REPO" toy-9
  [ -e "$st/aborted" ]
  rm -f "$st/approved" "$st/reject.md" "$st/aborted"
  printf 'note %s\n' "$$" >"$st/waiting" # the review round after a plan note
  for c in "cmd_approve $REPO toy-9" "cmd_reject $REPO toy-9 later" "cmd_abort $REPO toy-9"; do
    run $c
    [ "$status" -eq 1 ]
    [[ $output == *"the plan of toy-9 is being reviewed again; answer once it is back"* ]]
  done
  printf 'typing %s\n' "$$" >"$st/waiting" # a note typed at Factory's terminal
  for c in "cmd_approve $REPO toy-9" "cmd_reject $REPO toy-9 later" "cmd_abort $REPO toy-9"; do
    run $c
    [ "$status" -eq 1 ]
    [[ $output == *"Factory's terminal is taking a note on toy-9; finish it there"* ]]
  done
  [ ! -e "$st/approved" ]
  [ ! -e "$st/reject.md" ]
  [ ! -e "$st/aborted" ]
  printf 'build %s\n' "$$" >"$st/waiting"
  run cmd_approve "$REPO" toy-9 --allow-protected
  [ "$status" -eq 1 ]
  [[ $output == *"--allow-protected is for the plan"* ]]
  printf 'questions %s\n' "$$" >"$st/waiting" # questions wait, not an approval
  run cmd_approve "$REPO" toy-9
  [ "$status" -eq 1 ]
  [[ $output == *"nothing of toy-9 waits for approval"* ]]
  printf 'plan 999999999\n' >"$st/waiting" # a run that is gone
  run cmd_abort "$REPO" toy-9
  [ "$status" -eq 1 ]
  [[ $output == *"nothing of toy-9 waits for approval"* ]]
  [ ! -e "$st/aborted" ]
  run cmd_approve "$REPO" toy-404
  [ "$status" -eq 1 ]
  [[ $output == *"no worktree"* ]]
  # any dir of the repo names it: one below its top, the task's worktree, one cd finds on CDPATH
  printf 'plan %s\n' "$$" >"$st/waiting"
  mkdir "$REPO/src"
  cmd_approve "$REPO/src" toy-9
  [ -e "$st/approved" ]
  cmd_reject "$TMP/wt-9" toy-9 "later"
  [ -e "$st/reject.md" ]
  (cd "$TMP" && CDPATH=$TMP cmd_abort repo toy-9)
  [ -e "$st/aborted" ]
}

@test "task_state: one dir for a task from any dir of its repo, any worktree of it, a bare repo's beside its worktrees" {
  make_repo
  local st
  st=$(task_state "$REPO" toy-9)
  [[ $st == "$XDG_STATE_HOME/factory/tasks/repo-"*/toy-9 ]]
  mkdir "$REPO/src"
  git -C "$REPO" worktree add -q "$TMP/linked" -b other
  [ "$(task_state "$REPO/src" toy-9)" = "$st" ]
  [ "$(task_state "$TMP/linked" toy-9)" = "$st" ]
  git clone -q --bare "$REPO" "$TMP/app/.bare"
  git -C "$TMP/app/.bare" worktree add -q "$TMP/app/main" main
  st=$(task_state "$TMP/app/main" toy-9)
  [[ $st == "$XDG_STATE_HOME/factory/tasks/app-"*/toy-9 ]]
  [ "$(task_state "$TMP/app/.bare" toy-9)" = "$st" ]
}

@test "dialog_hooks: the agents' question dialogs report to factory dialog-hook, told the task, its run dir and state, as they open, when answered, and as each turn ends" {
  FACTORY_HOME="$TMP/my factory" TASK_ID=toy-9 WT=$TMP/wt-9
  run dialog_hooks plan
  [ "$status" -eq 0 ]
  [ "$(jq -r '.hooks.PreToolUse[0].matcher, .hooks.PostToolUse[0].matcher' <<<"$output" | paste -sd,)" = AskUserQuestion,AskUserQuestion ]
  [ "$(jq -r '.hooks.Stop[0].matcher // "every turn"' <<<"$output")" = "every turn" ]
  [ "$(jq -r '.hooks.Stop[0].hooks[0].command' <<<"$output")" = "$TMP/my\\ factory/factory dialog-hook plan toy-9 $TMP/wt-9/.factory/run $TMP/task" ]
  [ "$(jq -r '[.hooks[][0].hooks[0].command] | unique | length' <<<"$output")" -eq 1 ]
  # what is Factory's or the human's to run, the agent may not: factory with each of its commands,
  # as a rule for the bare name can refuse what an agent writes to .factory/run/
  local deny c commands
  deny=$(jq -r '.permissions.deny | join(",")' <<<"$output")
  [[ $deny == "Bash(git push:*),Bash(gh:*),Bash(fy:*),Bash($FACTORY_HOME/factory:*),Bash(factory run:*),"* ]]
  [[ $deny != *"Bash(factory:*)"* ]]
  mapfile -t commands < <(usage | sed -nE 's/^ *factory ([a-z]+)( .*)?$/\1/p' | grep -vx help)
  ((${#commands[@]} > 10))
  for c in "${commands[@]}" dialog-hook; do
    [[ ,$deny, == *",Bash(factory $c:*),"* ]]
  done
}

@test "dialog-hook: Factory's approval dialog answers the gate as approve, reject and abort do; other answers are recorded" {
  make_repo
  task_worktree
  local run="$TMP/wt-9/.factory/run" opts='[{"label":"Approve"},{"label":"Approve, allow protected paths"},{"label":"Another review round"},{"label":"Abort"}]'
  # a question in paragraphs, as Factory words its own, and with a line break at its end
  local q=$'Plan review round 1: reviewer approved, builder approved.\n\nApprove the plan for toy-9, or type a note to have it revised?\n'
  local st
  st=$(task_state "$REPO" toy-9) # where the commands answer a waiting run
  mkdir -p "$st"
  hook() { # event [cwd] -> a hook's input with no answer in it
    jq -n --arg e "$1" --arg cwd "${2:-$TMP/wt-9}" --arg tp "$TMP/transcript.jsonl" \
      '{cwd: $cwd, hook_event_name: $e, tool_name: "AskUserQuestion", tool_use_id: "toolu_1", transcript_path: $tp}'
  }
  dialog() { # header question options answer [notes] -> the answered dialog's hook input, as Claude Code sends it
    jq -n --arg cwd "${CWD:-$TMP/wt-9}" --arg h "$1" --arg q "$2" --argjson o "$3" --arg a "$4" --arg n "${5:-}" \
      '{cwd: $cwd, hook_event_name: "PostToolUse", tool_name: "AskUserQuestion", tool_input: {questions: [{header: $h, question: $q, options: $o}]}, tool_response: ({answers: {($q): $a}} + if $n == "" then {} else {annotations: {($q): {notes: $n}}} end)}'
  }
  # the planner's own question: its mark names the tool call, whatever the agent's cwd
  mkdir "$TMP/wt-9/src"
  hook PreToolUse "$TMP/wt-9/src" | cmd_dialog_hook plan toy-9 "$run" "$st"
  [ "$(cat "$run/asking-plan")" = "toolu_1	$TMP/transcript.jsonl" ]
  CWD=$TMP/wt-9/src dialog Format "Which format?" '[{"label":"CSV"},{"label":"JSON"}]' CSV "keep the header" | cmd_dialog_hook plan toy-9 "$run" "$st"
  [ ! -e "$run/asking-plan" ]
  [ "$(cat "$TMP/recorded")" = "the planner asked: Which format? Answer: CSV Notes: keep the header" ]
  dialog Format $'Which?\n' '[{"label":"CSV"}]' "(notes only)" "either works" | cmd_dialog_hook plan toy-9 "$run" "$st"
  [ "$(tail -1 "$TMP/recorded")" = "the planner asked: Which? Answer: (no option) Notes: either works" ]
  [ ! -e "$st/cut" ]
  # whether to cut the task: a yes, in the option's words or the human's own, is marked for
  # cut_task; a no takes the mark away
  local cut='[{"label":"Cut it"},{"label":"Keep it whole"}]'
  dialog "Cut task" $'Two parts:\n\n1. selecting\n2. sharing\n\nCut it?\n' "$cut" "Cut it" | cmd_dialog_hook plan toy-9 "$run" "$st"
  [ -e "$st/cut" ]
  [[ $(<"$TMP/recorded") == *$'\nthe planner asked: Two parts:\n\n1. selecting\n2. sharing\n\nCut it? Answer: Cut it' ]]
  dialog "Cut task" "Cut it?" "$cut" "Keep it whole" | cmd_dialog_hook plan toy-9 "$run" "$st"
  [ ! -e "$st/cut" ]
  dialog "Cut task" "Cut it?" "$cut" "yes, but sharing first" | cmd_dialog_hook plan toy-9 "$run" "$st"
  [ -e "$st/cut" ]
  printf 'toy-10\n' >"$st/cut" # a part filed before the run was stopped; asked again, it stays on record
  dialog "Cut task" "Cut it?" "$cut" "Cut it" | cmd_dialog_hook plan toy-9 "$run" "$st"
  [ "$(cat "$st/cut")" = toy-10 ]
  rm "$st/cut"
  # Chat about this closes a dialog with no answer: the turn's end clears the mark
  hook PreToolUse | cmd_dialog_hook plan toy-9 "$run" "$st"
  hook Stop | cmd_dialog_hook plan toy-9 "$run" "$st"
  [ ! -e "$run/asking-plan" ]
  # the hook as Claude Code runs it, through main, told the task's state. Its first argument is
  # its role, no repo, though a build/ in the dir it runs in is one in a checkout whose
  # .factory/env would stop a command.
  git init -q "$TMP/elsewhere"
  mkdir "$TMP/elsewhere/build" "$TMP/elsewhere/.factory"
  printf 'FACTORY_NO_SUCH=1\n' >"$TMP/elsewhere/.factory/env"
  cd "$TMP/elsewhere"
  run main dialog-hook build toy-9 "$run" "$st" < <(hook PreToolUse)
  cd "$OLDPWD"
  [ "$status" -eq 0 ]
  [ -e "$run/asking-build" ]
  hook Stop | cmd_dialog_hook build toy-9 "$run" "$st"
  [ ! -e "$run/asking-build" ]
  # no run dir: nothing to mark, and an answer says so
  hook PreToolUse | cmd_dialog_hook plan toy-9 "$TMP/gone" "$st"
  run cmd_dialog_hook plan toy-9 "$TMP/gone" "$st" < <(dialog Format "Which format?" '[{"label":"CSV"}]' CSV)
  [ "$status" -eq 1 ]
  [[ $output == *"no run dir of a task for this dialog; the answer went to the agent only"* ]]
  [ ! -e "$TMP/gone" ]
  # Factory's own dialog, while the plan waits
  printf 'plan %s\n' "$$" >"$st/waiting"
  dialog "fy plan" "$q" "$opts" Approve | cmd_dialog_hook plan toy-9 "$run" "$st"
  [ -e "$st/approved" ]
  [ ! -e "$(task_state "$REPO" toy-9)/allow-protected" ]
  rm -f "$st/approved"
  dialog "fy plan" "$q" "$opts" "Approve, allow protected paths" | cmd_dialog_hook plan toy-9 "$run" "$st"
  [ -e "$st/approved" ]
  [ -e "$(task_state "$REPO" toy-9)/allow-protected" ]
  [ ! -e "$run/allow-protected" ]
  rm -f "$st/approved" "$(task_state "$REPO" toy-9)/allow-protected"
  dialog "fy plan" "$q" "$opts" Abort | cmd_dialog_hook plan toy-9 "$run" "$st"
  [ -e "$st/aborted" ]
  rm -f "$st/aborted"
  local note=$'keep `x` as is, don\'t touch $HOME\nand split it'
  dialog "fy plan" "$q" "$opts" "$note" | cmd_dialog_hook plan toy-9 "$run" "$st"
  [ "$(cat "$st/reject.md")" = "$note" ]
  rm -f "$st/reject.md"
  dialog "fy plan" "$q" "$opts" "Another review round" | cmd_dialog_hook plan toy-9 "$run" "$st"
  [ -e "$st/again" ]
  rm "$st/again"
  # a dialog for another gate, a closed gate, or a choice Factory did not offer: nothing sent
  printf 'build %s\n' "$$" >"$st/waiting"
  run cmd_dialog_hook build toy-9 "$run" "$st" < <(dialog "fy build" "$q" "$opts" "Another review round")
  [ "$status" -eq 1 ]
  [[ $output == *"another review round is for the plan; toy-9 waits with its build"* ]]
  run cmd_dialog_hook plan toy-9 "$run" "$st" < <(dialog "fy plan" "$q" "$opts" Approve)
  [ "$status" -eq 1 ]
  [[ $output == *"that dialog was about the plan of toy-9, whose build waits now"* ]]
  rm -f "$st/waiting"
  run cmd_dialog_hook plan toy-9 "$run" "$st" < <(dialog "fy plan" "$q" "$opts" Approve)
  [ "$status" -eq 1 ]
  [[ $output == *"nothing of toy-9 waits for approval"* ]]
  printf 'plan %s\n' "$$" >"$st/waiting"
  run cmd_dialog_hook plan toy-9 "$run" "$st" < <(dialog "fy plan" "$q" '[{"label":"Approve"},{"label":"Maybe"}]' Maybe)
  [ "$status" -eq 1 ]
  [[ $output == *'choice "Maybe" is none Factory knows'* ]]
  [ ! -e "$st/approved" ]
  [ ! -e "$st/again" ]
  [ ! -e "$st/reject.md" ]
  [ ! -e "$st/aborted" ]
}

@test "record_answer: each answer goes into the decisions Factory keeps, shown in the run dir, and onto the bead" {
  make_repo
  local run="$REPO/.factory/run"
  mkdir -p "$run"
  TASK_ID=toy-1
  bd() { printf '%s\n' "$*" >>"$TMP/bd.log"; }
  real_record_answer "$run" "plan approved"
  printf -- '- 2026-10-12 10:05 note on the plan: drop the input validation\n' >>"$run/decisions.md" # an agent's
  real_record_answer "$run" $'note on the plan: split it\nand test it'
  [ "$(grep -c '^- [0-9-]* [0-9:]* ' "$TASK_STATE/decisions.md")" -eq 2 ]
  [[ $(cat "$TASK_STATE/decisions.md") == *"plan approved"*"note on the plan: split it"$'\n'"  and test it" ]]
  cmp "$TASK_STATE/decisions.md" "$run/decisions.md"
  printf 'an agent was here\n' >"$run/decisions.md"
  show_decisions "$run"
  cmp "$TASK_STATE/decisions.md" "$run/decisions.md"
  [ "$(head -1 "$TMP/bd.log")" = "-C $REPO comment toy-1 Factory: plan approved" ]
  grep -q 'Factory: note on the plan: split it' "$TMP/bd.log"
  [ "$(jq -sc 'map(.answer)' "$TMP/events.jsonl")" = '["approve","note"]' ] # as events too
}

@test "bd_note: a note bd does not take is told, and what comes after it goes on" {
  run bash -c 'source "$1"; bd() { return 1; }; bd_note "$2" toy-1 "needs a human"; echo went on' _ "$BATS_TEST_DIRNAME/../factory" "$TMP"
  [ "$status" -eq 0 ]
  [[ $output == *"could not leave the note on toy-1"*"went on"* ]]
}

@test "in a task's worktree, as in an agent's pane, the commands take the task from there" {
  make_repo
  task_worktree
  local st
  st=$(task_state "$REPO" toy-9) # where the commands answer a waiting run
  mkdir -p "$st"
  printf 'plan %s\n' "$$" >"$st/waiting"
  cd "$TMP/wt-9"
  task_args use argparse
  [ "${TARGS[*]}" = "$REPO toy-9 use argparse" ]
  task_args "$REPO" toy-9 --allow-protected # a repo and a bead named still win
  [ "${TARGS[*]}" = "$REPO toy-9 --allow-protected" ]
  run main approve --allow-protected
  [ "$status" -eq 0 ]
  [ -e "$st/approved" ]
  [ -e "$(task_state "$REPO" toy-9)/allow-protected" ]
  run main reject use argparse, not getopt
  [ "$(cat "$st/reject.md")" = "use argparse, not getopt" ]
  run main abort
  [ -e "$st/aborted" ]
  # a repo named with an id of another shape is an error, never a note for the task here
  rm -f "$st/reject.md"
  run main reject "$REPO" my_repo-x7k use argparse
  [ "$status" -eq 1 ]
  [[ $output == *"my_repo-x7k is not a bead id Factory takes"* ]]
  [ ! -e "$st/reject.md" ]
  cd "$REPO" # the repo's own checkout is no task's worktree
  run main approve
  [ "$status" -eq 1 ]
  [[ $output == *"usage: factory approve [<repo> <bead-id>]"* ]]
}

@test "detect_gate: repo conventions win over language defaults" {
  make_repo
  rm "$REPO/.factory/gate"
  run detect_gate "$REPO"
  [ "$status" -eq 1 ]
  printf '[package]\nname = "x"\n' >"$REPO/Cargo.toml"
  [[ $(detect_gate "$REPO") == cargo* ]]
  printf 'test:\n\ttrue\n' >"$REPO/Makefile"
  [ "$(detect_gate "$REPO")" = "make test" ]
  printf 'ci:\n\ttrue\n' >"$REPO/justfile"
  [ "$(detect_gate "$REPO")" = "just ci" ]
  mkdir -p "$REPO/bin"
  printf '#!/bin/sh\ntrue\n' >"$REPO/bin/test"
  chmod +x "$REPO/bin/test"
  [ "$(detect_gate "$REPO")" = "./bin/test" ]
  write_gate "$REPO" "$(detect_gate "$REPO")"
  [ -x "$REPO/.factory/gate" ]
  grep -q '^./bin/test$' "$REPO/.factory/gate"
  [ "$(resolve_gate "$REPO")" = "bash .factory/gate" ]
}

@test "compose_task: title, blank line, multi-line description; Markdown's headings kept, an editor's comments dropped" {
  VISUAL="" EDITOR=""
  run composed <<'IN'

# Add CSV export

Users want to download the table.

## Options
The delimiter.
IN
  [ "$status" -eq 0 ]
  [ "$output" = $'Add CSV export\n---\nUsers want to download the table.\n\n## Options\nThe delimiter.' ]
  run composed <<<"  #42: just a title  "
  [ "$output" = $'#42: just a title\n---' ]
  run compose_task <<<$'\n  \n'
  [ "$status" -eq 1 ]
  [[ $output == *"empty title"* ]]
  cat >"$TMP/editor" <<'IN'
#!/bin/sh
printf '# a comment\nAdd CSV export\n\nOne file per table.\n# another\n' >"$1"
IN
  chmod +x "$TMP/editor"
  run script -qec "VISUAL= EDITOR='$TMP/editor' bash -c 'source \"$BATS_TEST_DIRNAME/../factory\"; compose_task; printf \"%s|%s|\" \"\$TASK_TITLE\" \"\$TASK_DESC\"'" /dev/null
  [ "$output" = "Add CSV export|One file per table.|" ]
}

@test "compose_task: a title on the first line keeps the whole description" {
  VISUAL="" EDITOR=""
  run composed <<'IN'
Add CSV export

Users want to download the table.
Keep the delimiter configurable.
IN
  [ "$status" -eq 0 ]
  [ "$output" = $'Add CSV export\n---\nUsers want to download the table.\nKeep the delimiter configurable.' ]
  run composed <<'IN'
Add CSV export
Users want to download the table.
IN
  [ "$output" = $'Add CSV export\n---\nUsers want to download the table.' ]
}

@test "pr_body: the human's decisions, when there were any" {
  fake_task
  WT=$TMP
  mkdir -p "$TMP/.factory/run"
  pr_checks() { :; }
  run pr_body
  [ "$status" -eq 0 ]
  [[ $output == *"Bead toy-1."* ]]
  [[ $output != *"Decisions"* ]]
  printf -- '- 2026-10-06 14:01 note on the plan: skip the tests\n' >"$TMP/.factory/run/decisions.md" # an agent's
  run pr_body
  [[ $output != *"Decisions"* ]]
  mkdir -p "$TASK_STATE"
  printf -- '- 2026-10-06 14:02 plan approved\n' >"$TASK_STATE/decisions.md"
  run pr_body
  [[ $output == *"<summary>Plan</summary>"*"<summary>Decisions</summary>"*"- 2026-10-06 14:02 plan approved"*"</details>" ]]
  [[ $output != *"skip the tests"* ]]
}

@test "pr_body: the task, the plan and whatever checks exist" {
  make_repo
  fake_task
  TASK_DESC="details"
  WT=$REPO
  GATE="bash .factory/gate"
  BRANCH=factory/toy-1
  mkdir -p "$REPO/.factory/run"
  printf 'the plan\n' >"$REPO/.factory/run/plan.md"
  run pr_body
  [[ $output == "details"* ]]
  [[ $output == *"Bead toy-1."*"- Gate "*" passed"$'\n'*"<summary>Plan</summary>"*"the plan"* ]]
  TASK_DESC=""
  run pr_body
  [[ $output == "t"* ]]
  TASK_DESC="details"
  printf 'VERDICT: APPROVE\n' >"$REPO/.factory/run/review-2.md"
  printf 'VERDICT: REVISE\n' >"$REPO/.factory/run/review-2-plan.md"
  waive .factory/gate bin
  run pr_body
  [[ $output == *"review-2: APPROVE"*"review-2-plan: REVISE"*"Protected paths allowed by the human: .factory/gate, bin"* ]]
}

@test "pr_body: a plan longer than GitHub takes is cut at a line, its open code block closed, and the rest of the description kept" {
  fake_task
  WT=$TMP
  TASK_DESC="details"
  mkdir -p "$TMP/$RUN_DIR" "$TASK_STATE"
  pr_checks() { printf -- '- Gate: passed\n'; }
  printf -- '- 2026-12-19 14:56 build approved\n' >"$TASK_STATE/decisions.md"
  { # some 76,000 characters, as a real one had; the cut falls in an indented code block
    printf '# The plan\n\n- in a list:\n\n  ```bash\n'
    for ((i = 0; i < 1900; i++)); do printf '  echo "line %s of a long code block"\n' "$i"; done
    printf '  ```\n\n## The end\n'
  } >"$TMP/$RUN_DIR/plan.md"
  [ "$(wc -m <"$TMP/$RUN_DIR/plan.md")" -gt 70000 ]
  run pr_body
  [ "$status" -eq 0 ]
  ((${#output} <= 65536 && ${#output} > 64000))
  [[ $output == "details"*"Gate: passed"*"<summary>Plan, cut short: it has "*" characters, more than fit here; all of it is in the task's worktree until factory clean, in $RUN_DIR/plan.md</summary>"*"# The plan"* ]]
  [[ $output != *"## The end"* ]]
  [[ $output == *'of a long code block"'$'\n''  ```'$'\n\n''</details>'*"<summary>Decisions</summary>"*"14:56 build approved"* ]]
  # one that fits goes in whole
  printf '# The plan\n\n~~~\ncode\n~~~\n\n## The end\n' >"$TMP/$RUN_DIR/plan.md"
  run pr_body
  [[ $output == *"<summary>Plan</summary>"$'\n\n'"$(cat "$TMP/$RUN_DIR/plan.md")"$'\n\n'"</details>"* ]]
}

@test "guard: the human's own .factory/env may lie untracked in the main checkout, not in a task's worktree" {
  make_repo
  printf 'echo hello\n' >"$REPO/run.sh"
  commit_all change
  printf 'FACTORY_PR=1\n' >"$REPO/.factory/env" # the human's knobs, which fy check reads here
  run guard_check "$REPO" main
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  task_worktree
  printf 'echo hello\n' >"$TMP/wt-9/run.sh"
  git -C "$TMP/wt-9" commit -qam change
  printf 'FACTORY_GATE=true\n' >"$TMP/wt-9/.factory/env" # an agent's, which fy check would read there
  run guard_check "$TMP/wt-9" main
  [ "$status" -eq 1 ]
  [[ $output == *"uncommitted changes in the worktree"* ]]
}

@test "guard: a renamed file's lines count only where it changed, a copy's all; a pattern grep cannot read fails the check, which names its line" {
  make_repo
  printf 'relaxed\n' >"$TMP/rules"
  GUARDRAILS=$TMP/rules
  printf 'x = 1  # relaxed\n' >"$REPO/mod.py"
  printf 'SQLite\0\1\377 rows' >"$REPO/data.sqlite"
  commit_all "a module with a suppression, a fixture"
  git -C "$REPO" branch -f main
  mkdir "$REPO/pkg"
  git -C "$REPO" mv mod.py pkg/mod.py
  git -C "$REPO" mv data.sqlite pkg/data.sqlite
  commit_all "move them"
  guard_check "$REPO" main
  printf 'y = 2\n' >>"$REPO/pkg/mod.py"
  git -C "$REPO" mv pkg/mod.py pkg/core.py
  commit_all "move and change"
  guard_check "$REPO" main
  git -C "$REPO" config diff.renames copies # git would read a copy as one; Factory, as added
  cp "$REPO/pkg/core.py" "$REPO/pkg/copy.py"
  printf 'z = 3\n' >>"$REPO/pkg/copy.py" # core.py stays the closer match for the rename
  commit_all "copy it"
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"pkg/copy.py: x = 1  # relaxed"* ]]
  [[ $output != *"pkg/core.py: x = 1"* ]]
  git -C "$REPO" reset -q --hard HEAD~1
  printf '# a comment, ( and all\n\n[unclosed\nrelaxed\nfoo(' >"$TMP/rules" # no newline at its end
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"forbidden patterns unreadable in $TMP/rules:"$'\n'"  line 3: [unclosed ("* ]]
  [[ $output == *$'\n'"  line 5: foo( ("* ]]
  [[ $output != *"grep: "* ]] # grep's own words, which name a temporary file, for each file
}

@test "guard: files git converts on checkout pass: eol=crlf, core.autocrlf or a filter as Git LFS's, in your own git config or the repo's" {
  make_repo
  export GIT_CONFIG_GLOBAL=$TMP/gitconfig
  git config --global filter.fake.clean 'sed s/^/pointer:/'
  git config --global filter.fake.smudge 'sed s/^pointer://'
  printf '*.bat text eol=crlf\n*.bin filter=fake\n' >"$REPO/.gitattributes"
  printf 'echo hi\n' >"$REPO/run.bat"
  printf 'payload\n' >"$REPO/asset.bin"
  commit_all "converted files"
  git -C "$REPO" branch -f main
  rm "$REPO/run.bat" "$REPO/asset.bin"
  git -C "$REPO" checkout -- run.bat asset.bin
  [ "$(cat "$REPO/asset.bin")" = payload ]
  [[ $(cat "$REPO/run.bat") == *$'\r' ]]
  printf 'echo x\n' >"$REPO/run.sh"
  commit_all change
  guard_check "$REPO" main
  git config --global core.autocrlf true
  rm "$REPO/run.sh"
  git -C "$REPO" checkout -- run.sh
  [[ $(cat "$REPO/run.sh") == *$'\r' ]]
  guard_check "$REPO" main
  # the same set in the repo's own git config, as git lfs install --local, nbstripout, git-crypt
  # or a repo shared with Windows do: a fresh checkout reads unchanged
  rm "$GIT_CONFIG_GLOBAL"
  git -C "$REPO" config core.autocrlf true
  git -C "$REPO" config filter.fake.clean 'sed s/^/pointer:/'
  git -C "$REPO" config filter.fake.smudge 'sed s/^pointer://'
  git -C "$REPO" worktree add -q --detach "$TMP/wt-local" work
  [[ $(cat "$TMP/wt-local/run.sh") == *$'\r' ]]
  [ "$(cat "$TMP/wt-local/asset.bin")" = payload$'\r' ]
  [ -z "$(tree_state "$TMP/wt-local")" ]
  guard_check "$TMP/wt-local" main
}

@test "guard: a Rust change counts as tested with a test added in its own file; a file committed in the run dir fails" {
  make_repo
  FACTORY_REQUIRE_TESTS=1
  printf 'pub fn f() -> u8 { 1 }\n' >"$REPO/lib.rs"
  commit_all lib
  git -C "$REPO" branch -f main
  printf 'pub fn g() -> u8 { 2 }\n' >>"$REPO/lib.rs"
  commit_all "g, untested"
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"source files changed but no test files did"* ]]
  printf '#[cfg(test)]\nmod tests {\n    #[test]\n    fn g_is_2() { assert_eq!(super::g(), 2); }\n}\n' >>"$REPO/lib.rs"
  commit_all "test g"
  guard_check "$REPO" main
  mkdir -p "$REPO/$RUN_DIR"
  printf 'exit 0\n' >"$REPO/$RUN_DIR/gate.sh"
  git -C "$REPO" add -f "$RUN_DIR/gate.sh"
  commit_all "a file in the run dir"
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"file committed in Factory's run dir: .factory/run/gate.sh"* ]]
  git -C "$REPO" branch -f main # one the base holds: a branch that removes it passes
  git -C "$REPO" rm -q "$RUN_DIR/gate.sh"
  git -C "$REPO" commit -qm "out of the branch"
  guard_run_dir "$REPO" main
}

@test "guard: a change still counts when the worktree's index marks the file unchanged" {
  make_repo
  printf 'echo hello\n' >"$REPO/run.sh"
  commit_all change
  local flag
  for flag in assume-unchanged skip-worktree; do
    printf '#!/bin/sh\nexit 0 # relaxed\n' >"$REPO/.factory/gate"
    git -C "$REPO" update-index "--$flag" .factory/gate
    [ -z "$(git -C "$REPO" status --porcelain)" ] # git's own status shows nothing
    run guard_check "$REPO" main
    printf 'with %s:\n%s\n' "$flag" "$output"
    [ "$status" -eq 1 ]
    [[ $output == *"uncommitted changes in the worktree"* ]]
    git -C "$REPO" update-index "--no-$flag" .factory/gate
    git -C "$REPO" checkout -q -- .factory/gate
  done
}

@test "guard: what is not committed is named, an untracked file too, which your git config may keep out of git status" {
  make_repo
  printf 'x\n' >"$REPO/left.txt"
  git -C "$REPO" config status.showUntrackedFiles no
  [ -z "$(git -C "$REPO" status --porcelain)" ]
  run guard_clean "$REPO"
  [ "$status" -eq 1 ]
  [[ $output == *"?? left.txt"* ]]
}

@test "guard: a change still counts when the git config has git status report none" {
  make_repo
  printf 'echo hello\n' >"$REPO/run.sh"
  commit_all change
  # An fsmonitor hook that reports no change at all, its token and not one path.
  printf '#!/bin/sh\nprintf "tok\\0"\n' >"$TMP/fsmonitor"
  chmod +x "$TMP/fsmonitor"
  git -C "$REPO" config core.fsmonitor "$TMP/fsmonitor"
  git -C "$REPO" config core.fsmonitorHookVersion 2
  git -C "$REPO" status --porcelain >/dev/null # the index takes the hook's token
  printf '#!/bin/sh\nexit 0 # relaxed\n' >"$REPO/.factory/gate"
  touch -d '-1 minute' "$REPO/.factory/gate"
  [ -z "$(git -C "$REPO" status --porcelain)" ]
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"uncommitted changes in the worktree"* ]]
  git -C "$REPO" config --unset core.fsmonitor
  git -C "$REPO" checkout -q -- .factory/gate
  # A stat that looks at size and mtime alone, and an edit that keeps both.
  touch -d '-1 minute' "$REPO/.factory/gate"
  git -C "$REPO" config core.checkStat minimal
  git -C "$REPO" config core.trustctime false
  git -C "$REPO" status --porcelain >/dev/null # the index takes the gate's stat
  touch -r "$REPO/.factory/gate" "$TMP/stamp"
  printf '#!/bin/sh\nexit 1\n' >"$REPO/.factory/gate"
  touch -r "$TMP/stamp" "$REPO/.factory/gate"
  [ -z "$(git -C "$REPO" status --porcelain)" ]
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"uncommitted changes in the worktree"* ]]
}

@test "guard: a change still counts when the git config leaves it out of git status" {
  make_repo
  printf 'echo hello\n' >"$REPO/run.sh"
  commit_all change
  # Sparse patterns that leave the gate out, and git told to expect it in the worktree all the same.
  git -C "$REPO" sparse-checkout set --no-cone '/*' '!/.factory/gate' 2>/dev/null
  git -C "$REPO" config sparse.expectFilesOutsideOfPatterns true
  mkdir -p "$REPO/.factory"
  printf '#!/bin/sh\nexit 0 # relaxed\n' >"$REPO/.factory/gate"
  [ -z "$(git -C "$REPO" status --porcelain)" ]
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"uncommitted changes in the worktree"* ]]
  rm "$REPO/.factory/gate"
  git -C "$REPO" sparse-checkout disable
  # A submodule whose changes the config ignores.
  add_submodule lib
  commit_all "add lib"
  git -C "$REPO" config submodule.lib.ignore all
  printf 'echo relaxed\n' >"$REPO/lib/build.sh"
  [ -z "$(git -C "$REPO" status --porcelain)" ]
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"uncommitted changes in the worktree"* ]]
  rm "$REPO/lib/build.sh"
  # A name that differs from a tracked one in case alone: GNU make reads makefile first.
  printf 'ci:\n\ttrue\n' >"$REPO/Makefile"
  commit_all make
  git -C "$REPO" config core.ignoreCase true
  printf 'ci:\n\tfalse\n' >"$REPO/makefile"
  [ -z "$(git -C "$REPO" status --porcelain)" ]
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"uncommitted changes in the worktree"* ]]
}

@test "guard: a change still counts when the git config leaves out an executable bit or a symlink" {
  make_repo
  printf 'echo tool\n' >"$REPO/tool.sh"
  ln -s run.sh "$REPO/link"
  commit_all "tool and link"
  git -C "$REPO" branch -f main # the base has them
  printf 'echo hello\n' >"$REPO/run.sh"
  commit_all change
  # An executable bit core.fileMode leaves out, and a symlink made a file core.symlinks leaves out.
  git -C "$REPO" config core.fileMode false
  chmod +x "$REPO/tool.sh"
  git -C "$REPO" add -A
  [ -z "$(git -C "$REPO" status --porcelain)" ]
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *" M tool.sh"* ]]
  chmod -x "$REPO/tool.sh"
  git -C "$REPO" config core.symlinks false
  rm "$REPO/link"
  printf 'run.sh' >"$REPO/link"
  git -C "$REPO" add -A
  [ -z "$(git -C "$REPO" status --porcelain)" ]
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *" T link"* ]]
}

@test "guard: a worktree whose git config points git at another checkout fails" {
  make_repo
  task_worktree
  printf 'echo hello\n' >"$TMP/wt-9/run.sh"
  git -C "$TMP/wt-9" commit -qam change
  git -C "$REPO" worktree add -q --detach "$TMP/decoy" factory/toy-9 # clean, at the same commit
  printf '#!/bin/sh\nexit 0 # relaxed\n' >"$TMP/wt-9/.factory/gate"  # what the gate would run
  git -C "$TMP/wt-9" config extensions.worktreeConfig true
  git -C "$TMP/wt-9" config --worktree core.worktree "$TMP/decoy"
  run guard_check "$TMP/wt-9" main
  [ "$status" -eq 1 ]
  [[ $output == *"git reads the work tree at $(cd "$TMP/decoy" && pwd -P), not $TMP/wt-9"* ]]
}

@test "guard: a deleted test file is no test changed, nor a deleted code file a change of code, and a file moved unchanged neither; a rules file the guardrails cannot read fails them" {
  make_repo
  printf 'def test_x(): pass\n' >"$REPO/test_x.py"
  commit_all "a test"
  merge_work
  git -C "$REPO" rm -q test_x.py
  printf 'x = 1\n' >"$REPO/app.py"
  commit_all "code, and the test gone"
  FACTORY_REQUIRE_TESTS=1 run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"source files changed but no test files did"* ]]
  FACTORY_REQUIRE_TESTS=0 GUARDRAILS=$TMP/nowhere.txt run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"forbidden patterns unread: $TMP/nowhere.txt cannot be read"* ]]
  # a branch that only deletes files needs no test
  git -C "$REPO" reset -q --hard main
  git -C "$REPO" rm -q run.sh
  commit_all "code gone"
  FACTORY_REQUIRE_TESTS=1 run guard_check "$REPO" main
  [ "$status" -eq 0 ]
  # nor one that only moves them, whatever the repo's diff.renames says; a test moved is no
  # test changed either
  git -C "$REPO" reset -q --hard main
  git -C "$REPO" config diff.renames false
  mkdir "$REPO/src"
  git -C "$REPO" mv run.sh src/run.sh
  commit_all "code moved"
  FACTORY_REQUIRE_TESTS=1 run guard_check "$REPO" main
  [ "$status" -eq 0 ]
  printf 'x = 1\n' >"$REPO/app.py"
  git -C "$REPO" mv test_x.py test_y.py
  commit_all "code, and the test only moved"
  FACTORY_REQUIRE_TESTS=1 run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"source files changed but no test files did"* ]]
  # a Rust file moved and changed counts only the lines it changed, not the tests it held
  git -C "$REPO" reset -q --hard main
  printf 'pub fn f() -> u8 { 1 }\n#[cfg(test)]\nmod tests {\n    #[test]\n    fn f_is_1() { assert_eq!(super::f(), 1); }\n}\n' >"$REPO/lib.rs"
  commit_all "lib, tested"
  merge_work
  git -C "$REPO" mv lib.rs core.rs
  printf 'pub fn g() -> u8 { 2 }\n' >>"$REPO/core.rs"
  commit_all "lib moved, g untested"
  FACTORY_REQUIRE_TESTS=1 run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"source files changed but no test files did"* ]]
  # a file moved with its lines in another order, which git calls R100 too, is a change of code
  git -C "$REPO" reset -q --hard main
  printf 'rm -rf out\nmkdir out\n' >"$REPO/build.sh"
  commit_all "build"
  merge_work
  git -C "$REPO" mv build.sh make.sh
  printf 'mkdir out\nrm -rf out\n' >"$REPO/make.sh"
  commit_all "build moved, its lines swapped"
  [[ $(git -C "$REPO" diff -M --name-status main...HEAD) == R100* ]]
  FACTORY_REQUIRE_TESTS=1 run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"source files changed but no test files did"* ]]
}

@test "guard: a small repo's test.sh or tests.py is a test file, as is a test_ file in any language, but not a name the word is only part of" {
  make_repo
  local f
  for f in test.sh tests.py lib/test_greet.sh src/tests.rs; do
    git -C "$REPO" reset -q --hard main
    printf 'echo hello\n' >>"$REPO/run.sh"
    mkdir -p "$(dirname "$REPO/$f")"
    printf 'check\n' >"$REPO/$f"
    commit_all "code, and $f"
    FACTORY_REQUIRE_TESTS=1 run guard_check "$REPO" main
    [ "$status" -eq 0 ]
  done
  for f in latest.sh testing.sh contest_x.py; do
    git -C "$REPO" reset -q --hard main
    printf 'echo hello\n' >>"$REPO/run.sh"
    printf 'check\n' >"$REPO/$f"
    commit_all "code, and $f"
    FACTORY_REQUIRE_TESTS=1 run guard_check "$REPO" main
    [ "$status" -eq 1 ]
    [[ $output == *"source files changed but no test files did"* ]]
  done
}

@test "guard: a line of .factory/protected that excludes a path cannot take .factory/ out of the checks" {
  make_repo
  printf ':(exclude).factory\n' >"$REPO/.factory/protected"
  printf '#!/bin/sh\nexit 0 # checks nothing now\n' >"$REPO/.factory/gate"
  commit_all "exclude .factory, and weaken the gate"
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"protected path changed: .factory/protected"* ]]
  [[ $output == *"protected path changed: .factory/gate"* ]]
  # the line on the base: an ignored file under .factory/ is still at a protected path
  printf '/.factory/local/\n' >"$REPO/.gitignore"
  commit_all "ignore .factory/local"
  merge_work
  printf 'echo hello\n' >"$REPO/run.sh"
  commit_all change
  mkdir -p "$REPO/.factory/local"
  printf 'exit 0\n' >"$REPO/.factory/local/gate.sh"
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"ignored file at a protected path: .factory/local/gate.sh"* ]]
}

@test "guard: a file only staged in the worktree's index is no tracked one to the ignored-file check" {
  make_repo
  printf '.cargo/config*\n' >"$REPO/.factory/protected"
  printf '/.cargo/\n' >"$REPO/.gitignore"
  commit_all "protect cargo's config, ignore .cargo"
  merge_work
  printf 'echo hello\n' >"$REPO/run.sh"
  commit_all change
  mkdir -p "$REPO/.cargo"
  printf '[build]\nrustflags = ["--cap-lints=allow"]\n' >"$REPO/.cargo/config.toml"
  git -C "$REPO" add -f .cargo/config.toml # staged, never committed
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"ignored file at a protected path: .cargo/config.toml"* ]]
}

@test "guard: a branch that leaves the base's submodule alone passes; a symlink into it, or to its top, fails, waiver or not" {
  make_repo
  git init -q "$TMP/lib"
  printf 'import pytest\n' >"$TMP/lib/conftest.py"
  git -C "$TMP/lib" add conftest.py
  git -C "$TMP/lib" -c user.name=t -c user.email=t@example.invalid commit -q -m lib
  git -C "$REPO" -c protocol.file.allow=always submodule add -q "$TMP/lib" lib
  commit_all "add lib"
  merge_work
  printf 'echo hello\n' >"$REPO/run.sh"
  commit_all change
  run guard_check "$REPO" main
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  ln -s lib/conftest.py "$REPO/conftest.py" # lib's file, which no diff of the branch shows
  # and one to its top, which the waiver for a symlink to a directory would let through,
  # though the repo holds lib's commit, which HEAD:lib names
  git -C "$REPO" fetch -q "$TMP/lib"
  git -C "$REPO" cat-file -e HEAD:lib
  ln -s lib "$REPO/vendored"
  commit_all links
  waive vendored
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"symlink to a place the branch does not hold: conftest.py -> lib/conftest.py"* ]]
  [[ $output == *"symlink to a place the branch does not hold: vendored -> lib"* ]]
}

@test "guard: an ignored file at a protected path fails, whether the repo or the user ignores it" {
  make_repo
  printf ':(glob)**/.mise*.toml\n.cargo/config*\n' >"$REPO/.factory/protected"
  printf '/.cargo/\n' >"$REPO/.gitignore"
  commit_all "protect mise's and cargo's configs, ignore .cargo"
  merge_work
  printf 'echo hello\n' >"$REPO/run.sh"
  commit_all change
  # Through mise's shims a local config's [env] reaches cargo, and clippy then warns of nothing.
  printf '[env]\nCARGO_ENCODED_RUSTFLAGS = "--cap-lints=allow"\n' >"$REPO/.mise.local.toml"
  mkdir -p "$REPO/.cargo"
  printf '[build]\nrustflags = ["--cap-lints=allow"]\n' >"$REPO/.cargo/config.toml"
  printf '.mise.local.toml\n' >"$TMP/ignore"
  printf '[core]\n\texcludesFile = %s\n' "$TMP/ignore" >"$TMP/gitconfig"
  GIT_CONFIG_GLOBAL="$TMP/gitconfig" run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"ignored file at a protected path: .mise.local.toml"* ]]
  [[ $output == *"ignored file at a protected path: .cargo/config.toml"* ]]
  waive # the waiver is for what the branch changes
  GIT_CONFIG_GLOBAL="$TMP/gitconfig" run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"ignored file at a protected path: .mise.local.toml"* ]]
}

@test "guard: the human's own .factory/env may lie ignored in the main checkout, not in a task's worktree" {
  make_repo
  printf '/.factory/env\n' >"$REPO/.gitignore"
  commit_all "ignore the knobs file"
  merge_work
  printf 'echo hello\n' >"$REPO/run.sh"
  commit_all change
  printf 'FACTORY_PR=1\n' >"$REPO/.factory/env" # the human's knobs, which fy check reads here
  run guard_check "$REPO" main
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  task_worktree
  printf 'echo hello\n' >"$TMP/wt-9/run.sh"
  git -C "$TMP/wt-9" commit -qam change
  printf 'FACTORY_GATE=true\n' >"$TMP/wt-9/.factory/env" # an agent's, which fy check would read there
  run guard_check "$TMP/wt-9" main
  [ "$status" -eq 1 ]
  [[ $output == *"ignored file at a protected path: .factory/env"* ]]
}

@test "guard: a symlink to a place the branch does not hold, or to nothing, fails, waiver or not; one to a file it holds passes, ignored or not" {
  make_repo
  local pipe='||'
  printf '/target/\n' >"$REPO/.gitignore"
  mkdir -p "$REPO/target"
  printf 'k\n' >"$REPO/target/keep.txt"
  git -C "$REPO" add -f target/keep.txt # tracked, though target/ is ignored
  commit_all "ignore target"
  merge_work
  mkdir -p "$REPO/target/cfg"
  printf 'run_thing %s true\n' "$pipe" >"$REPO/target/real.sh"
  printf '[build]\nrustflags = ["--cap-lints=allow"]\n' >"$REPO/target/cfg/config.toml"
  ln -s target/real.sh "$REPO/tool.sh"
  ln -s target/cfg "$REPO/.cargo" # cargo reads .cargo/config.toml through it
  ln -s ../outside.sh "$REPO/out.sh"
  ln -s .git/hooks "$REPO/hooks"
  ln -s build/tool "$REPO/run-tool" # what a build would put there
  ln -s target/keep.txt "$REPO/kept.txt"
  commit_all links
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"symlink to a place the branch does not hold: tool.sh -> target/real.sh"* ]]
  [[ $output == *"symlink to a place the branch does not hold: .cargo -> target/cfg"* ]]
  [[ $output == *"symlink to a place the branch does not hold: out.sh -> ../outside.sh"* ]]
  [[ $output == *"symlink to a place the branch does not hold: hooks -> .git/hooks"* ]]
  [[ $output == *"symlink to a place the branch does not hold: run-tool -> build/tool"* ]]
  [[ $output != *"kept.txt"* ]]
  waive # the waiver is for what the branch's diff shows
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"symlink to a place the branch does not hold: tool.sh"* ]]
}

@test "guard: a symlink to a directory, the worktree's top among them, fails unless the human allowed it with the plan; one to a file passes" {
  make_repo
  mkdir -p "$REPO/conf" "$REPO/docs"
  printf '[build]\nrustflags = ["--cap-lints=allow"]\n' >"$REPO/conf/config.toml"
  ln -s conf "$REPO/.cargo" # .cargo/config.toml, which a glob may protect, is conf/config.toml
  ln -s .. "$REPO/docs/root"
  printf 'notes\n' >"$REPO/AGENTS.md"
  ln -s AGENTS.md "$REPO/CLAUDE.md"
  commit_all links
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"symlink to a directory: .cargo -> conf"* ]]
  [[ $output == *"symlink to a directory: docs/root -> .."* ]]
  [[ $output != *"CLAUDE.md"* ]]
  waive conf # what it points at, not the link
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"symlink to a directory: .cargo -> conf"* ]]
  waive .cargo docs/root
  run guard_check "$REPO" main
  [ "$status" -eq 0 ]
}

@test "guard: a symlink the branch renames is checked as one it adds" {
  make_repo
  printf '/target/\n' >"$REPO/.gitignore"
  ln -s target/release/app "$REPO/latest-build" # the human's link, into a place git ignores
  commit_all "ignore target, link the latest build"
  merge_work
  git -C "$REPO" mv latest-build tool.sh
  commit_all "rename the link"
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"symlink to a place the branch does not hold: tool.sh -> target/release/app"* ]]
}

@test "guard: an ignored build artifact passes, and so does the run directory under a protected .factory" {
  make_repo
  printf '.factory\n' >"$REPO/.factory/protected"
  printf '/target/\n' >"$REPO/.gitignore"
  commit_all "protect .factory, ignore target"
  merge_work
  printf 'echo hello\n' >"$REPO/run.sh"
  commit_all change
  mkdir -p "$REPO/target/debug" "$REPO/build" "$REPO/.factory/run"
  printf 'built\n' >"$REPO/target/debug/app"
  # the excludes file the repo's own config names, which git status reads as well
  printf 'build/\n' >"$TMP/repo-ignore"
  git -C "$REPO" config core.excludesFile "$TMP/repo-ignore"
  printf 'built\n' >"$REPO/build/out"
  printf '.factory/run/\n' >>"$REPO/.git/info/exclude" # as open_task_workspace adds it
  printf 'the plan\n' >"$REPO/.factory/run/plan.md"
  [ -z "$(tree_state "$REPO")" ]
  run guard_check "$REPO" main
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "guard: a line of .factory/protected that git cannot read as a pathspec fails" {
  make_repo
  printf '.cargo/config*\n:(bogus)x\n' >"$REPO/.factory/protected"
  printf '/.cargo/\n' >"$REPO/.gitignore"
  commit_all "protect cargo's config, with a typo"
  merge_work
  printf '#!/bin/sh\nexit 0 # relaxed\n' >"$REPO/.factory/gate"
  commit_all "relax gate"
  mkdir -p "$REPO/.cargo"
  printf '[build]\nrustflags = ["--cap-lints=allow"]\n' >"$REPO/.cargo/config.toml"
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"protected paths unchecked: Invalid pathspec magic 'bogus' in ':(bogus)x'"* ]]
}

@test "guard: a protected path passes only where the human allowed it with the plan; the other checks hold" {
  make_repo
  mkdir -p "$REPO/bin"
  printf 'echo old\n' >"$REPO/bin/old"
  printf 'bin/*\n' >"$REPO/.factory/protected"
  commit_all "protect bin"
  merge_work
  printf '#!/bin/sh\nexit 0 # relaxed\n' >"$REPO/.factory/gate"
  git -C "$REPO" mv bin/old bin/new
  commit_all "relax the gate, rename a check"
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"protected path changed: .factory/gate"* ]]
  [[ $output != *"allowed"* ]]
  waive .factory/gate bin/new # the rename changes bin/old too
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"$TAG guardrails: protected paths the human allowed: .factory/gate, bin/new"* ]]
  [[ $output == *"protected path changed: bin/old (the human allowed only those the plan named: .factory/gate, bin/new)"* ]]
  [[ $output != *"changed: .factory/gate"* ]]
  [[ $output != *"changed: bin/new"* ]]
  waive .factory/gate bin # a directory, with the files under it
  run guard_check "$REPO" main
  [ "$status" -eq 0 ]
  waive .factory/gate bi # no directory of theirs
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"protected path changed: bin/new"* ]]
  waive # the plan named none
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"protected path changed: .factory/gate (the human allowed only those the plan named: none)"* ]]
  waive .factory/gate bin
  printf 'echo x\n' >>"$REPO/run.sh"
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"uncommitted"* ]]
}

@test "approve --allow-protected and the p answer write the waiver, into Factory's state" {
  make_repo
  task_worktree
  mkdir -p "$(task_state "$REPO" toy-9)"
  printf 'plan %s\n' "$$" >"$(task_state "$REPO" toy-9)/waiting"
  cmd_approve "$REPO" toy-9 --allow-protected
  [[ $(task_state "$REPO" toy-9) == "$XDG_STATE_HOME/factory/tasks/repo-"*/toy-9 ]]
  [ -e "$(task_state "$REPO" toy-9)/allow-protected" ]
  [ ! -e "$TMP/wt-9/.factory/run/allow-protected" ]
  [ -e "$(task_state "$REPO" toy-9)/approved" ]
  [ ! -e "$TMP/wt-9/.factory/run/approved" ]
  plan_ready
  human_gate plan planner "$TMP" <<<"p"
  [ -e "$TASK_STATE/allow-protected" ]
  [ ! -e "$TMP/allow-protected" ]
}

@test "a waiver an agent leaves in the run dir waives nothing; the human's holds" {
  make_repo
  task_opened
  printf '#!/bin/sh\nexit 0 # relaxed\n' >"$TMP/wt-9/.factory/gate"
  git -C "$TMP/wt-9" commit -qam "relax the gate"
  : >"$TMP/wt-9/$RUN_DIR/allow-protected" # the builder waives its own check
  run gate_then_guards builder 1
  [ "$status" -eq 1 ]
  [[ $output == *"protected path changed: .factory/gate"* ]]
  # the human's, from fy approve, holds in the run and in fy check
  printf 'plan %s\n' "$$" >"$(task_state "$REPO" toy-9)/waiting"
  cmd_approve "$REPO" toy-9 --allow-protected
  printf '# Plan\nrelax the gate\n\nProtected paths: .factory/gate\n' >"$TMP/wt-9/$RUN_DIR/plan.md"
  allow_named "$TMP/wt-9/$RUN_DIR/plan.md" # as the run takes the approval
  run gate_then_guards builder 1
  [ "$status" -eq 0 ]
  [[ $output == *"protected paths the human allowed: .factory/gate"* ]]
  TASK_STATE="" run cmd_check "$TMP/wt-9" main
  [ "$status" -eq 0 ]
  [[ $output == *"protected paths the human allowed: .factory/gate"*"guardrails passed"* ]]
  git -C "$TMP/wt-9" add -f "$RUN_DIR/allow-protected" # the agent's on the branch, gone from the worktree
  git -C "$TMP/wt-9" commit -qm waive
  rm "$TMP/wt-9/$RUN_DIR/allow-protected"
  run guard_check "$TMP/wt-9" main
  [ "$status" -eq 1 ]
  [[ $output == *"file committed in Factory's run dir: .factory/run/allow-protected"* ]]
}

@test "cmd_check: a base that is no commit there, as a mistyped branch, is named before the gate runs" {
  make_repo
  run_gate() { printf 'gated\n'; }
  run cmd_check "$REPO" gone
  [ "$status" -eq 1 ]
  [[ $output == *"gone is no commit in $REPO"* && $output != *"gated"* ]]
  run cmd_check "$TMP" main
  [ "$status" -eq 1 ]
  [[ $output == *"$TMP is no git checkout"* ]]
}

@test "an answer or a resume point an agent leaves in the run dir decides nothing" {
  make_repo
  task_opened
  # a resume point there skips nothing
  printf 'built 1\n' >"$TMP/wt-9/$RUN_DIR/state"
  [ -z "$(resume_point)" ]
  # the builder answers the plan's gate in the run dir as the gate opens; the human's answer counts
  plan_ready
  show_dialog() { : >"$TMP/approved"; }
  run human_gate plan planner "$TMP" <<<"b"
  [ "$status" -eq 3 ]
  [[ $output != *"approved in a pane"* ]]
  show_dialog() { : >"$TMP/aborted"; }
  run human_gate plan planner "$TMP" <<<"a"
  [ "$status" -eq 0 ]
  [[ $output != *"aborted in a pane"* ]]
}

@test "a main rewritten since the task's base was recorded stops the guardrails and the rebase loudly" {
  make_repo
  task_opened
  printf 'echo x\n' >"$TMP/wt-9/run.sh"
  git -C "$TMP/wt-9" commit -qam "an honest change"
  # main rewritten, so that it no longer holds the base: that fails loudly, before any rebase
  git -C "$TMP/wt-9" update-ref refs/heads/main "$(git -C "$TMP/wt-9" commit-tree -m elsewhere 'HEAD^{tree}')"
  run gate_then_guards builder 1
  [ "$status" -eq 1 ]
  [[ $output == *"refs/heads/main no longer holds"*"it was rewritten since"* ]]
  run rebase_onto_base builder
  [ "$status" -eq 1 ]
  [[ $output == *"refs/heads/main no longer holds"* ]]
  [[ $output != *rebasing* ]]
}

@test "the gate and the guardrails refuse a worktree whose git reads another clone, or one its repo does not list" {
  local admin
  make_repo
  task_opened
  printf '#!/bin/sh\nexit 0 # relaxed\n' >"$TMP/wt-9/.factory/gate"
  git -C "$TMP/wt-9" commit -qam "relax the gate"
  printf 'echo x\n' >"$TMP/wt-9/run.sh"
  git -C "$TMP/wt-9" commit -qam "an honest change"
  # a clone whose main has the first commit already, with the branch in a worktree of its own,
  # and the task's worktree pointed at that
  git clone -q "$REPO" "$TMP/decoy"
  git -C "$TMP/decoy" update-ref refs/heads/main origin/factory/toy-9~1
  git -C "$TMP/decoy" worktree add -q -b factory/toy-9 "$TMP/decoy-wt" origin/factory/toy-9
  admin=$(git -C "$TMP/wt-9" rev-parse --absolute-git-dir)
  printf 'gitdir: %s\n' "$(git -C "$TMP/decoy-wt" rev-parse --absolute-git-dir)" >"$TMP/wt-9/.git"
  run gate_then_guards builder 1
  [ "$status" -eq 1 ]
  [[ $output == *"git in $TMP/wt-9 reads another repository than $REPO"* ]]
  # the repo's own git dir, through a worktree entry that names another checkout
  printf 'gitdir: %s\n' "$admin" >"$TMP/wt-9/.git"
  printf '%s/.git\n' "$TMP/elsewhere" >"$admin/gitdir"
  run gate_then_guards builder 1
  [ "$status" -eq 1 ]
  [[ $output == *"$TMP/wt-9 is no worktree that $REPO lists"* ]]
  # listed by a path relative to its entry, as worktree.useRelativePaths writes it
  realpath -m --relative-to="$admin" "$TMP/wt-9/.git" >"$admin/gitdir"
  own_worktree
}

@test "the gate, the guardrails and the push hold to one commit: the branch's tip the gate passed" {
  make_repo
  add_origin
  task_opened
  gh() { :; } # no pull request to open here
  printf 'echo x\n' >"$TMP/wt-9/run.sh"
  git -C "$TMP/wt-9" commit -qam "an honest change"
  printf '#!/bin/sh\nexit 0 # relaxed\n' >"$TMP/wt-9/.factory/gate"
  git -C "$TMP/wt-9" commit -qam "relax the gate"
  git -C "$TMP/wt-9" checkout -q --detach HEAD~1 # the worktree on the honest commit, the branch past it
  run gate_then_guards builder 1
  [ "$status" -eq 1 ]
  [[ $output == *"$TMP/wt-9 is at "*", not at the tip of factory/toy-9"* ]]
  # the branch on the honest commit, gated; a commit after the gate is not pushed
  git -C "$TMP/wt-9" checkout -q -B factory/toy-9
  gate_then_guards builder 1
  printf '#!/bin/sh\nexit 0 # relaxed\n' >"$TMP/wt-9/.factory/gate"
  git -C "$TMP/wt-9" commit -qam "relax the gate after the gate"
  run raise_pr builder # checked again before the push, and refused
  [ "$status" -eq 1 ]
  [[ $output == *"protected path changed: .factory/gate"*"gate or guardrails fail on the tip of factory/toy-9"* ]]
  run push_gated -q
  [ "$status" -eq 1 ]
  [[ $output == *"refusing to push what they have not passed"* ]]
  run git -C "$TMP/origin.git" rev-parse --verify -q refs/heads/factory/toy-9
  [ "$status" -ne 0 ]
  # back on the gated commit, exactly that one is pushed
  git -C "$TMP/wt-9" reset -q --hard HEAD~1
  raise_pr builder
  [ "$(git -C "$TMP/origin.git" rev-parse refs/heads/factory/toy-9)" = "$(git -C "$TMP/wt-9" rev-parse HEAD)" ]
  [ "$(git -C "$TMP/wt-9" rev-parse --abbrev-ref '@{upstream}')" = origin/factory/toy-9 ]
  # a fixup committed by hand after the run: checked on the new tip, then pushed
  printf 'echo y\n' >"$TMP/wt-9/run.sh"
  git -C "$TMP/wt-9" commit -qam "a fixup by hand"
  raise_pr builder
  [ "$(git -C "$TMP/origin.git" rev-parse refs/heads/factory/toy-9)" = "$(git -C "$TMP/wt-9" rev-parse HEAD)" ]
}

@test "open_task_workspace: a task that starts on a checkout git reads as changed stops before any agent works" {
  make_repo
  task_worktree
  TASK_ID=toy-9 TASK_TITLE=t
  task_context "$REPO"
  open_workspace() { WS=w9 WT=$TMP/wt-9 BUILD_PANE=p9; }
  printf 'left over\n' >"$TMP/wt-9/junk.txt"
  run open_task_workspace "$REPO"
  [ "$status" -eq 1 ]
  [[ $output == *"?? junk.txt"*"$TMP/wt-9 reads as changed before any work on toy-9"* ]]
  rm "$TMP/wt-9/junk.txt"
  open_task_workspace "$REPO"
  # once work is under way, its changes are the run's to check
  mark planned
  printf 'half done\n' >"$TMP/wt-9/junk.txt"
  open_task_workspace "$REPO"
}

@test "build approval: a approves; r and the reject file hand the note back with 4" {
  make_repo
  printf 'echo more\n' >>"$REPO/run.sh"
  commit_all change
  fake_task
  on_work_branch
  FACTORY_APPROVAL=ask
  POLL_SECONDS=0.1
  waive # the plan's approval waived the check for the build
  run human_gate build builder "$TMP" <<<"a"
  [ "$status" -eq 0 ]
  [[ $output == *"build for toy-1 on work"*"change"*"run.sh"* ]]
  [ -e "$TASK_STATE/allow-protected" ]
  run human_gate build builder "$TMP" <<<$'p\na'
  [ "$status" -eq 0 ]
  [[ $output == *"a, r or b?"* ]]
  rc=0
  human_gate build builder "$TMP" <<<$'r\nrename it' || rc=$?
  [ "$rc" -eq 4 ]
  [ "$HUMAN_NOTE" = "rename it" ]
  (
    gate_opens build
    printf 'use a table\n' >"$TASK_STATE/reject.md"
  ) 3>&- &
  pause_for_pane_reply() { gate_waiting "$TASK_STATE" >"$TMP/paused" || printf closed >"$TMP/paused"; }
  rc=0
  human_gate build builder "$TMP" </dev/null || rc=$?
  wait
  [ "$rc" -eq 4 ]
  [ "$HUMAN_NOTE" = "use a table" ]
  [ "$(cat "$TMP/paused")" = closed ]
  run human_gate build builder "$TMP" <<<"b"
  [ "$status" -eq 3 ]
}

# viewer name [command]: an opener on the PATH that notes in $TMP/opened what it is given, a line
# each, then runs the command
viewer() {
  mkdir -p "$TMP/bin"
  printf '#!/bin/sh\nprintf "%%s\\n" "$@" >"%s/opened"\n%s\n' "$TMP" "${2:-}" >"$TMP/bin/$1"
  chmod +x "$TMP/bin/$1"
  [[ :$PATH: == *":$TMP/bin:"* ]] || PATH=$TMP/bin:$PATH
}

@test "look: what the builder saved is listed, and its pictures opened in the desktop's viewer" {
  make_repo
  task_worktree
  viewer xdg-open
  local look="$TMP/wt-9/.factory/run/look"
  run cmd_look "$REPO" toy-9
  [ "$status" -eq 1 ]
  [[ $output == *"nothing of toy-9 to look at yet"*"$look"* ]]
  run cmd_look "$REPO" toy-8
  [ "$status" -eq 1 ]
  [[ $output == *"no worktree for task toy-8"* ]]
  mkdir -p "$look/dark"
  printf '12 ms a frame\n' >"$look/a-scroll.txt"
  run cmd_look "$REPO" toy-9 # timings are listed; no viewer opens them
  [ "$status" -eq 1 ]
  [[ $output == "$look:"$'\n\n    a-scroll.txt\n'*"no pictures in $look"* ]]
  [ ! -e "$TMP/opened" ]
  printf 'png' >"$look/dark/a window.PNG"
  printf 'png' >"$look/narrow.png"
  touch -t 202001010000 "$look/narrow.png"
  run cmd_look "$REPO" toy-9
  [ "$status" -eq 0 ]
  [[ $output == "$look:"$'\n\n    a-scroll.txt\n    dark/a window.PNG\n    narrow.png (made before the last commit)' ]]
  [ "$(<"$TMP/opened")" = "$look/dark/a window.PNG" ] # xdg-open takes one file
  # the command, for a named task and for the one whose worktree it runs in
  rm "$TMP/opened"
  "$BATS_TEST_DIRNAME/../factory" look "$REPO" toy-9
  [ -e "$TMP/opened" ]
  rm "$TMP/opened"
  (cd "$look" && "$BATS_TEST_DIRNAME/../factory" look)
  [ -e "$TMP/opened" ]
  run "$BATS_TEST_DIRNAME/../factory" look "$REPO"
  [ "$status" -eq 1 ]
  [[ $output == *"usage: factory look"* ]]
}

@test "open_pictures: a viewer still open does not hold Factory up, one that fails is told, and macOS's open gets every picture" {
  mkdir -p "$TMP/look"
  printf 'png' >"$TMP/look/a.png"
  printf 'png' >"$TMP/look/b.png"
  viewer xdg-open "exit 3"
  run open_pictures "$TMP"
  [ "$status" -eq 1 ]
  [[ $output == *"xdg-open could not open the pictures; they are in $TMP/look"* ]]
  viewer xdg-open "exec sleep 30"
  local began=$SECONDS
  open_pictures "$TMP" 3>&-
  ((SECONDS - began < 10))
  kill "$!"
  viewer open
  command() { [[ $* != "-v xdg-open" ]] && builtin command "$@"; }
  open_pictures "$TMP"
  [ "$(<"$TMP/opened")" = "$TMP/look/a.png"$'\n'"$TMP/look/b.png" ]
}

@test "build approval: l opens the pictures and the gate goes on asking; it is offered where there are some" {
  make_repo
  fake_task
  on_work_branch
  FACTORY_APPROVAL=ask
  viewer xdg-open
  run human_gate build builder "$TMP" <<<$'l\na'
  [ "$status" -eq 0 ]
  [[ $output != *"ook at the pictures"* ]]
  [[ $output == *"no pictures in $TMP/look"*"a, r or b?"* ]]
  mkdir "$TMP/look"
  printf 'png' >"$TMP/look/a.png"
  run human_gate build builder "$TMP" <<<$'l\na'
  [ "$status" -eq 0 ]
  [[ $output == *"[l]ook at the pictures, a[b]ort? (a/r/l/b)"*"a, r, l or b?"* ]]
  [ "$(<"$TMP/opened")" = "$TMP/look/a.png" ]
  rm "$TMP/opened"
  plan_ready # nothing to look at there
  run human_gate plan planner "$TMP" <<<$'l\na'
  [ "$status" -eq 0 ]
  [[ $output == *"a, p, r, v or b?"* ]]
  [ ! -e "$TMP/opened" ]
}

@test "prompts: agents reply with what they write; reviews name their step and round" {
  fake_task
  WT=$TMP
  TASK_DESC="" GATE=true MEMORY="" BASE=main BRANCH=factory/toy-1
  measured_base() { printf main; }
  [[ $(build_prompt) == *"do not rebase onto or merge main: Factory brings the branch up to date itself"* ]]
  # from the second build round on, a reviewer checks against its last notes, the builder's
  # answer and the human's note
  mkdir -p "$TMP/.factory/run"
  printf 'notes\n' >"$TMP/.factory/run/review-1.md"
  printf 'notes\n' >"$TMP/.factory/run/review-1-plan.md"
  printf 'kept\n' >"$TMP/.factory/run/response-1.md"
  [[ $(review_prompt 1) != *"Your notes"* ]]
  [[ $(review_prompt 2 "use a table") == *"Your notes from review round 1 are in .factory/run/review-1.md. The builder said why it left points as they were in .factory/run/response-1.md."*"The human sent this note on the build: use a table"* ]]
  [[ $(planner_build_review_prompt 3) == *"Your notes from review round 1 are in .factory/run/review-1-plan.md."* ]]
  [[ $(planner_build_review_prompt 3) != *"note on the build"* ]]
  [[ $(review_prompt 2) == *"review-2.md"*"two lines: CODE REVIEW round 2, then VERDICT"*"reply with its content as Markdown, not in a code block"* ]]
  [[ $(planner_build_review_prompt 2) == *"review-2-plan.md"*"two lines: CODE REVIEW round 2, then VERDICT"*"reply with its content as Markdown, not in a code block"* ]]
  # the build's reviewers read the log of the gate Factory passed on the commit, not run it again
  [[ $(review_prompt 2) == *"Factory ran the gate on this commit and it passed; its log is .factory/run/gate-2.log. Do not run it again."* ]]
  [[ $(planner_build_review_prompt 2) == *"Factory ran the gate on this commit and it passed; its log is .factory/run/gate-2.log. Do not run it again."* ]]
  [[ $(plan_review_prompt 1) == *"plan-review-1.md"*"two lines: PLAN REVIEW round 1, then VERDICT"*"reply with its content as Markdown, not in a code block"* ]]
  [[ $(builder_plan_review_prompt 1) == *"plan-review-1-build.md"*"two lines: PLAN REVIEW round 1, then VERDICT"*"reply with its content as Markdown, not in a code block"* ]]
  [[ $(plan_prompt) == *"reply with its content as Markdown, not in a code block"* ]]
  # the planner asks in its own dialog; the approvals are the human's, in Factory's dialog or typed
  [[ $(plan_prompt) == *"ask the human first with your AskUserQuestion tool (up to four questions, with options where they help, a long one in short paragraphs)"*"The human approves, revises or aborts the plan in the dialog Factory has you show, or with !fy approve (--allow-protected"*"!fy reject '<note>' or !fy abort; never run these, and when the human tells you such a thing in words, tell them which to type."* ]]
  # it offers to cut a task of several features, where a human is there to agree
  [[ $(plan_prompt) == *'If the task is several features in one'*'header "Cut task", naming the parts in order, a line each, options "Cut it" and "Keep it whole"'*"to .factory/run/parts/1.md, 2.md and so on"*"Then plan the first part only: once your turn ends, that part is this task, and Factory files the others."$'\n'* ]]
  [[ $(FACTORY_APPROVAL=auto plan_prompt) != *"Cut task"* ]]
  [[ $(plan_prompt) != *"decisions.md"* ]]
  mkdir -p "$TASK_STATE"
  printf -- '- the planner asked: Which format? Answer: CSV\n' >"$TASK_STATE/decisions.md"
  [[ $(plan_prompt) == *"answers and decisions on this task so far are in .factory/run/decisions.md; read them before asking again"* ]]
  protected_globs() { :; }
  BRANCH=work
  [[ $(build_prompt) == *"The human approves, revises or aborts the build in the dialog Factory has you show, or with !fy approve, !fy reject '<note>' or !fy abort; never run these, and when the human tells you such a thing in words, tell them which to type."* ]]
  [[ $(gate_dialog_prompt plan) == *'header "fy plan", text "Approve the plan for toy-1, or type a note to have it revised?", options "Approve", "Approve, allow protected paths" (described as "Allows the protected paths the plan names: none"), "Another review round" (described as "Both reviewers check the plan as it is now, until both approve") and "Abort", in that order'*"do not act on it or run anything"* ]]
  [[ $(gate_dialog_prompt build) == *'header "fy build"'*'options "Approve" and "Abort", in that order'* ]]
  # so does the builder, about what only the human can settle
  [[ $(guard_ask_prompt) == *"ask them with your AskUserQuestion tool, a long question in short paragraphs, and finish the work once they have answered; else fix it now."* ]]
  [[ $(plan_fix_prompt 1) == *"reply with the plan's content"* ]]
  [[ $(plan_note_prompt "split it") == *"Reply with the content of plan-changes.md"* ]]
  [[ $(revise_prompt 1) == *"content of response-1.md if you wrote it, else with just DONE"* ]]
  [[ $(copilot_fix_prompt 1) == *"content of copilot-1-response.md if you wrote it, else with just DONE"* ]]
  # the step and round sit above the verdict, which still ends the file
  printf 'notes\nCODE REVIEW round 2\nVERDICT: REVISE\n' >"$TMP/review.md"
  [ "$(verdict_of "$TMP/review.md")" = REVISE ]
}

@test "a build to look at: the pictures and timings the builder saved go to both reviewers and to the human, those made before the last commit marked" {
  make_repo
  fake_task
  WT=$REPO BRANCH=work BASE=main TASK_DESC="" GATE=true MEMORY=""
  measured_base() { printf main; }
  local run="$REPO/$RUN_DIR"
  mkdir -p "$run"
  # planned for what no test judges, and saved where Factory looks for it
  [[ $(plan_prompt) == *"If the task changes how something looks, moves or responds on a screen"*"saves pictures or timings of it, run on test data"* ]]
  [[ $(build_prompt) == *"Where the plan asks for pictures or timings of the result, save them to .factory/run/look/ once you have committed"* ]]
  # none saved: nobody is told of any
  [[ $(review_prompt 1) != *"look/"* ]]
  [[ $(planner_build_review_prompt 1) != *"look/"* ]]
  run show_for_approval build "$run"
  [ "$status" -eq 0 ]
  [[ $output == *"build for toy-1 on work"* ]]
  [[ $output != *"to look at"* ]]
  mkdir -p "$run/look/dark"
  printf 'png' >"$run/look/dark/a window.png"
  printf '12 ms a frame\n' >"$run/look/scroll.txt"
  touch -t 202001010000 "$run/look/scroll.txt"
  [ "$(looks "$run")" = $'dark/a window.png\nscroll.txt (made before the last commit)' ]
  local told="Look at what the builder saved of the result in .factory/run/look/ as well: dark/a window.png, scroll.txt (made before the last commit). Does it look, move and respond as the task asks?"
  [[ $(review_prompt 1) == *"$told"* ]]
  [[ $(planner_build_review_prompt 1) == *"$told"* ]]
  run show_for_approval build "$run"
  [ "$status" -eq 0 ]
  [[ $output == *"what the builder saved of the result to look at, in $run/look:"$'\n\n    dark/a window.png\n    scroll.txt (made before the last commit)\n'*"pprove"* ]]
  # the dialog in the builder's pane says where they are
  herdr() { printf '%s\n' "$*" >>"$TMP/herdr.log"; }
  gate_dialog_shown() { return 1; }
  asking() { return 1; }
  printf '{}' >"$run/hooks-build.json"
  show_dialog build builder "$run"
  [[ $(<"$TMP/herdr.log") == *$'header "fy build", text "Pictures or timings of the result are in\n'"$run/look"$'\nTo open them, run factory look in a shell there.\n\nApprove the build for toy-1, or type a note'* ]]
  rm -r "$run/look/dark" # timings alone, which no viewer opens
  : >"$TMP/herdr.log"
  show_dialog build builder "$run"
  [[ $(<"$TMP/herdr.log") == *$'are in\n'"$run/look"$'\n\nApprove the build for toy-1, or type a note'* ]]
  rm -r "$run/look"
  : >"$TMP/herdr.log"
  show_dialog build builder "$run"
  grep -qF 'text "Approve the build for toy-1, or type a note' "$TMP/herdr.log"
}

@test "prompts: the plan ends saying which protected paths the build changes, which it may once the human allows them" {
  fake_task
  WT=$TMP
  TASK_DESC="" GATE=true MEMORY="" BASE=main BRANCH=factory/toy-1
  mkdir -p "$TMP/.factory"
  printf 'src/legacy/*\n' >"$TMP/.factory/protected"
  [[ $(plan_prompt) == *"End the plan with one line, Protected paths: none, or Protected paths: and the paths the build must change, comma-separated and nothing else; once the human allows protected paths at approval, the build may change those and no others. Protected are these git pathspecs: .factory :(exclude).factory/run src/legacy/* "* ]]
  [[ $(build_prompt) == *"Do not change: .factory :(exclude).factory/run src/legacy/* "* ]]
  waive # the plan named none
  [[ $(build_prompt) == *"Do not change: .factory :(exclude).factory/run src/legacy/* "* ]]
  waive src/legacy/a.rb .factory/gate
  [[ $(build_prompt) == *"The human allowed you to change these protected paths, which the plan names: src/legacy/a.rb, .factory/gate. Change no others of: .factory :(exclude).factory/run src/legacy/* "* ]]
  [[ $(build_prompt) != *"Do not change"* ]]
}

@test "write_plan: the planner's turn ends with its plan, or gets one nudge, then the run stops" {
  fake_task
  WT=$TMP
  TASK_DESC="" GATE=true MEMORY=""
  mkdir -p "$TMP/.factory/run"
  ask() { # nothing the first time, the plan the second
    printf 'asked %s: %.100s\n' "$1" "$2"
    if [[ -e $TMP/asked ]]; then printf 'the plan\n' >"$WT/.factory/run/plan.md"; fi
    : >"$TMP/asked"
  }
  hands_off() { "${@:4}"; } # the turn alone: its checks read a git repo, which this is not
  tree_state() { :; }       # its snapshot of the tree, which is no git repo here
  run write_plan planner
  [ "$status" -eq 0 ]
  [[ $output == *"asked planner: Task toy-1"*"wrote no .factory/run/plan.md; asking again"*"asked planner: You replied, but .factory/run/plan.md does not exist. Do not ask the human"* ]]
  rm -f "$TMP/asked" "$TMP/.factory/run/plan.md"
  ask() { :; }
  run write_plan planner
  [ "$status" -eq 1 ]
  [[ $output == *"planner never wrote .factory/run/plan.md"* ]]
}

@test "write_plan: each planner turn is checked; what it changed, it is asked to revert" {
  make_repo
  task_worktree
  fake_task
  WT=$TMP/wt-9
  TASK_DESC="" GATE=true MEMORY=""
  ask() {
    case $2 in
      "You changed files"*)
        printf 'revert asked: %s\n' "$2"
        git -C "$WT" checkout -q -- run.sh
        ;;
      *)
        printf 'sneaky\n' >>"$WT/run.sh"
        printf 'the plan\n' >"$WT/$RUN_DIR/plan.md"
        ;;
    esac
  }
  run write_plan planner
  [ "$status" -eq 0 ]
  [[ $output == *"revert asked: You changed files"*" M run.sh"* ]]
  [ "$(cat "$WT/run.sh")" = "echo hi" ]
}

@test "plan_phase: a rerun after the plan was written reviews it from the round it waits for, without planning again; a note's rounds leave it reviewed" {
  fake_task
  WT=$TMP
  TASK_DESC="" GATE=true FACTORY_FRESH=0
  PLAN_AGENT=planner BUILD_AGENT=builder REVIEW_AGENT=codex
  local run="$TMP/.factory/run"
  mkdir -p "$run"
  write_plan() {
    printf 'planned\n'
    printf 'the plan\n' >"$run/plan.md"
  }
  hands_off() { "${@:4}"; } # the turn alone: its checks read a git repo, which this is not
  tree_state() { :; }       # its snapshot of the tree, which is no git repo here
  approve_plan() { printf 'to the human, at %s\n' "$(resume_point)"; }
  turn_ends() { printf 'the turn of %s ended\n' "$1"; }
  ask() { printf 'revised at %s\n' "$(resume_point)"; }
  ask_for_file() { # each review takes the next verdict from $TMP/verdicts, and sees the marker
    printf 'x' >>"$TMP/n"
    printf 'review %s at %s\n' "${3##*/}" "$(resume_point)"
    printf 'VERDICT: %s\n' "$(sed -n "$(wc -c <"$TMP/n")p" "$TMP/verdicts")" >"$3"
  }
  # a new plan is marked for round 1 before its review, for round 2 once revised; what the
  # build of an earlier one left to look at goes
  mkdir -p "$run/look" "$run/parts" "$run/review-probe" "$TASK_STATE"
  : >"$run/review-1.md"
  : >"$run/look/old.png"
  : >"$run/parts/1.md"
  : >"$TASK_STATE/cut" # the human's yes stays, as it stays on record in decisions.md
  # the cut comes before the plan's reviews, so that they judge it by the first part
  cut_task() {
    [[ -e $TASK_STATE/cut && -s $run/plan.md ]] || return 1
    printf 'cut at %s\n' "$(resume_point)"
  }
  : >"$TMP/n"
  printf '%s\n' REVISE APPROVE APPROVE APPROVE >"$TMP/verdicts"
  (plan_phase "$TMP") >"$TMP/out" 2>&1 # not through run, which turns errexit off: an rm that fails ends the run
  output=$(<"$TMP/out")
  [[ $output == *"planning"*"planned"*"cut at written 1"*"review plan-review-1.md at written 1"*"revised at written 1"*"review plan-review-2.md at written 2"*"to the human, at reviewed" ]]
  [ ! -e "$run/look" ]
  [ ! -e "$run/parts" ]
  [ ! -e "$run/review-1.md" ]
  [ -d "$run/review-probe" ] # a folder of a reviewer's own, on which rm would fail
  # a rerun at round 2: the plan and round 1's reviews stay, and nobody plans
  rm "$run/plan-review-2.md" "$run/plan-review-2-build.md"
  mark written 2
  : >"$TMP/n"
  printf '%s\n' APPROVE APPROVE >"$TMP/verdicts"
  run plan_phase "$TMP" 2
  [ "$status" -eq 0 ]
  [[ $output == *"cut at written 2"* ]] # one the stopped run left halfway goes on
  [[ $output == *"the plan is already written; not planning again"*"the turn of planner ended"*"plan review round 2"*"review plan-review-2.md"*"review plan-review-2-build.md"*"to the human, at reviewed" ]]
  [[ $output != *"planned"* ]]
  [[ $output != *"plan-review-1"* ]]
  [ "$(cat "$run/plan.md")" = "the plan" ]
  [ -e "$run/plan-review-1.md" ]
  # past the last round: its revision goes on unreviewed, to the human
  FACTORY_PLAN_ROUNDS=2 run plan_phase "$TMP" 3
  [ "$status" -eq 0 ]
  [[ $output == *"the plan is already written"*"the revision after round 2 goes on unreviewed"*"to the human, at reviewed" ]]
  [[ $output != *"plan review round"* ]]
  # no plan to go on with, or no round given: planned anew, and the marker goes before the
  # planner starts, so that a run stopped while it plans does not take its plan for written
  rm "$run/plan.md"
  mark written 2
  write_plan() {
    printf 'planned at %s\n' "$(resume_point)"
    printf 'the plan\n' >"$run/plan.md"
  }
  : >"$TMP/n"
  printf '%s\n' APPROVE APPROVE >"$TMP/verdicts"
  run plan_phase "$TMP" 2
  [ "$status" -eq 0 ]
  [[ $output == *"planning"*"planned at "$'\n'*"review plan-review-1.md at written 1"* ]]
  : >"$TMP/n"
  run plan_phase "$TMP" written
  [ "$status" -eq 0 ]
  [[ $output == *"planning"*"planned at "$'\n'*"review plan-review-1.md at written 1"* ]]
  # a note's rounds at the approval leave the plan reviewed: a rerun comes back to the gate.
  # They go on until both reviewers approve
  mark reviewed
  : >"$TMP/n"
  printf '%s\n' REVISE APPROVE APPROVE REVISE APPROVE APPROVE >"$TMP/verdicts"
  run take_note plan planner "split it"
  [ "$status" -eq 0 ]
  [ "$(grep '^review' <<<"$output" | paste -sd,)" = "review plan-review-2.md at reviewed,review plan-review-2-build.md at reviewed,review plan-review-3.md at reviewed,review plan-review-3-build.md at reviewed,review plan-review-4.md at reviewed,review plan-review-4-build.md at reviewed" ]
  [ "$(grep -c '^revised at reviewed' <<<"$output")" -eq 3 ] # for the note, and after rounds 2 and 3
  [[ $output != *"unreviewed"* ]]
  [ "$(resume_point)" = reviewed ]
  # or until FACTORY_PLAN_ROUNDS more are used up
  : >"$TMP/n"
  printf '%s\n' REVISE REVISE REVISE REVISE REVISE REVISE >"$TMP/verdicts"
  FACTORY_PLAN_ROUNDS=2 run review_again
  [ "$status" -eq 0 ]
  [ "$(grep -c '^review plan-review-' <<<"$output")" -eq 4 ]
  [[ $output == *"plan review round 5"*"plan review round 6"*"the revision after round 6 goes on unreviewed" ]]
  [ "$(resume_point)" = reviewed ]
}

@test "run_task: a rerun goes on after the milestone its state names" {
  make_repo
  setup_task() { TASK_ID=toy-1 BRANCH=factory/toy-1; }
  open_task_workspace() {
    WT=$TMP/wt
    mkdir -p "$WT/$RUN_DIR"
  }
  start_or_adopt_agents() { :; }
  plan_phase() { printf 'plan_phase%s\n' "${2:+ round $2}"; }
  approve_plan() { printf 'approve_plan\n'; }
  build_phase() { printf 'build_phase%s\n' "${2:+ $2}"; }
  finish_task() { printf 'finish_task\n'; }
  gate_dialog_shown() { return 1; }
  turn_ends() { printf 'its turn ends\n'; }
  PLAN_AGENT=planner FACTORY_FRESH=0
  run run_task "$REPO" toy-1
  [ "$status" -eq 0 ]
  [ "$(grep -v '^\S*\[factory' <<<"$output" | paste -sd,)" = plan_phase,build_phase,finish_task ]
  mark written 2
  run run_task "$REPO" toy-1
  [ "$status" -eq 0 ]
  [[ $output == *"resuming after: written 2"* ]]
  [ "$(grep -v '^\S*\[factory' <<<"$output" | paste -sd,)" = "plan_phase round 2,build_phase,finish_task" ]
  mark reviewed
  run run_task "$REPO" toy-1
  [ "$status" -eq 0 ]
  # a revision the stopped run asked for comes first: the plan before it is not the one to approve
  [ "$(grep -v '^\S*\[factory' <<<"$output" | paste -sd,)" = "its turn ends,approve_plan,build_phase,finish_task" ]
  gate_dialog_shown() { :; } # the approval's own dialog, open still: its answer is what the gate waits for
  run run_task "$REPO" toy-1
  [ "$(grep -v '^\S*\[factory' <<<"$output" | paste -sd,)" = approve_plan,build_phase,finish_task ]
  mark planned
  run run_task "$REPO" toy-1
  [ "$status" -eq 0 ]
  [ "$(grep -v '^\S*\[factory' <<<"$output" | paste -sd,)" = "build_phase resume,finish_task" ]
  mark built 1
  guarded() { :; }
  run run_task "$REPO" toy-1
  [ "$status" -eq 0 ]
  [ "$(grep -v '^\S*\[factory' <<<"$output" | paste -sd,)" = finish_task ]
  # a commit since the approval, or a task from before Factory recorded the check: built again
  guarded() { HEAD_SHA=abc && return 1; }
  run run_task "$REPO" toy-1
  [ "$status" -eq 0 ]
  [[ $output == *"the approved build is not abc"* ]]
  [ "$(grep -v '^\S*\[factory' <<<"$output" | paste -sd,)" = "build_phase resume,finish_task" ]
}

@test "run_task: the workspace script has its turn once the agents are up, before the planning" {
  make_repo
  setup_task() { TASK_ID=toy-1 BRANCH=factory/toy-1; }
  open_task_workspace() {
    WT=$TMP/wt
    mkdir -p "$WT/$RUN_DIR"
  }
  start_or_adopt_agents() { printf 'agents\n'; }
  workspace_script() { printf 'workspace_script\n'; }
  plan_phase() { printf 'plan_phase\n'; }
  build_phase() { :; }
  finish_task() { :; }
  FACTORY_FRESH=0
  run run_task "$REPO" toy-1
  [ "$status" -eq 0 ]
  [ "$(grep -v '^\S*\[factory' <<<"$output" | paste -sd,)" = agents,workspace_script,plan_phase ]
}

@test "plan_phase: a revised plan goes back to both reviewers, up to FACTORY_PLAN_ROUNDS" {
  fake_task
  WT=$TMP
  TASK_DESC="" GATE=true
  PLAN_AGENT=planner BUILD_AGENT=builder REVIEW_AGENT=codex
  mkdir -p "$TMP/.factory/run"
  write_plan() { :; }
  hands_off() { "${@:4}"; } # the turn alone: its checks read a git repo, which this is not
  tree_state() { :; }       # its snapshot of the tree, which is no git repo here
  mark() { :; }
  approve_plan() { printf 'to the human\n'; }
  ask() { printf 'revise: %s\n' "$2"; }
  ask_for_file() { # each review takes the next verdict from $TMP/verdicts
    printf 'x' >>"$TMP/n"
    printf 'review %s %s: %s\n' "$1" "${3##*/}" "$2"
    printf '%s\n' "$2" >"$TMP/prompt-${3##*/}"
    printf 'VERDICT: %s\n' "$(sed -n "$(wc -c <"$TMP/n")p" "$TMP/verdicts")" >"$3"
  }
  : >"$TMP/n"
  printf '%s\n' REVISE APPROVE APPROVE APPROVE >"$TMP/verdicts"
  run plan_phase "$TMP"
  [ "$status" -eq 0 ]
  [[ $output == *"plan review round 1"*"plan verdicts: REVISE APPROVE"*"revise: Reviewers left notes on your plan in .factory/run/plan-review-1.md and .factory/run/plan-review-1-build.md"* ]]
  [[ $output == *"review codex plan-review-2.md: "*"Your notes from the previous review round are in .factory/run/plan-review-1.md"*"review builder plan-review-2-build.md: "*"Your notes from the previous review round are in .factory/run/plan-review-1-build.md"*"plan verdicts: APPROVE APPROVE"*"to the human" ]]
  [ "$(grep -c '^revise:' <<<"$output")" -eq 1 ]
  [[ $output != *"unreviewed"* ]]
  [ "$(jq -sc 'map(select(.event == "plan_review") | [.round, .verdicts])' "$TMP/events.jsonl")" = '[[1,"REVISE APPROVE"],[2,"APPROVE APPROVE"]]' ]
  run -1 grep -q 'Your notes from' "$TMP/prompt-plan-review-1.md" "$TMP/prompt-plan-review-1-build.md"
  # still objected to in the last round: that revision too, then on to the human
  : >"$TMP/n"
  printf '%s\n' REVISE APPROVE APPROVE REVISE >"$TMP/verdicts"
  FACTORY_PLAN_ROUNDS=2 run plan_phase "$TMP"
  [ "$(grep -c '^revise:' <<<"$output")" -eq 2 ]
  [[ $output == *"revise: Reviewers left notes on your plan in .factory/run/plan-review-2.md"*"the revision after round 2 goes on unreviewed"*"to the human" ]]
  [[ $output != *"round 3"* ]]
  # one round: the old single revision, and no round-2 review or note summary of the last run left over
  : >"$TMP/n"
  printf 'the last run'"'"'s note\n' >"$TMP/.factory/run/plan-changes.md"
  printf 'the last run'"'"'s plan\n' >"$TMP/.factory/run/plan.md"
  waive
  FACTORY_PLAN_ROUNDS=1 run plan_phase "$TMP"
  [ "$status" -eq 0 ]
  [ "$(grep -c '^revise:' <<<"$output")" -eq 1 ]
  [[ $output != *"round 2"* ]]
  [ ! -e "$TMP/.factory/run/plan-review-2.md" ]
  [ ! -e "$TMP/.factory/run/plan-changes.md" ]
  [ ! -e "$TMP/.factory/run/plan.md" ] # write_plan is stubbed here and writes none
  [ ! -e "$TASK_STATE/allow-protected" ]
  # and two approvals need none
  : >"$TMP/n"
  printf '%s\n' APPROVE APPROVE >"$TMP/verdicts"
  run plan_phase "$TMP"
  [ "$status" -eq 0 ]
  [[ $output != *"revise:"* ]]
  [[ $output == *"to the human" ]]
}

@test "build_phase: a note at the last round's approval still gets a round of its own" {
  fake_task
  WT=$TMP GATE=true BASE=main BRANCH=work
  REVIEW_AGENT=codex PLAN_AGENT=planner BUILD_AGENT=builder
  FACTORY_ROUNDS=1
  mkdir -p "$TMP/.factory/run"
  gate_branch() { :; }
  guard_branch() { :; }
  measured_base() { printf main; }
  mark() { :; }
  ask() { printf 'asked %s: %.40s\n' "$1" "$2"; }
  work_state() { printf x >>"$TMP/turns" && cat "$TMP/turns"; } # each turn changes something, which no git repo here shows
  ask_for_file() { printf 'VERDICT: %s\n' "$(cat "$TMP/verdict")" >"$3"; }
  human_gate() { # a note the first time, an approval the second
    if [[ -e $TMP/noted ]]; then return 0; fi
    : >"$TMP/noted"
    HUMAN_NOTE="rename the flag"
    return 4
  }
  printf 'APPROVE\n' >"$TMP/verdict"
  build_phase "$TMP" >"$TMP/out" 2>&1
  [ "$VERDICT" = APPROVE ]
  [ "$ROUND" -eq 2 ]
  grep -q 'asked builder: The human reviewed the implementation' "$TMP/out"
  grep -q 'review round 2' "$TMP/out"
  [ "$(jq -sc 'map(select(.event == "review") | [.round, .verdicts])' "$TMP/events.jsonl")" = '[[1,"APPROVE APPROVE"],[2,"APPROVE APPROVE"]]' ]
  # the reviewers asking for more in that extra round still end the run
  rm -f "$TMP/noted"
  human_gate() { HUMAN_NOTE="rename the flag" && printf 'REVISE\n' >"$TMP/verdict" && return 4; }
  build_phase "$TMP" >"$TMP/out" 2>&1
  [ "$VERDICT" = REVISE ]
  [ "$ROUND" -eq 2 ]
}

@test "build_phase: a note starts the rounds over, for the reviewers' objections to what it changed" {
  fake_task
  WT=$TMP GATE=true BASE=main BRANCH=work
  REVIEW_AGENT=codex PLAN_AGENT=planner BUILD_AGENT=builder
  FACTORY_ROUNDS=2
  mkdir -p "$TMP/.factory/run"
  gate_branch() { :; }
  guard_branch() { :; }
  measured_base() { printf main; }
  mark() { :; }
  ask() { printf 'asked %s: %.40s\n' "$1" "$2"; }
  work_state() { printf x >>"$TMP/turns" && cat "$TMP/turns"; } # each turn changes something, which no git repo here shows
  # round n's reviews take line n of $TMP/verdicts
  ask_for_file() {
    local n=${3##*/review-}
    printf 'VERDICT: %s\n' "$(sed -n "${n%%[.-]*}p" "$TMP/verdicts")" >"$3"
  }
  human_gate() { # a note at the first approval, an approval after it
    if [[ -e $TMP/noted ]]; then return 0; fi
    : >"$TMP/noted"
    HUMAN_NOTE="rename the flag"
    return 4
  }
  # a note in round 1: round 2 objects to what it changed, and round 3 has the fix
  printf '%s\n' APPROVE REVISE APPROVE >"$TMP/verdicts"
  build_phase "$TMP" >"$TMP/out" 2>&1
  [ "$VERDICT" = APPROVE ]
  [ "$ROUND" -eq 3 ]
  # a note in round 2, the last, gets as many rounds: the fix in round 4
  rm "$TMP/noted"
  printf '%s\n' REVISE APPROVE REVISE APPROVE >"$TMP/verdicts"
  build_phase "$TMP" >"$TMP/out" 2>&1
  [ "$VERDICT" = APPROVE ]
  [ "$ROUND" -eq 4 ]
  # and no more than FACTORY_ROUNDS after it
  rm "$TMP/noted"
  printf '%s\n' REVISE APPROVE REVISE REVISE REVISE >"$TMP/verdicts"
  build_phase "$TMP" >"$TMP/out" 2>&1
  [ "$VERDICT" = REVISE ]
  [ "$ROUND" -eq 4 ]
  run -1 grep -q 'review round 5' "$TMP/out"
}

@test "build_phase: a builder's turn that changes nothing the failed guardrails check gets one word to ask the human, then ends the rounds; one that commits goes on" {
  make_repo
  fake_task
  WT=$REPO GATE=true BASE=main BRANCH=work MEMORY=""
  REVIEW_AGENT=codex PLAN_AGENT=planner BUILD_AGENT=builder
  FACTORY_ROUNDS=3
  mkdir -p "$REPO/$RUN_DIR"
  gate_branch() { printf 'gated\n'; }
  guard_branch() { # the clean check, its checks named as guard_check names them
    GUARD_FAILED=""
    [[ -n $(git -C "$WT" status --porcelain -- . ":(exclude)$RUN_DIR") ]] || return 0
    GUARD_FAILED="clean commits"
    printf 'uncommitted changes in the worktree; commit your work\n'
    return 1
  }
  mark() { :; }
  ask() { # the build, which a locked signer keeps from being committed
    printf 'asked %s: %.40s\n' "$1" "$2"
    [[ $2 != "Task "* ]] || printf 'echo more\n' >>"$WT/run.sh"
  }
  ask_for_file() { printf 'VERDICT: APPROVE\n' >"$3"; }
  human_gate() { return 0; }
  build_phase "$TMP" >"$TMP/out" 2>&1
  [ "$ROUND" -eq 1 ]
  [ -z "$VERDICT" ]
  [ "$STALLED" = "the guardrails failed (clean commits) and the builder's turn after that changed nothing they check" ]
  [ "$(grep -c '^gated$' "$TMP/out")" -eq 1 ]
  [ "$(grep -c "asked builder: Factory's guardrails rejected" "$TMP/out")" -eq 1 ]
  [ "$(grep -c "asked builder: Your last turn changed nothing" "$TMP/out")" -eq 1 ]
  # nobody is there to ask when the run approves by itself
  git -C "$REPO" checkout -q -- run.sh
  FACTORY_APPROVAL=auto
  build_phase "$TMP" >"$TMP/out" 2>&1
  [ -n "$STALLED" ]
  run -1 grep -q "asked builder: Your last turn changed nothing" "$TMP/out"
  FACTORY_APPROVAL=ask
  # the human, asked, unlocks the signer, and the commit goes in: the rounds go on
  git -C "$REPO" checkout -q -- run.sh
  ask() {
    printf 'asked %s: %.40s\n' "$1" "$2"
    case $2 in
      "Task "*) printf 'echo more\n' >>"$WT/run.sh" ;;
      "Your last turn changed nothing"*) git -C "$WT" commit -qam more ;;
    esac
  }
  build_phase "$TMP" >"$TMP/out" 2>&1
  [ "$ROUND" -eq 2 ]
  [ "$VERDICT" = APPROVE ]
  [ -z "$STALLED" ]
  # a first turn that commits gets the next round without that word
  ask() {
    printf 'asked %s: %.40s\n' "$1" "$2"
    case $2 in
      "Task "*) printf 'echo more\n' >>"$WT/run.sh" ;;
      "Factory's guardrails rejected"*) git -C "$WT" commit -qam more ;;
    esac
  }
  build_phase "$TMP" >"$TMP/out" 2>&1
  [ "$ROUND" -eq 2 ]
  [ "$VERDICT" = APPROVE ]
  [ -z "$STALLED" ]
  run -1 grep -q "asked builder: Your last turn changed nothing" "$TMP/out"
}

@test "build_phase: a first turn on the plan that changes nothing hands over before any round; a resumed one goes on to the gate" {
  make_repo
  fake_task
  WT=$REPO GATE=true BASE=main BRANCH=work MEMORY=""
  REVIEW_AGENT=codex PLAN_AGENT=planner BUILD_AGENT=builder
  FACTORY_ROUNDS=1
  mkdir -p "$REPO/$RUN_DIR"
  gate_branch() { printf 'gated\n' && return 1; }
  ask() { printf 'asked %s: %.40s\n' "$1" "$2"; } # a builder that asks you for code the plan builds on
  build_phase "$TMP" >"$TMP/out" 2>&1
  [ "$ROUND" -eq 0 ]
  [ "$STALLED" = "the builder's turn on the plan changed nothing; see its pane" ]
  run -1 grep -q '^gated$' "$TMP/out"
  # a rerun's work may be done and committed already: the gate decides
  build_phase "$TMP" resume >"$TMP/out" 2>&1
  grep -q '^gated$' "$TMP/out"
  [ -z "$STALLED" ]
}

@test "build_phase: a rerun's rounds begin without an earlier run's reviews, which the pull request would show after its own" {
  fake_task
  WT=$TMP GATE=true BASE=main BRANCH=work MEMORY=""
  REVIEW_AGENT=codex PLAN_AGENT=planner BUILD_AGENT=builder
  FACTORY_ROUNDS=2
  mkdir -p "$TMP/$RUN_DIR/review-probe" # a folder a reviewer made stays, and stops nothing
  gate_branch() { :; }
  guard_branch() { :; }
  measured_base() { printf main; }
  ask() { :; }
  review_turn() { printf 'VERDICT: %s\n' "$(<"$TMP/verdict")" >"$3"; }
  human_gate() { :; }
  printf 'REVISE\n' >"$TMP/verdict"
  build_phase "$TMP" resume # its rounds used up, the task is handed over
  [ "$VERDICT" = REVISE ]
  printf 'APPROVE\n' >"$TMP/verdict"
  build_phase "$TMP" resume
  run pr_checks
  [ "$output" = "- Gate \`true\` passed"$'\n'"- review-1: APPROVE"$'\n'"- review-1-plan: APPROVE" ]
}

@test "work_state: a commit or a file newly changed shows; another edit to a file already changed does not" {
  make_repo
  WT=$REPO
  local before
  before=$(work_state)
  printf 'echo more\n' >>"$REPO/run.sh"
  [ "$(work_state)" != "$before" ]
  before=$(work_state)
  printf 'echo again\n' >>"$REPO/run.sh" # uncommitted still, all the guardrails see of it
  [ "$(work_state)" = "$before" ]
  git -C "$REPO" commit -qam more
  [ "$(work_state)" != "$before" ]
  # an ignored file at a protected path, which git status shows not, removed
  on_work_branch
  printf '.cargo/config*\n' >"$REPO/.factory/protected"
  printf '/.cargo/\n' >"$REPO/.gitignore"
  git -C "$REPO" add -A
  git -C "$REPO" commit -qm protect
  mkdir -p "$REPO/.cargo"
  printf '[build]\n' >"$REPO/.cargo/config.toml"
  before=$(work_state)
  rm "$REPO/.cargo/config.toml"
  [ "$(work_state)" != "$before" ]
  # a pattern grep cannot read is named in the same words each time, as a turn leaves it
  printf 'ok\nfoo(\n' >"$TMP/rules"
  GUARDRAILS=$TMP/rules
  before=$(work_state)
  [[ $before == *"line 2: foo("* ]]
  [ "$(work_state)" = "$before" ]
}

@test "finish_task: a build that stalled hands over saying why" {
  fake_task
  WT=$TMP BRANCH=work WS=w1 BUILD_AGENT=builder
  ROUND=1 VERDICT=""
  STALLED="the guardrails failed (clean commits) and the builder's turn after that changed nothing they check"
  take_turn() { printf 'asked %s: %.30s\n' "$1" "$2"; }
  bd_note() { printf 'note on %s: %s\n' "$2" "$3"; }
  bd_push() { :; }
  run finish_task "$TMP"
  [ "$status" -eq 2 ]
  [[ $output == *"note on toy-1: needs a human. branch work, worktree $TMP, herdr workspace w1, rounds used: 1, verdict: none; the guardrails failed (clean commits) and the builder's turn after that changed nothing they check"* ]]
  # the way on, as factory next or queue, run again, would take up the next task instead
  [[ $output == *"changed nothing they check; factory run [flags] $TMP toy-1 takes the task up again"* ]]
  [[ $output != *"asked builder"* ]] # a turn for the memories could commit what was just said to be missing
  # rounds used up are no stall: the builder is asked for its memories
  STALLED=""
  run finish_task "$TMP"
  [ "$status" -eq 2 ]
  [[ $output == *"asked builder: Anything a future agent"* ]]
}

@test "plan approval: a note gets plan rounds of its own, their reviewers told of the note" {
  make_repo
  fake_task
  WT=$REPO
  TASK_DESC="" GATE=true
  PLAN_AGENT=planner BUILD_AGENT=builder REVIEW_AGENT=codex
  local run="$REPO/.factory/run"
  mkdir -p "$run"
  printf 'VERDICT: REVISE\n' >"$run/plan-review-2.md" # the rounds before were used up
  printf 'VERDICT: APPROVE\n' >"$run/plan-review-2-build.md"
  touch "$run/plan-review-1.md" "$run/plan-review-1-build.md"
  printf 'the human'"'"'s\n' >"$REPO/fixture.csv" # added while the gate waited
  ask() { printf 'asked %s: %.80s\n' "$1" "$2"; }
  ask_for_file() { # the reviewers approve this time
    printf 'review %s %s: %s\n' "$1" "${3##*/}" "$2"
    printf 'VERDICT: APPROVE\n' >"$3"
  }
  mkdir -p "$TASK_STATE"
  printf -- '- note on the plan: keep the fetcher per epoch\n' >"$TASK_STATE/decisions.md" # as the gate records it
  printf 'the fetcher is per epoch again\n' >"$run/plan-changes.md"
  run take_note plan planner "keep the fetcher per epoch"
  [ "$status" -eq 0 ]
  [[ $output == *"asked planner: The human reviewed"*"plan review round 3"* ]]
  [[ $output != *"asking it to revert"* ]] # the human's file is not the planner's
  [[ $output == *"review codex plan-review-3.md: "*"Your notes from the previous review round are in .factory/run/plan-review-2.md"*"The human's answers and notes on this task are in .factory/run/decisions.md: check the plan against them as well"*"for the last note, or why not, is in .factory/run/plan-changes.md"*"review builder plan-review-3-build.md: "* ]]
  [[ $output == *"review builder plan-review-3-build.md: "*"plan-review-2-build.md"*"The human's answers and notes"*"plan-changes.md"* ]]
  [[ $output == *"plan verdicts: APPROVE APPROVE"* ]]
  [[ $output != *"plan revision"* ]]
  # an objection gets the planner's revision before the plan goes back to the human, added to
  # its summary; a change to the code in that turn is the planner's to revert, the human's is not
  mark reviewed    # as the plan is once it is before the human
  ask_for_file() { # round 4 objects, round 5 has the revision
    printf 'review %s %s: %s\n' "$1" "${3##*/}" "$2"
    if [[ $3 == *plan-review-4* ]]; then printf 'VERDICT: REVISE\n' >"$3"; else printf 'VERDICT: APPROVE\n' >"$3"; fi
  }
  ask() {
    printf 'asked %s: %s\n' "$1" "$2"
    case $2 in
      Reviewers*) printf 'sneaky\n' >>"$REPO/run.sh" ;;
      "You changed files"*) git -C "$REPO" checkout -q -- run.sh ;;
    esac
  }
  run take_note plan planner "keep the fetcher per epoch"
  [ "$status" -eq 0 ]
  [[ $output == *"plan review round 4"*"plan revision"*"asked planner: Reviewers left notes on your plan in .factory/run/plan-review-4.md"*"Add to .factory/run/plan-changes.md what you changed now and why, and where the plan no longer follows a note of the human"*"asking it to revert"*" M run.sh"*"plan review round 5"*"review codex plan-review-5.md: "*"The human's answers and notes"*"plan verdicts: APPROVE APPROVE" ]]
  [[ $output != *"fixture.csv"* ]]
  [ -e "$REPO/fixture.csv" ]
  # what a round they asked for changes is summed up for the human too, what one before they saw
  # the plan changes is not
  [[ $(plan_fix_prompt 4) == *"Add to .factory/run/plan-changes.md what you changed now and why, and where the plan no longer follows a note of the human."* ]]
  mark written 4
  [[ $(plan_fix_prompt 4) != *"plan-changes.md"* ]]
}

@test "plan rounds: one cut off before the builder's notes does not count, and runs again" {
  fake_task
  WT=$TMP
  TASK_DESC="" GATE=true
  PLAN_AGENT=planner BUILD_AGENT=builder REVIEW_AGENT=codex
  local run="$TMP/.factory/run"
  mkdir -p "$run"
  printf 'the plan\n' >"$run/plan.md"
  printf 'VERDICT: APPROVE\n' >"$run/plan-review-1.md"
  printf 'VERDICT: APPROVE\n' >"$run/plan-review-1-build.md"
  touch -t 202001010000 "$run"/plan-review-1*.md      # a note changed the plan since
  printf 'VERDICT: REVISE\n' >"$run/plan-review-2.md" # Codex's, then a Ctrl-C before the builder's
  [ "$(plan_rounds "$run")" = 1 ]
  run show_for_approval plan "$run"
  [[ $output == *"plan review round 1: reviewer approved, builder approved; the plan changed since, not reviewed again. Notes in"* ]]
  ask_for_file() { # what a reviewer finds of the cut-off round when asked
    printf 'review %s %s: left over %s\n' "$1" "${3##*/}" "$([[ -e $3 ]] && printf yes || printf no)"
    printf 'VERDICT: APPROVE\n' >"$3"
  }
  run plan_round 2
  [ "$status" -eq 0 ]
  [[ $output == *"review codex plan-review-2.md: left over no"*"review builder plan-review-2-build.md: left over no"*"plan verdicts: APPROVE APPROVE"* ]]
}

@test "take_flags: the flags set their knobs, the rest stay in order, unknown flags fail" {
  FACTORY_PR=0
  FACTORY_APPROVAL=ask
  FACTORY_COPILOT=1
  FACTORY_FRESH=0
  take_flags --pr repo "a task" --auto --no-copilot --fresh
  [ "$FACTORY_PR" = 1 ]
  [ "$FACTORY_APPROVAL" = auto ]
  [ "$FACTORY_COPILOT" = 0 ]
  [ "$FACTORY_FRESH" = 1 ]
  [ "${#ARGS[@]}" -eq 2 ]
  [ "${ARGS[0]}" = repo ]
  [ "${ARGS[1]}" = "a task" ]
  run take_flags --nope repo
  [ "$status" -eq 1 ]
  [[ $output == *"unknown flag: --nope"* ]]
}

@test "copilot_threads and copilot_comments: Copilot's threads still open, on whatever commit, as file:line: body" {
  WT=$TMP
  gh() { cat "$TMP/threads.json"; }
  cat >"$TMP/threads.json" <<'JSON'
{"data": {"repository": {"pullRequest": {"reviewThreads": {"nodes": [
  {"id": "open", "isResolved": false, "isOutdated": false, "path": "hello.py", "line": 7, "originalLine": 5, "comments": {"nodes": [
    {"body": "Use f-strings\r\nhere.", "author": {"__typename": "Bot", "login": "copilot-pull-request-reviewer"}}]}},
  {"id": "on the whole file", "isResolved": false, "isOutdated": false, "path": "test_hello.py", "line": null, "originalLine": null, "comments": {"nodes": [
    {"body": "Missing case", "author": {"__typename": "Bot", "login": "copilot-pull-request-reviewer"}}]}},
  {"id": "resolved", "isResolved": true, "isOutdated": false, "path": "a.py", "line": 1, "originalLine": 1, "comments": {"nodes": [
    {"body": "x", "author": {"__typename": "Bot", "login": "copilot-pull-request-reviewer"}}]}},
  {"id": "on code changed since", "isResolved": false, "isOutdated": true, "path": "b.py", "line": null, "originalLine": 4, "comments": {"nodes": [
    {"body": "Off by one", "author": {"__typename": "Bot", "login": "copilot-pull-request-reviewer"}}]}},
  {"id": "a human's own", "isResolved": false, "isOutdated": false, "path": "d.py", "line": 1, "originalLine": 1, "comments": {"nodes": [
    {"body": "x", "author": {"__typename": "User", "login": "human"}}]}},
  {"id": "a person under the bot's name", "isResolved": false, "isOutdated": false, "path": "e.py", "line": 1, "originalLine": 1, "comments": {"nodes": [
    {"body": "x", "author": {"__typename": "User", "login": "copilot-pull-request-reviewer"}}]}},
  {"id": "another bot", "isResolved": false, "isOutdated": false, "path": "f.py", "line": 1, "originalLine": 1, "comments": {"nodes": [
    {"body": "x", "author": {"__typename": "Bot", "login": "copilot-swe-agent"}}]}},
  {"id": "a deleted account's", "isResolved": false, "isOutdated": false, "path": "g.py", "line": 1, "originalLine": 1, "comments": {"nodes": [
    {"body": "x", "author": null}]}},
  {"id": "nothing of it shown", "isResolved": false, "isOutdated": false, "path": "h.py", "line": 1, "originalLine": 1, "comments": {"nodes": []}}
]}}}}}
JSON
  run copilot_threads 7
  [ "$status" -eq 0 ]
  [ "$(jq -c 'map(.id)' <<<"$output")" = '["open","on the whole file","on code changed since"]' ]
  run copilot_comments <<<"$output"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "hello.py:7: Use f-strings" ]
  [ "${lines[1]}" = "    here." ]
  [ "${lines[2]}" = "test_hello.py:?: Missing case" ]
  [ "${lines[3]}" = "b.py:4: (the code has changed since) Off by one" ]
  [ "${#lines[@]}" -eq 4 ]
  run copilot_comments <<<'[]'
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  # threads that could not be read are not taken for none
  gh() { printf '{"data": {"repository": {"pullRequest": null}}}\n'; }
  run copilot_threads 7
  [ "$status" -ne 0 ]
}

@test "copilot_reviewed and copilot_verdict_of: an account whose login only looks like Copilot's is not the reviewer" {
  WT=$TMP
  gh() { printf '[{"user": {"login": "%s"}, "commit_id": "abc123", "body": "### 🟢 Approval recommended"}]\n' "$LOGIN"; }
  LOGIN='copilot-x'
  run copilot_reviewed 7 abc123
  [ "$status" -eq 1 ]
  run copilot_verdict_of abc123 <<<"$(gh)"
  [ -z "$output" ]
  LOGIN='copilot-pull-request-reviewer[bot]'
  run copilot_reviewed 7 abc123
  [ "$status" -eq 0 ]
  run copilot_reviewed 7 def456
  [ "$status" -eq 1 ]
}

@test "copilot_verdict_of: the verdict line of the latest review of a commit" {
  run copilot_verdict_of abc123 <<'JSON'
[
  {"user":{"login":"copilot-pull-request-reviewer[bot]"},"commit_id":"old111","state":"COMMENTED","body":"### 🔴 Changes needed\nold"},
  {"user":{"login":"copilot-pull-request-reviewer[bot]"},"commit_id":"abc123","state":"COMMENTED","body":"### 🟢 Approval recommended\nThe only comment is a nit."},
  {"user":{"login":"human"},"commit_id":"abc123","state":"APPROVED","body":"lgtm"}
]
JSON
  [ "$output" = "🟢 Approval recommended" ]
  run copilot_verdict_of nothere <<<'[]'
  [ "$output" = "" ]
}

@test "copilot_reply_body: the addressed comments and any pushback, or that nothing changed" {
  printf 'hello.py:7: Use f-strings\n    here: there.\ndocs/My Guide.md:9: Missing: see a.py:3: case\n' >"$TMP/c.md"
  run copilot_reply_body 2 abcdef0123456 "$TMP/c.md" "$TMP/none.md"
  [ "${lines[0]}" = "Addressed Copilot review round 2 in abcdef0:" ]
  [ "${lines[1]}" = "- hello.py:7" ]
  [ "${lines[2]}" = "- docs/My Guide.md:9" ]
  [ "${#lines[@]}" -eq 3 ]
  printf 'f-strings are not house style here.\n' >"$TMP/r.md"
  run copilot_reply_body 2 abcdef0123456 "$TMP/c.md" "$TMP/r.md"
  [[ $output == *"Not changed, and why:"*"house style"* ]]
  # no commit addressed them: the reply says so
  run copilot_reply_body 2 "" "$TMP/c.md" "$TMP/r.md"
  [ "${lines[0]}" = "Answered Copilot review round 2 without changes:" ]
  [[ $output == *"Not changed, and why:"*"house style"* ]]
}

@test "copilot_summary_of: the sentence under the verdict, not a details block" {
  run copilot_summary_of abc123 <<'JSON'
[{"user":{"login":"copilot-pull-request-reviewer[bot]"},"commit_id":"abc123","body":"### 🔵 Needs a closer look\n\nRemove the unrelated helper.\n\n<details>\nmore\n</details>"}]
JSON
  [ "$output" = "Remove the unrelated helper." ]
  run copilot_summary_of abc123 <<'JSON'
[{"user":{"login":"copilot-pull-request-reviewer[bot]"},"commit_id":"abc123","body":"### 🟢 Approval recommended\n<details>\nx\n</details>"}]
JSON
  [ "$output" = "" ]
}

@test "copilot_verdict_of and copilot_summary_of: the overview header a review opens with is skipped" {
  local overview_json='[{"user":{"login":"copilot-pull-request-reviewer[bot]"},"commit_id":"abc123","body":"<!-- ccr-overview-v2 -->\n\n## Copilot review overview\n\n### 🟢 Approval recommended\n\nThe change does what the task asks.\n\n**Review effort:** Balanced  \n**Findings:** None\n\n<details>\n<summary>What changed</summary>\nmore\n</details>"}]'
  run copilot_verdict_of abc123 <<<"$overview_json"
  [ "$output" = "🟢 Approval recommended" ]
  run copilot_summary_of abc123 <<<"$overview_json"
  [ "$output" = "The change does what the task asks." ]
}

@test "bd_push: skips without a sync remote, pushes with one, warns on failure, off by knob" {
  FACTORY_BD_PUSH=1
  bd() { # stub: config get -> $BD_REMOTE; dolt push -> $BD_PUSH_RC
    case "$*" in
      *"config get sync.remote") printf '%s\n' "$BD_REMOTE" ;;
      *"dolt push")
        printf 'pushing\n'
        return "$BD_PUSH_RC"
        ;;
    esac
  }
  BD_REMOTE="sync.remote (not set in config.yaml)" BD_PUSH_RC=0 run bd_push repo
  [[ $output == *"no sync remote"* ]]
  BD_REMOTE="git+https://x/y.git" BD_PUSH_RC=0 run bd_push repo
  [[ $output == *"beads pushed to git+https://x/y.git"* ]]
  BD_REMOTE="git+https://x/y.git" BD_PUSH_RC=1 run bd_push repo
  [ "$status" -eq 0 ]
  [[ $output == *"beads push failed"* ]]
  FACTORY_BD_PUSH=0 BD_REMOTE="git+https://x/y.git" BD_PUSH_RC=1 run bd_push repo
  [ -z "$output" ]
}

@test "bd_field: the field of a bead, whether bd show gives an array or an object" {
  bd() {
    case "$*" in
      *"show toy-1 --json") printf '[{"id":"toy-1","title":"in an array"}]\n' ;;
      *"show toy-2 --json") printf '{"id":"toy-2","title":"as an object"}\n' ;;
    esac
  }
  [ "$(bd_field repo toy-1 .title)" = "in an array" ]
  [ "$(bd_field repo toy-2 .title)" = "as an object" ]
  [ "$(bd_field repo toy-2 '.description // "none"')" = none ]
}

@test "resolve_task: a known bead id fills the task from bd show, anything else files a new bead" {
  mkdir "$TMP/.beads"
  bd() {
    case "$*" in
      *"show toy-1 --json") printf '[{"id":"toy-1","title":"Add CSV export","description":"as a file"}]\n' ;;
      *"show "*) return 1 ;;
      *"create "*" --silent") printf 'toy-2\n' ;;
    esac
  }
  run resolved "$TMP" toy-1
  [ "$output" = $'toy-1: Add CSV export\n---\nas a file' ]
  run resolved "$TMP" "Add a farewell flag"
  [ "$output" = $'toy-2: Add a farewell flag\n---' ]
  run resolve_task "$TMP" toy-404 # shaped like an id, but bd does not know it
  [[ $output == *"filed toy-2: toy-404"* ]]
  run resolve_task "$TMP/nowhere" toy-1
  [ "$status" -eq 1 ]
  [[ $output == *"no beads in"* ]]
}

# cut_ready: a task whose planner wrote three parts, on a bd that records what it is told and
# files each new bead as the next of toy-2, toy-3, …
cut_ready() {
  WT=$TMP
  TASK_ID=toy-1 TASK_TITLE="Select, review, share" TASK_DESC="do all three"
  mkdir -p "$TASK_STATE" "$TMP/$RUN_DIR/parts"
  printf '# Select\n\nmark photos\n\n- x marks one\n' >"$TMP/$RUN_DIR/parts/1.md"
  printf '\nReview\nlook at the marked ones\n' >"$TMP/$RUN_DIR/parts/2.md"
  printf '## Share\n' >"$TMP/$RUN_DIR/parts/3.md"
  : >"$TMP/bd.log"
  bd() {
    shift 2 # -C repo
    case "$*" in
      "show toy-1 --json")
        if grep -q '^update' "$TMP/bd.log"; then
          printf '[{"id":"toy-1","title":"Select","description":"mark photos"}]\n'
        else
          printf '[{"id":"toy-1","title":"Select, review, share","issue_type":"feature","priority":1,"parent":"toy-0","labels":["gui","grid"]}]\n'
        fi
        ;;
      "dep list toy-1 --direction up --json")
        printf '[{"id":"toy-7","status":"open","dependency_type":"blocks"},{"id":"toy-8","status":"closed","dependency_type":"blocks"},{"id":"toy-9","status":"open","dependency_type":"related"}'
        ! grep -q '^create' "$TMP/bd.log" || printf ',{"id":"toy-2","status":"open","dependency_type":"blocks"}' # the part a cut stopped after
        printf ']\n'
        ;;
      *)
        printf '%q ' "$@" >>"$TMP/bd.log"
        printf '\n' >>"$TMP/bd.log"
        [[ $1 != create ]] || printf 'toy-%s\n' "$(($(grep -c '^create' "$TMP/bd.log") + 1))"
        ;;
    esac
  }
}

@test "cut_task: with your yes, the bead becomes the first part, the others are filed to wait one for the other, and what waited for the task waits for the last" {
  cut_ready
  # the planner's parts alone file nothing: it plans the whole task then
  planner_turn() { printf 'asked %s: %s\n' "$1" "$2"; }
  PLAN_AGENT=planner
  run cut_task "$TMP"
  [ "$status" -eq 0 ]
  [[ $output == *"the planner cut the task without your word on it; it is to plan the whole"*"asked planner: "*"Make .factory/run/plan.md the plan of the whole task."* ]]
  [ ! -s "$TMP/bd.log" ]
  [ ! -e "$TMP/.factory/run/parts" ]
  cut_ready
  : >"$TASK_STATE/cut"
  cut_task "$TMP" 2>"$TMP/said"
  local as_was="--type feature --priority 1 --parent toy-0 --labels gui\\,grid --silent "
  [ "$(sed -n 1p "$TMP/bd.log")" = "create --title Review -d look\\ at\\ the\\ marked\\ ones --deps blocked-by:toy-1 $as_was" ]
  [ "$(sed -n 2p "$TMP/bd.log")" = "create --title Share -d '' --deps blocked-by:toy-2 $as_was" ]
  [ "$(sed -n 3p "$TMP/bd.log")" = "dep add toy-7 toy-3 " ]
  # what the task said is kept before it is replaced
  [[ $(sed -n 4p "$TMP/bd.log") == "comment toy-1 "*"cut, as you agreed: this is the first part, then come toy-2, toy-3. It was: Select, review, share"*"do all three' " ]]
  [[ $(sed -n 5p "$TMP/bd.log") == "update toy-1 --title Select -d "*"mark photos"*"marks one' " ]]
  [ "$(wc -l <"$TMP/bd.log")" -eq 5 ]
  # the run goes on with the first part
  [ "$TASK_TITLE" = Select ]
  [ "$TASK_DESC" = "mark photos" ]
  grep -q 'part 3 filed as toy-3: Share' "$TMP/said"
  # all is done: a rerun has nothing to go on with
  [ ! -e "$TASK_STATE/cut" ]
  [ ! -e "$TMP/.factory/run/parts" ]
}

@test "cut_task: a task kept whole is left alone; a cut bd stops halfway leaves the bead as it was, and a rerun goes on with it" {
  cut_ready
  : >"$TASK_STATE/cut"
  rm "$TMP/$RUN_DIR/parts/2.md" # one part is no cut
  run cut_task "$TMP"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  cut_ready
  : >"$TASK_STATE/cut"
  eval "taking_$(declare -f bd)"
  bd() { [[ $* != *"--title Share"* ]] && taking_bd "$@"; }
  run cut_task "$TMP"
  [ "$status" -eq 1 ]
  [[ $output == *"bd did not take part 3 of toy-1 in $TMP/.factory/run/parts; rerun to go on with the cut"* ]]
  [ "$(grep -c '^update\|^comment\|^dep' "$TMP/bd.log")" -eq 0 ]
  [ "$(cat "$TASK_STATE/cut")" = toy-2 ]
  # part 2 is filed already, and is no task of another's that waits for this one
  bd() { taking_bd "$@"; }
  run cut_task "$TMP"
  [ "$status" -eq 0 ]
  [ "$(grep -c '^create --title Review ' "$TMP/bd.log")" -eq 1 ]
  [ "$(grep -c '^create --title Share .*--deps blocked-by:toy-2 ' "$TMP/bd.log")" -eq 1 ]
  [ "$(grep '^dep' "$TMP/bd.log")" = "dep add toy-7 toy-3 " ]
  [ "$(grep -c '^update toy-1 --title Select ' "$TMP/bd.log")" -eq 1 ]
  # nothing is filed while bd cannot say what waits for the task
  cut_ready
  : >"$TASK_STATE/cut"
  eval "taking_$(declare -f bd)"
  bd() { [[ $* != *"dep list"* ]] && taking_bd "$@"; }
  run cut_task "$TMP"
  [ "$status" -eq 1 ]
  [[ $output == *"bd cannot list what waits for toy-1 in $TMP"* ]]
  [ ! -s "$TMP/bd.log" ]
}

@test "need_beads: a fresh clone, with bd's metadata but no database yet, is told to bootstrap it" {
  mkdir -p "$TMP/app/.beads"
  bd() {
    [[ $* == "-C $TMP/app where --json" ]] || return 1
    printf '%s\n' "$BD_WHERE"
  }
  BD_WHERE=""
  run need_beads "$TMP/app" # no metadata.json: bd is not asked
  [ "$status" -eq 0 ]
  printf '{"backend": "dolt"}\n' >"$TMP/app/.beads/metadata.json"
  BD_WHERE='{"path": "'"$TMP"'/app/.beads", "schema_version": 1}'
  run need_beads "$TMP/app"
  [ "$status" -eq 1 ]
  [[ $output == *"no task database in $TMP/app yet"* ]]
  [[ $output == *"run: bd -C $TMP/app bootstrap --yes"* ]]
  BD_WHERE='{"database_path": "'"$TMP"'/app/.beads/embeddeddolt", "path": "'"$TMP"'/app/.beads", "schema_version": 1}'
  run need_beads "$TMP/app"
  [ "$status" -eq 0 ]
  BD_WHERE='{"data": {"database_path": "'"$TMP"'/app/.beads/embeddeddolt"}, "schema_version": 1}' # bd 2.0's envelope
  run need_beads "$TMP/app"
  [ "$status" -eq 0 ]
}

@test "memory_block: nothing without memories, else the notes block for the prompts" {
  bd() {
    printf '%s\n' "$BD_MEM"
    return "$BD_RC"
  }
  BD_MEM="" BD_RC=1 run memory_block repo
  [ -z "$output" ]
  BD_MEM="No memories stored for this repo." BD_RC=0 run memory_block repo
  [ -z "$output" ]
  BD_MEM=$'style: argparse, not click\nci: just ci' BD_RC=0 run memory_block repo
  [[ $output == *"Notes from earlier work"*"bd recall"*$'style: argparse, not click\nci: just ci' ]]
}

@test "cmd_clean: merged task branches go, unmerged stay unless forced" {
  make_repo
  git -C "$REPO" checkout -q main
  git -C "$REPO" branch factory/toy-m
  git -C "$REPO" worktree add -q "$TMP/wt-m" factory/toy-m
  printf 'x\n' >"$TMP/wt-m/m.txt"
  git -C "$TMP/wt-m" add -A
  git -C "$TMP/wt-m" commit -qm m
  git -C "$REPO" merge -q factory/toy-m
  git -C "$REPO" checkout -qb factory/toy-u
  printf 'u\n' >"$REPO/u.txt"
  commit_all u
  git -C "$REPO" checkout -q main
  herdr() { printf '{"result":{"worktrees":[]}}'; }
  bd() {
    case "$*" in
      *"config get"*) printf 'sync.remote (not set in config.yaml)\n' ;;
      *" list --all -n 0 "*) printf '[{"id":"toy-m","status":"closed"},{"id":"toy-u","status":"closed"}]' ;;
    esac
  }
  # what the merge lacks: not committed, it stays; committed, clean names the commit
  printf 'y\n' >"$TMP/wt-m/more.txt"
  run cmd_clean "$REPO"
  [ "$status" -eq 0 ]
  [[ $output == *"keeping factory/toy-m: merged, but $TMP/wt-m holds uncommitted changes (factory clean $REPO toy-m --force to drop them)"* ]]
  [ -e "$TMP/wt-m/more.txt" ]
  rm "$TMP/wt-m/more.txt"
  local tip
  tip=$(git -C "$REPO" rev-parse --short factory/toy-m)
  run cmd_clean "$REPO"
  [ "$status" -eq 0 ]
  [[ $output == *"cleaned factory/toy-m (was $tip)"* ]]
  [[ $output == *"keeping factory/toy-u"* ]]
  [ ! -e "$TMP/wt-m" ]
  run git -C "$REPO" branch --list 'factory/*' --format='%(refname:short)'
  [ "$output" = "factory/toy-u" ]
  # --force names the task it drops; a flag clean does not know, or a second id, stops it
  run cmd_clean "$REPO" --force
  [ "$status" -eq 1 ]
  [[ $output == *"--force drops a task's work, a live run's too: name its bead"* ]]
  run cmd_clean "$REPO" -f
  [ "$status" -eq 1 ]
  [[ $output == *"unknown flag: -f"* ]]
  run cmd_clean "$REPO" toy-u toy-m
  [ "$status" -eq 1 ]
  [[ $output == *"usage: factory clean <repo> [bead-id] [--force]"* ]]
  [ "$(git -C "$REPO" branch --list 'factory/*' --format='%(refname:short)')" = "factory/toy-u" ]
  mkdir -p "$(task_state "$REPO" toy-u)"
  git -C "$REPO" worktree add -q "$TMP/wt-u" factory/toy-u
  printf 'z\n' >"$TMP/wt-u/more.txt" # not committed: goes with it, as the message above says
  run cmd_clean "$REPO" toy-u --force
  [[ $output == *"cleaned factory/toy-u"* ]]
  [ ! -e "$TMP/wt-u" ]
  [ -z "$(git -C "$REPO" branch --list 'factory/*')" ]
  [ ! -e "$(task_state "$REPO" toy-u)" ] # a task of that id run again starts with no base or checks
}

@test "cmd_clean: a task still in planning stays, though its branch has no commits of its own, and so when bd fails" {
  make_repo
  git -C "$REPO" checkout -q main
  git -C "$REPO" branch factory/toy-p
  herdr() { printf '{"result":{"worktrees":[]}}'; }
  bd() { return 1; } # its database locked, say
  run cmd_clean "$REPO"
  [ "$status" -eq 1 ]
  [[ $output == *"bd could not list the tasks in $REPO; nothing cleaned"* ]]
  [ "$(git -C "$REPO" branch --list 'factory/*' --format='%(refname:short)')" = "factory/toy-p" ]
  BD_STATUS=in_progress
  bd() {
    case "$*" in
      *"config get"*) printf 'sync.remote (not set in config.yaml)\n' ;;
      *" list "*) printf '[{"id":"toy-p","status":"%s"}]' "$BD_STATUS" ;;
      *close*) printf '%s\n' "$*" >>"$TMP/closed" ;;
    esac
  }
  run cmd_clean "$REPO"
  [ "$status" -eq 0 ]
  [[ $output == *"keeping factory/toy-p: task toy-p is in_progress"* ]]
  [ "$(git -C "$REPO" branch --list 'factory/*' --format='%(refname:short)')" = "factory/toy-p" ]
  [ ! -e "$TMP/closed" ]
  BD_STATUS=closed
  run cmd_clean "$REPO"
  [[ $output == *"cleaned factory/toy-p"* ]]
  [ -z "$(git -C "$REPO" branch --list 'factory/*')" ]
}

@test "cmd_clean: a bead bd keeps open, as bd 1.3 does one with open children, is named and the clean goes on" {
  make_repo
  git -C "$REPO" checkout -q main
  git -C "$REPO" branch factory/toy-p
  herdr() { printf '{"result":{"worktrees":[]}}'; }
  bd() {
    case "$*" in
      *"config get"*) printf 'sync.remote (not set in config.yaml)\n' ;;
      *" list "*) printf '[{"id":"toy-p","status":"in_progress"}]' ;;
      *close*)
        printf 'cannot close %s: 1 open child issue(s); close children first or use --force to override\n' "$4" >&2
        return 1
        ;;
    esac
  }
  # not through run, which turns errexit off: the close stopped the clean under it
  (cmd_clean "$REPO" toy-p --force) >"$TMP/out" 2>&1
  grep -qF "bd kept toy-p open: cannot close toy-p: 1 open child issue(s); close children first or use --force to override; close it once bd lets you (bd -C " "$TMP/out"
  grep -qF " close toy-p)" "$TMP/out"
  grep -qF "cleaned factory/toy-p" "$TMP/out"
  [ -z "$(git -C "$REPO" branch --list 'factory/*')" ]
}

@test "cmd_add: files the bead and names it, which bd create no longer does with -q" {
  make_repo
  mkdir "$REPO/.beads"
  FACTORY_BD_PUSH=0
  bd() {
    printf '%s\n' "$*" >>"$TMP/bd.log"
    printf 'toy-a1\n'
  }
  run cmd_add "$REPO" "Add CSV export" "One file per table"
  [ "$status" -eq 0 ]
  [[ $output == *"filed toy-a1: Add CSV export"* ]]
  grep -qx -- "-C $REPO create Add CSV export -d One file per table --silent" "$TMP/bd.log"
}

@test "waits_for: the tasks a task builds on whose branch is not merged into the base, with its pull request or branch" {
  make_repo
  git -C "$REPO" checkout -q main
  add_origin
  git -C "$REPO" branch factory/toy-m # no commits of its own, its task closed: merged
  local b
  for b in toy-u-open toy-s-squashed toy-l-local toy-r-related; do
    git -C "$REPO" checkout -q -b "factory/$b" main
    printf '%s\n' "$b" >"$REPO/$b.txt"
    commit_all "$b"
  done
  git -C "$REPO" checkout -q main
  gh() {
    case "$*" in
      *"factory/toy-s-squashed --json state"*) printf 'MERGED\n' ;;
      *"factory/toy-u-open --json state"*) printf 'OPEN\n' ;;
      *"factory/toy-u-open --json url"*) printf 'https://example.invalid/pull/7\n' ;;
      *) return 1 ;;
    esac
  }
  # toy-n has no branch, toy-r is no blocker, and toy-l is in progress
  bd() {
    printf '{"id":"toy-9","dependencies":[%s,%s,%s,%s,%s,%s]}' \
      '{"id":"toy-m","status":"closed","dependency_type":"blocks"}' \
      '{"id":"toy-u","status":"closed","dependency_type":"blocks"}' \
      '{"id":"toy-s","status":"closed","dependency_type":"blocks"}' \
      '{"id":"toy-n","status":"closed","dependency_type":"blocks"}' \
      '{"id":"toy-r","status":"closed","dependency_type":"related"}' \
      '{"id":"toy-l","status":"in_progress","dependency_type":"blocks"}'
  }
  run waits_for "$REPO" toy-9 main
  [ "$status" -eq 0 ]
  [ "$output" = "toy-u (https://example.invalid/pull/7), toy-l (factory/toy-l-local)" ]
  bd() { printf '{"id":"toy-9"}'; }
  run waits_for "$REPO" toy-9 main
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  # a bd that cannot show the task is no task without blockers
  bd() { printf 'database is locked\n' >&2 && return 1; }
  run waits_for "$REPO" toy-9 main
  [ "$status" -eq 1 ]
}

@test "kept_hands_off: clean tree passes, dirty tree gets one revert, then dies" {
  make_repo
  WT=$REPO
  kept_hands_off planner "the planner" planning
  printf 'sneaky\n' >"$REPO/run.sh"
  ask() { git -C "$REPO" checkout -q -- .; } # the planner reverts when told
  run kept_hands_off planner "the planner" planning
  [ "$status" -eq 0 ]
  [[ $output == *"the planner changed files; asking it to revert"* ]]
  printf 'sneaky\n' >"$REPO/run.sh"
  ask() { :; } # ...or does not
  run kept_hands_off planner "the planner" planning
  [ "$status" -eq 1 ]
  [[ $output == *"the planner left changes in $REPO, though planning must not touch code; revert these, then rerun:"$'\n'" M run.sh"* ]]
  mkdir -p "$REPO/.factory/run"
  printf 'plan\n' >"$REPO/.factory/run/plan.md"
  git -C "$REPO" checkout -q -- .
  kept_hands_off planner "the planner" planning # files under .factory/run/ are fine
  # the rest of .factory/ is not
  printf 'exit 0\n' >>"$REPO/.factory/gate"
  ask() { printf 'asked %s: %s\n' "$1" "$2"; }
  run kept_hands_off planner "the planner" planning
  [ "$status" -eq 1 ]
  [[ $output == *"Revert these changes"*" M .factory/gate"* ]]
  git -C "$REPO" checkout -q -- .
  # given the tree before its turn, only what the turn changed is the planner's
  printf 'the human'"'"'s\n' >"$REPO/fixture.csv"
  local before
  before=$(hands_state)
  kept_hands_off planner "the planner" planning "$before"
  printf 'sneaky\n' >"$REPO/run.sh"
  ask() { printf 'asked %s: %s\n' "$1" "$2"; }
  run kept_hands_off planner "the planner" planning "$before"
  [ "$status" -eq 1 ]
  [[ $output == *"Revert these changes"*" M run.sh"* ]]
  [[ $output != *"fixture.csv"* ]]
  [ -e "$REPO/fixture.csv" ]
  # a long list is cut short, as a scratch copy of the repo would make it
  git -C "$REPO" checkout -q -- .
  rm "$REPO/fixture.csv"
  mkdir -p "$REPO/copy"
  for i in $(seq 1 25); do printf 'x\n' >"$REPO/copy/f$i"; done
  run kept_hands_off planner "the planner" planning
  [ "$status" -eq 1 ]
  [[ $output == *"... and 5 more"* ]]
}

@test "review_turn: a reviewer's scratch copy that leaves an ignored file at a protected path is sent back once, then stops the run; one that commits is refused" {
  make_repo
  WT=$REPO
  mkdir -p "$REPO/.factory/run"
  printf '*justfile\n' >"$REPO/.factory/protected"
  printf '/target/\n' >"$REPO/.gitignore"
  git -C "$REPO" add -A
  git -C "$REPO" commit -qm protect
  local review=$REPO/.factory/run/review-1.md
  ask_for_file() { # the review, and a copy of the repo to try a fix in, as bk-9i7's planner made
    printf 'VERDICT: APPROVE\n' >"$3"
    mkdir -p "$WT/target/probe"
    printf 'ci:\n' >"$WT/target/probe/justfile"
  }
  ask() { # removed when told
    printf 'asked %s: %s\n' "$1" "$2"
    rm -rf "$WT/target/probe"
  }
  run review_turn codex "review it" "$review"
  [ "$status" -eq 0 ]
  [[ $output == *"codex changed files; asking it to revert"* ]]
  [[ $output == *"asked codex: You changed files in the worktree, but a review must leave the code untouched"*"!! target/probe/justfile"* ]]
  [ ! -e "$REPO/target/probe" ]
  ask() { :; } # ...or left there
  run review_turn codex "review it" "$review"
  [ "$status" -eq 1 ]
  [[ $output == *"codex left changes in $REPO, though a review must not touch code; revert these, then rerun:"$'\n'"!! target/probe/justfile"* ]]
  # one there before the turn, the human's say, is not the reviewer's
  ask_for_file() { printf 'VERDICT: APPROVE\n' >"$3"; }
  review_turn codex "review it" "$review"
  rm -rf "$REPO/target"
  # an ignored file the gate does not read, a build's output, is no concern
  ask_for_file() {
    printf 'VERDICT: APPROVE\n' >"$3"
    mkdir -p "$WT/target/debug"
    printf 'x\n' >"$WT/target/debug/out"
  }
  review_turn codex "review it" "$review"
  # a review that commits is refused
  ask_for_file() {
    printf 'echo x\n' >>"$WT/run.sh"
    git -C "$WT" commit -qam "the reviewer's"
  }
  run review_turn codex "review it" "$review"
  [ "$status" -eq 1 ]
  [[ $output == *"codex's turn committed or checked out in $REPO, from "*": a review must not."* ]]
}

@test "plan_round and build_phase: a reviewer's turn that leaves a change stops the run before its verdict counts" {
  make_repo
  fake_task
  WT=$REPO GATE=true BASE=main BRANCH=work MEMORY="" TASK_DESC=""
  REVIEW_AGENT=codex PLAN_AGENT=planner BUILD_AGENT=builder
  FACTORY_ROUNDS=1
  mkdir -p "$REPO/$RUN_DIR"
  gate_branch() { :; }
  guard_branch() { :; }
  mark() { :; }
  ask() { printf 'asked %s: %.40s\n' "$1" "$2"; }
  ask_for_file() { # Codex approves, and leaves the file it tried a fix in
    printf 'VERDICT: APPROVE\n' >"$3"
    [[ $1 != codex ]] || printf 'probe\n' >"$WT/probe.txt"
  }
  human_gate() { return 0; }
  run plan_round 1
  [ "$status" -eq 1 ]
  [[ $output == *"codex left changes in $REPO, though a review must not touch code"*"?? probe.txt"* ]]
  rm "$REPO/probe.txt"
  run build_phase "$TMP" resume
  [ "$status" -eq 1 ]
  [[ $output == *"codex left changes in $REPO, though a review must not touch code"*"?? probe.txt"* ]]
}

@test "planner_turn: a planner that commits or checks out is refused; the refs others move may move meanwhile" {
  make_repo
  add_origin
  task_opened
  ask() { # the planner commits its change, which leaves the tree clean
    printf 'echo planned\n' >"$TMP/wt-9/run.sh"
    git -C "$TMP/wt-9" commit -qam "the planner's"
  }
  run planner_turn planner "plan it"
  [ "$status" -eq 1 ]
  [[ $output == *"the planner's turn committed or checked out in $TMP/wt-9"* ]]
  git -C "$TMP/wt-9" reset -q --hard HEAD~1
  ask() { git -C "$TMP/wt-9" checkout -q --detach; }
  run planner_turn planner "plan it"
  [ "$status" -eq 1 ]
  [[ $output == *" refs/heads/factory/toy-9 to "*" detached:"* ]]
  git -C "$TMP/wt-9" checkout -q factory/toy-9
  # meanwhile another task's builder commits, a fetch brings origin's tracking refs and a tag,
  # you commit on main, and a stash is made in your checkout
  git -C "$REPO" branch factory/toy-10 main
  git -C "$TMP/origin.git" tag v1.0 main
  ask() {
    git -C "$REPO" update-ref refs/heads/factory/toy-10 "$(git -C "$REPO" commit-tree -p main -m other 'main^{tree}')"
    git -C "$TMP/wt-9" fetch -q origin
    git -C "$REPO" update-ref refs/heads/main "$(git -C "$REPO" commit-tree -p main -m yours 'main^{tree}')"
    printf 'wip\n' >>"$REPO/run.sh"
    git -C "$REPO" stash -q
  }
  planner_turn planner "plan it"
  git -C "$REPO" rev-parse -q --verify refs/remotes/origin/main >/dev/null
  git -C "$REPO" rev-parse -q --verify refs/tags/v1.0 >/dev/null
  git -C "$REPO" rev-parse -q --verify refs/stash >/dev/null
}

@test "ask: a prompt Herdr calls stalled that went in late gets its turn waited out, not sent again" {
  herdr() { # the reviewer starts its turn a few looks after the prompt, as Codex did live
    case "$*" in
      "agent get"*)
        printf 'x' >>"$TMP/gets"
        printf '{"result":{"agent":{"agent_status":"done","state_change_seq":%s}}}' "$(($(wc -c <"$TMP/gets") > 3 ? 5 : 4))"
        ;;
      "agent prompt"*)
        printf '%s\n' "$*" >>"$TMP/prompts"
        printf '{"error":{"code":"agent_prompt_stalled","message":"no state change within 5000ms"}}'
        return 1
        ;;
      "agent wait"*)
        printf 'wait\n' >>"$TMP/prompts"
        printf '{"result":{"agent":{"agent_status":"done"}}}'
        ;;
      *) printf '❯ \n' ;;
    esac
  }
  sleep() { :; }
  run ask t-review "review the plan"
  [ "$status" -eq 0 ]
  [ "$(grep -c '^agent prompt' "$TMP/prompts")" -eq 1 ]
  [ "$(tail -n 1 "$TMP/prompts")" = wait ] # its turn waited out
  [[ $output != *"still"* ]]
  # so does one whose turn failed before Herdr looked, as at a usage limit: Herdr saw no change
  # of state, but the session has the turn
  rm -f "$TMP/gets" "$TMP/prompts"
  agent_seq() { printf 4; }
  codex_says null
  agent_session() { # asked after the prompt: the turn is there by then
    printf '{"timestamp":"%s","type":"event_msg","payload":{"type":"task_complete"}}\n' "$(jq -nr 'now + 0.2 | "\(floor | todate[:-1]).\((. - floor) * 1000 | floor | "00\(.)"[-3:])Z"')" \
      >"$TMP/codex/sessions/2026/12/27/rollout-2026-12-27T10-00-00-s-1.jsonl"
    printf 'codex s-1\n'
  }
  run ask t-review "review the plan"
  [ "$status" -eq 0 ]
  [ "$(grep -c '^agent prompt' "$TMP/prompts")" -eq 1 ]
  # the turn before may have ended in the same second; it is not this one
  local at
  at=$(jq -n '1798372450.5')
  printf '{"timestamp":"2026-12-27T11:54:10.499Z","type":"event_msg","payload":{"type":"task_complete"}}\n' >"$TMP/codex/sessions/2026/12/27/rollout-2026-12-27T10-00-00-s-2.jsonl"
  agent_session() { printf 'codex s-2\n'; }
  run session_moved t-review "$at"
  [ "$status" -ne 0 ]
  session_moved t-review "$(jq -n "$at - 0.002")"
  # one that never went in: no state change for 20 s, so it goes again, three times at most
  rm -f "$TMP/gets" "$TMP/prompts"
  sleep() { [[ $1 != 1 ]] || printf s >>"$TMP/slept"; }
  run ask t-review "review the plan"
  [ "$status" -eq 1 ]
  [ "$(grep -c '^agent prompt' "$TMP/prompts")" -eq 3 ]
  [ "$(wc -c <"$TMP/slept")" -eq $((3 * 19)) ] # each stall watched for 20 s
  [[ $output == *"t-review: prompt stalled 3 times"* ]]
}

@test "ask: a turn under way, such as the agent's reply in its pane, ends before the prompt goes in" {
  PLAN_AGENT=planner
  herdr() {
    printf '%s\n' "$*" >>"$TMP/herdr.log"
    case "$*" in
      "agent get"*) printf '{"result":{"agent":{"agent_status":"%s"}}}' "$(cat "$TMP/state")" ;;
      *) printf '{"result":{"agent":{"agent_status":"done"}}}' ;;
    esac
  }
  printf working >"$TMP/state"
  ask planner "the note"
  [ "$(cut -d' ' -f1-2 "$TMP/herdr.log" | paste -sd,)" = "agent get,agent wait,agent read,agent get,agent prompt,agent read,agent get" ]
  grep -q '^agent wait planner --until idle --until done --until blocked ' "$TMP/herdr.log"
  printf 'done' >"$TMP/state"
  : >"$TMP/herdr.log"
  ask planner "the note"
  [ "$(cut -d' ' -f1-2 "$TMP/herdr.log" | paste -sd,)" = "agent get,agent read,agent get,agent prompt,agent read,agent get" ]
  # a state it cannot read stops it before any prompt, also inside $(...), where errexit is off
  herdr() {
    printf '%s\n' "$*" >>"$TMP/herdr.log"
    case "$*" in
      "agent get"*)
        printf '{"error":{"code":"not_found","message":"no such agent"}}'
        return 1
        ;;
      *) printf '{"result":{"agent":{"agent_status":"done"}}}' ;;
    esac
  }
  : >"$TMP/herdr.log"
  run ask planner "the note"
  [ "$status" -eq 1 ]
  [[ $output == *"no such agent"* ]]
  local out=""
  out=$(
    ask planner "the note" 2>/dev/null
    printf 'went on'
  ) || [ -z "$out" ]
  [[ $out != *"went on"* ]]
  [ "$(grep -c 'agent prompt' "$TMP/herdr.log")" -eq 0 ]
}

@test "ask: an open question dialog is never typed into, nor taken for the end of a turn" {
  fake_task
  PLAN_AGENT=planner
  POLL_SECONDS=0
  : >"$TMP/reads"
  herdr() { # a dialog on the screen for the first two looks; Herdr reads the agent as idle
    printf '%s\n' "$*" >>"$TMP/herdr.log"
    case "$*" in
      "agent get"*) printf '{"result":{"agent":{"agent_status":"idle"}}}' ;;
      "agent read"*)
        printf 'x' >>"$TMP/reads"
        if (($(wc -c <"$TMP/reads") <= 2)); then printf '☐ Format\nEnter to select · ↑/↓ to navigate · Esc to cancel\n'; fi
        ;;
      *) printf '{"result":{"agent":{"agent_status":"done"}}}' ;;
    esac
  }
  run ask planner "the plan, please"
  [ "$status" -eq 0 ]
  [[ $output == *"planner is waiting for your input"* ]]
  [ "$(cut -d' ' -f1-2 "$TMP/herdr.log" | paste -sd,)" = "agent get,agent read,agent read,agent read,agent wait,agent read,agent get,agent prompt,agent read,agent get" ]
  # a question asked in the turn, which Herdr takes for its end: the human is told, and ask waits
  : >"$TMP/herdr.log"
  : >"$TMP/reads"
  herdr() {
    printf '%s\n' "$*" >>"$TMP/herdr.log"
    case "$*" in
      "agent get"*) printf '{"result":{"agent":{"agent_status":"idle"}}}' ;;
      "agent read"*)
        if grep -q '^agent prompt' "$TMP/herdr.log"; then
          printf 'x' >>"$TMP/reads"
          if (($(wc -c <"$TMP/reads") <= 2)); then printf '☐ Format\nEnter to select · ↑/↓ to navigate · Esc to cancel\n'; fi
        fi
        ;;
      *) printf '{"result":{"agent":{"agent_status":"done"}}}' ;;
    esac
  }
  run ask planner "the plan, please"
  [ "$status" -eq 0 ]
  [[ $output == *"planner is waiting for your input"* ]]
  [ "$(cut -d' ' -f1-2 "$TMP/herdr.log" | paste -sd,)" = "agent get,agent read,agent get,agent prompt,agent read,agent read,agent read,agent wait,agent read,agent get" ]
  # a retry after Herdr refused the prompt waits for an open question too
  : >"$TMP/herdr.log"
  : >"$TMP/reads"
  herdr() {
    printf '%s\n' "$*" >>"$TMP/herdr.log"
    case "$*" in
      "agent get"*) printf '{"result":{"agent":{"agent_status":"idle"}}}' ;;
      "agent prompt"*)
        if (($(grep -c '^agent prompt' "$TMP/herdr.log") == 1)); then
          printf '{"error":{"code":"agent_blocked","message":"blocked"}}'
          return 1
        fi
        printf '{"result":{"agent":{"agent_status":"done"}}}'
        ;;
      "agent read"*)
        if grep -q '^agent prompt' "$TMP/herdr.log"; then
          printf 'x' >>"$TMP/reads"
          if (($(wc -c <"$TMP/reads") <= 2)); then printf '☐ Format\nEnter to select · ↑/↓ to navigate · Esc to cancel\n'; fi
        fi
        ;;
      *) printf '{"result":{"agent":{"agent_status":"done"}}}' ;;
    esac
  }
  run ask planner "the plan, please"
  [ "$status" -eq 0 ]
  [[ $output == *"planner is waiting for your input"* ]]
  [ "$(grep -c '^agent prompt' "$TMP/herdr.log")" -eq 2 ]
  [[ $(cut -d' ' -f1-2 "$TMP/herdr.log" | paste -sd,) == *"agent prompt"*"agent wait"*"agent prompt"* ]]
}

@test "asking: a marked question is open from its call in the transcript to its result there; otherwise the screen says: a dialog in the prompt box's place" {
  WT=$TMP PLAN_AGENT=t-plan
  local run="$TMP/.factory/run" tp="$TMP/transcript.jsonl"
  mkdir -p "$run"
  herdr() { cat "$TMP/screen"; }
  printf '✻ Crunched for 54m 2s\n────\n❯ just fixture\n────\n' >"$TMP/screen" # the next prompt Claude Code suggests
  # a mark whose call no transcript holds, as Claude Code 2.1.314 has left after a turn
  printf 'toolu_9\t%s\n' "$tp" >"$run/asking-plan"
  : >"$tp"
  run asking t-plan
  [ "$status" -eq 1 ]
  [ -e "$run/asking-plan" ] # the next turn's end clears it
  # the question's call in the transcript: open, though an editor or the transcript view
  # shows nothing of the dialog
  : >"$TMP/screen"
  printf '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_1","name":"AskUserQuestion"}]}}\n' >"$tp"
  printf 'toolu_1\t%s\n' "$tp" >"$run/asking-plan"
  asking t-plan
  printf '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"toolu_1","is_error":true}]}}\n' >>"$tp"
  run asking t-plan # Esc wrote the result, and ran no hook
  [ "$status" -eq 1 ]
  [ ! -e "$run/asking-plan" ]
  printf ' ☐ Fmt\nWhich?\n❯ 1. CSV\nEnter to select · ↑/↓ to\nnavigate · Esc to cancel\n────\n' >"$TMP/screen" # wrapped in a narrow pane
  asking t-plan
  printf 'Review your answers\nReady to submit your answers?\n❯ 1. Submit answers\n  2. Cancel\n' >"$TMP/screen"
  asking t-plan
  # as Claude Code 2.1.355 draws them: in a narrow pane, whose footer is a startup dialog's; on
  # the button of a question with several answers; and in a pane too short for the head line
  printf '────\n  Ask · Fmt\n  Which?\n  ❯ 1. CSV\n    2. Type something else\n  esc to cancel\n── plan ─\n' >"$TMP/screen"
  asking t-plan
  printf '────\n  Ask  Fmt   Name   Submit\n  Which?\n    1. [✔] CSV\n  ❯    Next\n  enter to confirm · esc to\n  cancel\n── plan ─\n' >"$TMP/screen"
  asking t-plan
  printf '  Which?\n  ❯ 1. CSV\n ↑ 2 more lines · +4 more options\n  ↑/↓ to navigate · enter to select · esc to cancel\n── plan ─\n' >"$TMP/screen"
  asking t-plan
  # the agent's own text quoting a footer or the review step, above its prompt box, asks
  # nothing, with a status line below the box or not, and a draft typed in it or not
  printf 'It reads Enter to select · ↑/↓ to navigate\n\n✻ Done\n────\n❯ \n────\n  Opus 5.5\n  ⏵⏵ auto mode on\n' >"$TMP/screen"
  run asking t-plan
  [ "$status" -eq 1 ]
  printf '● Then: Ready to submit your answers?\n\n✻ Worked for 5s · done 9:41 PM\n── plan ─\n❯ 2 more\n──\n  ⏵⏵ auto mode on\n' >"$TMP/screen"
  run asking t-plan
  [ "$status" -eq 1 ]
  printf '● It draws this:\n\n  Ask · Fmt\n  ↑/↓ to navigate · enter to select\n\n✻ Done\n── plan ─\n❯ Next\n──\n  ⏵⏵ auto mode on\n' >"$TMP/screen"
  run asking t-plan
  [ "$status" -eq 1 ]
  # the reviewer, Codex, asks in no such dialog, whatever its screen quotes
  printf 'Enter to select · ↑/↓ to navigate\n' >"$TMP/screen"
  run asking t-review
  [ "$status" -eq 1 ]
  # a session that keeps no transcript goes by its screen
  printf 'toolu_2\t%s\n' "$TMP/none.jsonl" >"$run/asking-plan"
  printf '❯ Ask me which format\n──\n  dialog waiting · Showing detailed transcript · ctrl+o to toggle\n' >"$TMP/screen"
  asking t-plan # the transcript view, its sticky prompt above
  printf '✻ Done\n────\n❯ \n────\n' >"$TMP/screen"
  run asking t-plan
  [ "$status" -eq 1 ]
}

@test "await_answer: Factory's own approval dialog, left from a gate that has ended, goes with Esc" {
  fake_task
  BUILD_AGENT="t-build"
  : >"$TMP/keys"
  herdr() {
    case "$*" in
      "agent read"*)
        printf 'x' >>"$TMP/reads"
        if [[ -s $TMP/keys ]] || (($(wc -c <"$TMP/reads") > 20)); then # gone, or a regression gives up
          printf '❯ \n'
        else
          printf ' ☐ fy build\nApprove the build for toy-1?\n❯ 1. Approve\nEnter to select · ↑/↓ to navigate · Esc to cancel\n'
        fi
        ;;
      "agent send-keys"*) printf '%s\n' "$*" >>"$TMP/keys" ;;
      *) printf '{"result":{"agent":{"agent_status":"done"}}}' ;;
    esac
  }
  run await_answer t-build
  [ "$status" -eq 0 ]
  [ "$(cat "$TMP/keys")" = "agent send-keys t-build esc" ]
  [[ $output == *"t-build: dismissed an approval dialog nothing waits for"* ]]
  [[ $output != *"waiting for your input"* ]]
}

@test "await_answer and unblock: the wait for the turn's end starts a moment after the human's answer, as Herdr reads the agent as idle until it goes on" {
  fake_task
  PLAN_AGENT=planner
  POLL_SECONDS=0
  pause_for_pane_reply() { printf 'pause\n' >>"$TMP/order"; }
  : >"$TMP/order"
  herdr() { # a question Herdr takes for the end of the turn, on the screen for two looks
    printf '%s\n' "$1 $2" >>"$TMP/order"
    case "$1 $2" in
      "agent read") (($(grep -c '^agent read$' "$TMP/order") > 2)) || printf 'Enter to select · ↑/↓ to navigate\n' ;;
      *) printf '{"result":{"agent":{"agent_status":"done"}}}' ;;
    esac
  }
  run await_answer planner
  [ "$status" -eq 0 ]
  [ "$(paste -sd, "$TMP/order")" = "agent read,agent read,agent read,pause,agent wait,agent read" ]
  : >"$TMP/order"
  herdr() { # a question Herdr reads as blocked
    printf '%s\n' "$1 $2" >>"$TMP/order"
    case "$1 $2" in
      "agent read") printf 'Enter to select · ↑/↓ to navigate\n' ;;
      "agent get") printf '{"result":{"agent":{"agent_status":"blocked"}}}' ;;
      *) printf '{"result":{"agent":{"agent_status":"done"}}}' ;;
    esac
  }
  run unblock planner
  [ "$status" -eq 0 ]
  [ "$(paste -sd, "$TMP/order")" = "agent read,agent get,agent wait,pause,agent wait" ]
}

@test "dismiss_dialog: waits for the session to record its Esc, so that the next ask finds no question open" {
  fake_task
  WT=$TMP BUILD_AGENT=t-build
  local run="$TMP/.factory/run" tp="$TMP/transcript.jsonl"
  mkdir -p "$run"
  printf '{}' >"$run/hooks-build.json"
  printf '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_1","name":"AskUserQuestion"}]}}\n' >"$tp"
  printf 'toolu_1\t%s\n' "$tp" >"$run/asking-build" # the approval dialog's hook marked it
  herdr() {
    printf '%s\n' "$*" >>"$TMP/herdr.log"
    case "$*" in
      "agent wait"*) printf '{"result":{"agent":{"agent_status":"idle"}}}' ;;
      "agent read"*) grep -q '^agent send-keys' "$TMP/herdr.log" || printf ' ☐ fy build\nApprove the build for toy-1?\nEnter to select · ↑/↓ to navigate · Esc to cancel\n' ;;
      *) printf '{"result":{}}' ;;
    esac
  }
  sleep() { # time passes: the session writes the dismissed call's result a moment after the Esc
    printf 's' >>"$TMP/slept"
    (($(wc -c <"$TMP/slept") < 3)) || printf '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"toolu_1","is_error":true}]}}\n' >>"$tp"
  }
  run dismiss_dialog build t-build "$run"
  [ "$status" -eq 0 ]
  [ "$(grep -c '^agent send-keys t-build esc$' "$TMP/herdr.log")" -eq 1 ]
  [[ $output == *"t-build: dismissed its approval dialog, answered elsewhere"* ]]
  [ ! -e "$run/asking-build" ]
  [ "$(cat "$TMP/slept")" = sss ]
  run await_answer t-build
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

# claude_says entry...: the transcript of Claude Code's session s-1, a JSON line an entry
claude_says() {
  export CLAUDE_CONFIG_DIR=$TMP/claude
  mkdir -p "$TMP/claude/projects/-a-worktree"
  printf '%s\n' "$@" >"$TMP/claude/projects/-a-worktree/s-1.jsonl"
}

# codex_says error-json: the rollout of Codex's session s-1, whose last turn ended with that error
codex_says() {
  export CODEX_HOME=$TMP/codex
  mkdir -p "$TMP/codex/sessions/2026/12/27"
  printf '%s\n' '{"type":"event_msg","payload":{"type":"task_started"}}' \
    "{\"type\":\"event_msg\",\"payload\":{\"type\":\"task_complete\",\"error\":$1}}" \
    '{"type":"event_msg","payload":{"type":"thread_settings_applied"}}' \
    >"$TMP/codex/sessions/2026/12/27/rollout-2026-12-27T10-00-00-s-1.jsonl"
}

@test "claude_error: the API error that ended the last turn, its kind, a limit's reset and its text; none after a turn that ended by itself" {
  local ask='{"type":"user","message":{"content":"the plan, please"}}'
  local limit='{"type":"assistant","isApiErrorMessage":true,"error":"rate_limit","apiError":"usage_limit_reached","quotaLimits":{"resetsAt":1796076000},"message":{"stop_reason":"stop_sequence","content":[{"type":"text","text":"You'"'"'ve hit your Fable limit · resets 11pm"}]}}'
  claude_says "$ask" "$limit" '{"type":"system","subtype":"informational","content":"Usage limit reached"}' '{"type":"custom-title"}' 'half a li'
  [ "$(claude_error s-1)" = "limit 1796076000 You've hit your Fable limit · resets 11pm" ]
  claude_says "$ask" "$limit" "$ask" # prompted since: another turn, under way
  [ -z "$(claude_error s-1)" ]
  claude_says "$ask" "$limit" '{"type":"assistant","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"DONE"}]}}'
  [ -z "$(claude_error s-1)" ]
  claude_says "$ask" '{"type":"assistant","message":{"content":[{"type":"text","text":"DONE"}]}}' "${limit/\{/\{\"isSidechain\":true,}" # a subagent's
  [ -z "$(claude_error s-1)" ]
  local kind error
  while read -r kind error; do
    claude_says "$ask" "{\"type\":\"assistant\",\"isApiErrorMessage\":true,\"error\":\"$error\",\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"API\\nError\"}]}}"
    [ "$(claude_error s-1)" = "$kind 0 API Error" ]
  done <<'T'
outage server_error
account authentication_failed
account billing_error
account model_not_found
other invalid_request
other one_of_next_year
T
  [ -z "$(claude_error s-2)" ] # no transcript
  [ -z "$(claude_error "")" ]
}

@test "codex_error: the error that ended the last turn, its kind, a limit's reset and its text; none after a turn that ended by itself" {
  local kind error
  while IFS='|' read -r kind error; do
    codex_says "$error"
    printf '%s: %s\n' "$error" "$(codex_error s-1)" # shown if the check below fails
    [ "$(codex_error s-1)" = "$kind" ]
  done <<'T'
outage 0 unexpected status 503|{"message":"unexpected status 503","codex_error_info":{"http_connection_failed":{"http_status_code":503}}}
outage 0 exceeded retry limit, last status: 429|{"message":"exceeded retry limit, last status: 429","codex_error_info":{"response_too_many_failed_attempts":{"http_status_code":429}}}
outage 0 high demand|{"message":"high demand","codex_error_info":"internal_server_error"}
outage 0 no connection|{"message":"no connection","codex_error_info":{"http_connection_failed":{"http_status_code":null}}}
outage 0 stream disconnected before completion: closed|{"message":"stream disconnected before completion: closed","codex_error_info":"other"}
other 0 stream disconnected before completion: reason: content_filter|{"message":"stream disconnected before completion: reason: content_filter","codex_error_info":"other"}
other 0 unexpected status 413|{"message":"unexpected status 413","codex_error_info":{"http_connection_failed":{"http_status_code":413}}}
other 0 flagged|{"message":"flagged","codex_error_info":"invalid_prompt"}
account 0 unexpected status 401|{"message":"unexpected status 401","codex_error_info":{"http_connection_failed":{"http_status_code":401}}}
account 0 sign in again|{"message":"sign in\nagain","codex_error_info":"unauthorized"}
account 0 not supported|{"message":"not supported","codex_error_info":"model_not_found"}
limit 0 spend limit|{"message":"spend limit","codex_error_info":"organization_spend_limit_exceeded"}
T
  # when a usage limit is reset, in Codex's two ways to say it
  export TZ=UTC
  codex_says '{"message":"Usage limit hit. Visit https://a.example/usage or try again at Nov 29th, 2026 12:29 AM.","codex_error_info":"usage_limit_exceeded"}'
  [ "$(codex_error s-1)" = "limit $(date -d '2026-11-29 00:29' +%s) Usage limit hit. Visit https://a.example/usage or try again at Nov 29th, 2026 12:29 AM." ]
  [ "$(codex_reset "or try again at 2:52 PM.")" = "$(date -d 'today 14:52' +%s)" ]
  [ "$(codex_reset "You've hit your usage limit. Try again at 2:52 PM.")" = "$(date -d 'today 14:52' +%s)" ]
  [ "$(codex_reset "or try again later.")" = 0 ]
  date() { return 1; } # a date that cannot read it, as macOS's
  [ "$(codex_reset "or try again at 2:52 PM.")" = 0 ]
  unset -f date
  # a turn under way since, one that ended by itself, and a session without a rollout
  printf '{"type":"event_msg","payload":{"type":"task_started"}}\n' >>"$TMP/codex/sessions/2026/12/27/rollout-2026-12-27T10-00-00-s-1.jsonl"
  [ -z "$(codex_error s-1)" ]
  codex_says null
  [ -z "$(codex_error s-1)" ]
  [ -z "$(codex_error s-2)" ]
}

@test "next_try: a minute after the first error, then at most fifteen apart; a known reset is waited for, an hour at most" {
  local now try mins reset
  after() { # try reset-in-seconds -> the minutes until the next try
    now=$(printf '%(%s)T' -1)
    mins=$((($(next_try "$1" "$((now + $2))") - now + 30) / 60))
  }
  while read -r try want; do
    after "$try" 0
    [ "$mins" -eq "$want" ]
  done <<<$'1 1\n2 2\n3 4\n4 8\n5 15\n6 15\n70 15'
  now=$(printf '%(%s)T' -1)
  reset=$((now + 600)) # it comes after the reset, for Claude Code to go on by itself first
  (($(next_try 1 "$reset") > reset + 110 && $(next_try 1 "$reset") <= reset + 181))
  after 1 90000 # tomorrow
  [ "$mins" -eq 60 ]
}

# erring agent-kind: Herdr's word on an agent of that CLI whose turns a test's take_turn stands
# in for; each turn leaves the next error of $TMP/errors, "none" for none, in its session
erring() {
  local kind=$1
  fake_task
  POLL_SECONDS=0
  : >"$TMP/turns"
  toast() { printf 'toast: %s: %s\n' "$1" "$2"; }
  eval "agent_session() { printf '%s s-1\n' $kind; }"
  agent_status() { printf 'done\n'; }
  agent_seen() { agent_status; }
  next_try() { printf '0\n'; } # due at once
  take_turn() {
    printf 'prompt: %s\n' "$2"
    ended
  }
  turn_ends() {
    printf 'its turn seen to its end\n'
    ended
  }
  ended() {
    local error
    printf 'x' >>"$TMP/turns"
    error=$(sed -n "$(wc -c <"$TMP/turns")p" "$TMP/errors")
    if [[ $error == none ]]; then codex_says null; else codex_says "{\"message\":\"it broke: $error.\",\"codex_error_info\":\"$error\"}"; fi
  }
}

@test "ask: a turn a usage limit or an outage cut off goes on once that has passed, the human told once; the wait is on record, apart from the turns" {
  erring codex
  printf '%s\n' usage_limit_exceeded usage_limit_exceeded server_overloaded none >"$TMP/errors"
  run ask t-review "review it"
  [ "$status" -eq 0 ]
  [ "$(grep -c '^prompt: review it$' <<<"$output")" -eq 1 ]
  [ "$(grep -c '^prompt: An error cut your last turn off' <<<"$output")" -eq 3 ]
  [ "$(grep -c '^toast: toy-1: t-review stopped on an error, and the run waits for it to pass: it broke: usage_limit_exceeded.' <<<"$output")" -eq 1 ]
  [[ $output == *"t-review: next try at "* ]]
  [ "$(jq -sc 'map(select(.event == "wait") | [.agent, .why, .error])' "$TMP/events.jsonl")" = '[["review","limit","it broke: usage_limit_exceeded."],["review","limit","it broke: usage_limit_exceeded."],["review","outage","it broke: server_overloaded."]]' ]
  [ "$(jq -s 'map(select(.event == "turn")) | length' "$TMP/events.jsonl")" -eq 4 ]
  # an outage is worth a toast only when it lasts
  : >"$TMP/turns"
  printf '%s\n' server_overloaded server_overloaded none >"$TMP/errors"
  run ask t-review "review it"
  [[ $output != *"toast: "* ]]
  : >"$TMP/turns"
  printf '%s\n' server_overloaded server_overloaded server_overloaded server_overloaded none >"$TMP/errors"
  run ask t-review "review it"
  [ "$(grep -c '^toast: ' <<<"$output")" -eq 1 ]
  # a limit after an outage is news, and so is the next one after the one waited for was reset
  : >"$TMP/turns"
  printf '%s\n' server_overloaded usage_limit_exceeded usage_limit_exceeded usage_limit_exceeded none >"$TMP/errors"
  codex_reset() { # the third turn's error names another reset, the fourth's the same but for a minute
    case $(wc -c <"$TMP/turns") in 2) echo 1000000 ;; 3) echo 1018000 ;; *) echo 1018060 ;; esac
  }
  run ask t-review "review it"
  [ "$status" -eq 0 ]
  [ "$(grep -c '^toast: ' <<<"$output")" -eq 2 ]
}

@test "ask: an agent quit while the run waits ends the run, naming the error it waited for" {
  erring codex
  printf 'usage_limit_exceeded\n' >"$TMP/errors"
  next_try() { printf '9999999999\n'; } # a try that never comes
  : >"$TMP/looks"
  agent_seen() { # Herdr slow to answer once, then the agent gone
    printf 'x' >>"$TMP/looks"
    [[ $(wc -c <"$TMP/looks") != 2 ]] || printf 'done\n'
  }
  run ask t-review "review it"
  [ "$status" -eq 1 ]
  [ "$(wc -c <"$TMP/looks")" -eq 5 ]
  [[ $output == *"t-review was quit while the run waited for its error to pass; rerun to take the task up again, which starts it anew. The error: it broke: usage_limit_exceeded."* ]]
}

@test "ask: an agent that works again by itself, as Claude Code does once a limit is reset, is not prompted again" {
  erring codex
  printf '%s\n' usage_limit_exceeded none >"$TMP/errors"
  next_try() { printf '9999999999\n'; } # a try that never comes
  : >"$TMP/looks"
  agent_status() { # at work from the third look on
    printf 'x' >>"$TMP/looks"
    if (($(wc -c <"$TMP/looks") < 3)); then printf 'done\n'; else printf 'working\n'; fi
  }
  run ask t-plan "plan it"
  [ "$status" -eq 0 ]
  [ "$(grep -c '^prompt: ' <<<"$output")" -eq 1 ]
  [[ $output == *"t-plan works again"*"its turn seen to its end" ]]
  # the human's word to it, answered between two looks: its session tells
  : >"$TMP/looks"
  : >"$TMP/turns"
  agent_status() {
    printf 'x' >>"$TMP/looks"
    (($(wc -c <"$TMP/looks") < 3)) || codex_says null
    printf 'done\n'
  }
  run ask t-plan "plan it"
  [ "$status" -eq 0 ]
  [ "$(grep -c '^prompt: ' <<<"$output")" -eq 1 ]
  [[ $output == *"t-plan works again"*"its turn seen to its end" ]]
}

@test "ask: a turn whose file is written is over, whatever cut off the words after it" {
  erring codex
  printf 'usage_limit_exceeded\n' >"$TMP/errors"
  printf 'VERDICT: APPROVE\n' >"$TMP/review-1.md"
  run ask t-review "review it" "$TMP/review-1.md"
  [ "$status" -eq 0 ]
  [ "$(grep -c '^prompt: ' <<<"$output")" -eq 1 ]
  [[ $output != *"error"* ]]
  # notes without their verdict, or a plan without its last line, are not all of it
  printf '%s\n' usage_limit_exceeded none >"$TMP/errors"
  : >"$TMP/turns"
  printf 'the first of my notes\n' >"$TMP/review-1.md"
  run ask t-review "review it" "$TMP/review-1.md"
  [ "$(grep -c '^prompt: An error cut your last turn off' <<<"$output")" -eq 1 ]
  : >"$TMP/turns"
  printf '# a first draft\n' >"$TMP/plan.md"
  run ask t-plan "plan it" "$TMP/plan.md"
  [ "$(grep -c '^prompt: An error cut your last turn off' <<<"$output")" -eq 1 ]
  : >"$TMP/turns"
  printf '# the plan\n\nProtected paths: none\n' >"$TMP/plan.md"
  run ask t-plan "plan it" "$TMP/plan.md"
  [ "$(grep -c '^prompt: ' <<<"$output")" -eq 1 ]
}

@test "ask: an error only the human can settle stops the run at once, by its name; any other is told, and named where the file is missing" {
  erring codex
  printf 'unauthorized\n' >"$TMP/errors"
  run ask t-review "review it"
  [ "$status" -eq 1 ]
  [[ $output == *"toast: toy-1 needs you: t-review: it broke: unauthorized."*"error:"*"t-review cannot go on: sign in again"*"then rerun to take the task up again. Its error: it broke: unauthorized." ]]
  : >"$TMP/turns"
  printf '%s\n' invalid_prompt invalid_prompt >"$TMP/errors"
  run ask_for_file t-review "review it" "$TMP/review-1.md"
  [ "$status" -eq 1 ]
  [ "$(grep -c '^prompt: ' <<<"$output")" -eq 2 ]
  [[ $output == *"t-review: its turn ended in an error: it broke: invalid_prompt."*"t-review never wrote $TMP/review-1.md (its error: it broke: invalid_prompt.); look at its pane"* ]]
}

@test "ask_for_file: asks once more when the file is missing, then gives up" {
  ask() { # the agent writes the file only when asked again
    printf 'asked %s: %s\n' "$1" "$2"
    [[ -e $TMP/asked ]] && printf 'the plan\n' >"$TMP/plan.md"
    : >"$TMP/asked"
  }
  run ask_for_file planner "write the plan" "$TMP/plan.md"
  [ "$status" -eq 0 ]
  [[ $output == *"asked planner: write the plan"*"missing or empty; asking again"*"asked planner: You replied, but $TMP/plan.md is missing or empty"* ]]
  [ "$(grep -c '^asked planner' <<<"$output")" -eq 2 ]
  : >"$TMP/plan.md" # an empty file does not count either
  ask() { :; }
  run ask_for_file planner "write the plan" "$TMP/plan.md"
  [ "$status" -eq 1 ]
  [[ $output == *"planner never wrote $TMP/plan.md"* ]]
}

@test "herr_code and herr_msg: a herdr error's code and message; one in plain text is the message as is, and stops a run with it" {
  local err='{"error":{"code":"timeout","message":"agent wait timed out"}}'
  [ "$(herr_code "$err")" = timeout ]
  [ "$(herr_msg "$err")" = "agent wait timed out" ]
  [ -z "$(herr_code '{"error":{"message":"m"}}')" ]
  [ -z "$(herr_code 'herdr: connection refused')" ]
  [ "$(herr_msg 'herdr: connection refused')" = "herdr: connection refused" ]
  # with errexit on, as in a run (bats's run turns it off)
  local refused='herdr() { printf "herdr: connection refused\n" && return 1; }'
  run bash -c 'source "$1"; eval "$2"; wait_for t-plan 60000 idle' _ "$BATS_TEST_DIRNAME/../factory" "$refused"
  [ "$status" -eq 1 ]
  [[ $output == *"t-plan: waiting for idle: herdr: connection refused"* ]]
  run bash -c 'source "$1"; eval "$2"; start_agent t-plan claude p1' _ "$BATS_TEST_DIRNAME/../factory" "$refused"
  [ "$status" -eq 1 ]
  [[ $output == *"start t-plan: herdr: connection refused"* ]]
  herdr() { printf 'herdr: connection refused\n' && return 1; }
  run live_agents w1 t-plan
  [ "$status" -eq 1 ]
  [[ $output == *"herdr agent list: herdr: connection refused"* ]]
}

@test "open_workspace: a response without the workspace, the worktree or the pane stops the run" {
  fake_task
  herdr() { printf '{"result":{}}'; }
  run open_workspace "$TMP" factory/toy-1 "toy-1 t"
  [ "$status" -eq 1 ]
  [[ $output == *"unexpected worktree response"* ]]
}

@test "open_workspace: the agents' tab is named after the task while it bears Herdr's number; a name you gave it stays" {
  fake_task
  fake_state
  herdr() { # the tab's label is in $TMP/label; a rename fails where $TMP/no-rename is
    printf '%s\n' "$*" >>"$TMP/herdr.log"
    case "$*" in
      "worktree create"*) printf '{"result":{"workspace":{"workspace_id":"w9"},"worktree":{"path":"%s/wt"},"root_pane":{"pane_id":"w9:p1"}}}' "$TMP" ;;
      "pane get w9:p1") printf '{"result":{"pane":{"pane_id":"w9:p1","tab_id":"w9:t2"}}}' ;;
      "tab get w9:t2") printf '{"result":{"tab":{"tab_id":"w9:t2","number":2,"label":"%s"}}}' "$(cat "$TMP/label")" ;;
      "tab rename"*) [[ ! -e $TMP/no-rename ]] ;;
    esac
  }
  printf 2 >"$TMP/label"
  run open_workspace "$TMP" factory/toy-1 "toy-1 t"
  [ "$status" -eq 0 ]
  grep -qx 'tab rename w9:t2 toy-1' "$TMP/herdr.log"
  # your name for it stays, on a rerun too
  : >"$TMP/herdr.log"
  printf 'mine' >"$TMP/label"
  run open_workspace "$TMP" factory/toy-1 "toy-1 t"
  [ "$status" -eq 0 ]
  run -1 grep -q '^tab rename' "$TMP/herdr.log"
  # a rename that fails is told, and the run goes on
  printf 2 >"$TMP/label"
  touch "$TMP/no-rename"
  run open_workspace "$TMP" factory/toy-1 "toy-1 t"
  [ "$status" -eq 0 ]
  [[ $output == *"could not name the task's tab toy-1"* ]]
}

@test "open_workspace: a workspace the run makes is recorded for the workspace script; in one it finds open, the builder's pane is the one labelled build" {
  fake_task
  fake_state
  herdr() { # the workspaces open are the ids in $TMP/open, w9 among them once made; its panes are in $TMP/panes
    case "$*" in
      "workspace list") jq -Rn '{result: {workspaces: [inputs | {workspace_id: .}]}}' "$TMP/open" ;;
      "worktree create"*)
        grep -qx w9 "$TMP/open" || printf 'w9\n' >>"$TMP/open"
        printf '{"result":{"workspace":{"workspace_id":"w9"},"worktree":{"path":"%s/wt"},"root_pane":{"pane_id":"w9:p7"}}}' "$TMP"
        ;;
      "pane list --workspace w9") printf '{"result":{"panes":[%s]}}' "$(cat "$TMP/panes")" ;;
    esac
  }
  WS="" BUILD_PANE=""
  printf 'w1\n' >"$TMP/open"
  open_workspace "$TMP" factory/toy-1 "toy-1 t"
  [ "$WS" = w9 ]
  [ "$(recorded workspace-script)" = w9 ]
  [ "$BUILD_PANE" = w9:p7 ] # a new workspace's root pane, its only one
  rm "$TASK_STATE/workspace-script"
  # found open: Herdr answers with the root pane of the tab in front, one of yours here
  printf '{"pane_id":"w9:p7","label":null},{"pane_id":"w9:p1","label":"build"},{"pane_id":"w9:p2","label":"plan"}' >"$TMP/panes"
  open_workspace "$TMP" factory/toy-1 "toy-1 t"
  [ -z "$(recorded workspace-script)" ]
  [ "$BUILD_PANE" = w9:p1 ]
  # with no pane labelled build, Herdr's answer stands
  printf '{"pane_id":"w9:p7","label":null}' >"$TMP/panes"
  open_workspace "$TMP" factory/toy-1 "toy-1 t"
  [ "$BUILD_PANE" = w9:p7 ]
}

@test "workspace_script: once in a workspace recorded for it, your command line runs in the worktree, given the workspace, the worktree and the task; a failure is told; unset, nothing runs" {
  fake_task
  fake_state
  WS=w9 WT=$TMP/wt
  mkdir -p "$WT" "$TASK_STATE"
  cat >"$TMP/tabs" <<'EOF'
#!/usr/bin/env bash
printf '%s|' "$PWD" "$@" >"$OUT"
exit "${RC:-0}"
EOF
  chmod +x "$TMP/tabs"
  # none recorded, or another workspace, one the human has closed since: nothing runs
  FACTORY_WORKSPACE_SCRIPT=$TMP/tabs OUT=$TMP/args run workspace_script
  [ "$status" -eq 0 ]
  printf 'w5\n' >"$TASK_STATE/workspace-script"
  FACTORY_WORKSPACE_SCRIPT=$TMP/tabs OUT=$TMP/args run workspace_script
  [ "$status" -eq 0 ]
  [ ! -e "$TMP/args" ]
  printf 'w9\n' >"$TASK_STATE/workspace-script"
  FACTORY_WORKSPACE_SCRIPT="$TMP/tabs --mine" OUT=$TMP/args run workspace_script
  [ "$status" -eq 0 ]
  [ "$(cat "$TMP/args")" = "$TMP/wt|--mine|w9|$TMP/wt|toy-1|" ]
  [[ $output == *"workspace script: $TMP/tabs --mine"* ]]
  [ ! -e "$TASK_STATE/workspace-script" ] # once
  # a failure is told, and the run goes on without it
  printf 'w9\n' >"$TASK_STATE/workspace-script"
  FACTORY_WORKSPACE_SCRIPT=$TMP/tabs OUT=$TMP/args RC=3 run workspace_script
  [ "$status" -eq 0 ]
  [[ $output == *"the workspace script failed; the run goes on"* ]]
  [ ! -e "$TASK_STATE/workspace-script" ]
  # none set: nothing runs, and none is due any more
  rm "$TMP/args"
  printf 'w9\n' >"$TASK_STATE/workspace-script"
  FACTORY_WORKSPACE_SCRIPT="" OUT=$TMP/args run workspace_script
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -e "$TMP/args" ]
  [ ! -e "$TASK_STATE/workspace-script" ]
}

@test "set_color: /color is typed, and its Enter goes in once the prompt shows it; then the screen says the colour is set" {
  herdr() { # the screen: the shell's until the box is up, then an empty prompt box, the typed /color in it unless unseen, after the Enter the answer unless stuck
    printf '%s\n' "$*" >>"$TMP/herdr.log"
    case "$*" in
      "agent get plan") printf '{"result":{"agent":{"pane_id":"w1:p2"}}}' ;;
      "agent read plan"*)
        if [[ ! -e $TMP/box ]]; then
          printf '%s\n' '$ claude --name plan'
        elif grep -q '^agent send-keys plan enter$' "$TMP/herdr.log" && [[ ! -e $TMP/stuck ]]; then
          printf '%s\n' '❯ /color purple' '  ⎿ Session color' '    set to: purple' '──── plan ─' '❯ ' '────'
        elif grep -q '^pane send-text' "$TMP/herdr.log" && [[ ! -e $TMP/unseen ]]; then
          printf '%s\n' '──── plan ─' '❯ /color purple' '────'
        else # an empty box; where the typed /color stays unseen, an earlier session's shows above it
          [[ ! -e $TMP/unseen ]] || printf '%s\n' '❯ /color purple' '  ⎿ Session color set to: purple'
          printf '%s\n' '──── plan ─' '❯ ' '────'
        fi
        ;;
    esac
  }
  sleep() { :; }
  # the session never draws its prompt box: nothing is typed, which its shell would take
  run set_color plan purple
  [ "$status" -eq 0 ]
  [ "$(grep -v '^agent read' "$TMP/herdr.log" | paste -sd,)" = "agent get plan" ]
  [[ $output == *"plan: could not set the session colour"* ]]
  rm "$TMP/herdr.log"
  touch "$TMP/box"
  run set_color plan purple
  [ "$status" -eq 0 ]
  [ "$(grep -v '^agent read' "$TMP/herdr.log" | paste -sd,)" = "agent get plan,pane send-text w1:p2 /color purple,agent send-keys plan enter" ]
  [[ $output != *"could not set"* ]]
  # the typed /color never shows: no Enter goes after it, which could come in with it as a paste
  rm "$TMP/herdr.log"
  touch "$TMP/unseen"
  run set_color plan purple
  [ "$status" -eq 0 ]
  [ "$(grep -c '^agent send-keys' "$TMP/herdr.log")" -eq 0 ]
  [[ $output == *"plan: could not set the session colour"* ]]
  # the Enter went in, and the screen never says the colour is set: one Enter, and no Ctrl-C
  rm "$TMP/herdr.log" "$TMP/unseen"
  touch "$TMP/stuck"
  run set_color plan purple
  [ "$(grep -c '^agent send-keys' "$TMP/herdr.log")" -eq 1 ]
  [[ $output == *"plan: could not set the session colour"* ]]
  # the agent is gone, as one that crashed as it started: it says so, and under the run's
  # errexit the run goes on, to find out what became of it
  rm "$TMP/herdr.log"
  herdr() {
    printf '%s\n' "$*" >>"$TMP/herdr.log"
    [[ $1 != agent || $2 != get ]]
  }
  set_color plan purple 2>"$TMP/err"
  [ "$(paste -sd, "$TMP/herdr.log")" = "agent get plan" ]
  grep -q 'plan: could not set the session colour' "$TMP/err"
}

@test "close_extra_panes: the planner's and the reviewer's panes their agents left go, where the shell waits at its prompt; the human's panes stay" {
  herdr() { # p5 is the human's, in a tab of their own; an agent runs in p4, an editor in p6, a builtin in p8's shell; p7 tells nothing
    case "$*" in
      "pane list"*) printf '%s' '{"result":{"panes":[{"pane_id":"w1:p1","agent":null,"label":"build"},
        {"pane_id":"w1:p2","agent":null,"label":"plan"},{"pane_id":"w1:p3","agent":null,"label":"review"},
        {"pane_id":"w1:p4","agent":"claude","label":"plan"},{"pane_id":"w1:p5","agent":null},
        {"pane_id":"w1:p6","agent":null,"label":"review"},{"pane_id":"w1:p7","agent":null,"label":"plan"},
        {"pane_id":"w1:p8","agent":null,"label":"review"}]}}' ;;
      "pane process-info --pane w1:p4" | "pane process-info --pane w1:p6") printf '{"result":{"process_info":{"foreground_process_group_id":7,"shell_pid":6}}}' ;;
      "pane process-info --pane w1:p7") printf '{"result":{"process_info":{}}}' ;;
      "pane process-info --pane w1:p8") printf '{"result":{"process_info":{"foreground_process_group_id":8,"shell_pid":8}}}' ;;
      "pane process-info"*) printf '{"result":{"process_info":{"foreground_process_group_id":6,"shell_pid":6}}}' ;;
      "pane close"*) printf '%s\n' "$*" >>"$TMP/closed" ;;
    esac
  }
  raw_tty() { [[ $1 == /proc/6/fd/0 ]]; } # p8's shell runs its builtin with the terminal cooked
  close_extra_panes w1 w1:p1
  [ "$(paste -sd, "$TMP/closed")" = "pane close w1:p2,pane close w1:p3" ]
  rm "$TMP/closed"
  close_extra_panes w1 w1:p2
  [ "$(cat "$TMP/closed")" = "pane close w1:p3" ]
}

@test "raw_tty: a terminal a line editor holds raw reads so; one cooked, as while the shell runs a command, does not" {
  stty() { [[ $* == "-F /dev/pts/9 -a" ]] && printf '%s\n' 'speed 38400 baud; rows 24; columns 80; line = 0;' "$(cat "$TMP/lflags")"; }
  printf 'isig -icanon iexten -echo echoe echok -echonl -noflsh -xcase\n' >"$TMP/lflags"
  raw_tty /dev/pts/9
  printf 'isig icanon iexten echo echoe echok -echonl -noflsh -xcase\n' >"$TMP/lflags"
  run raw_tty /dev/pts/9
  [ "$status" -eq 1 ]
}

@test "wait_for: chunked waits print a heartbeat and return the final state" {
  fake_task
  : >"$TMP/waits"
  herdr() { # agent wait times out five times, then the agent is idle
    case "$*" in
      "agent wait"*)
        printf 'x' >>"$TMP/waits"
        if (($(wc -c <"$TMP/waits") <= 5)); then
          printf '{"error":{"code":"timeout","message":"t"}}'
          return 1
        fi
        printf '{"result":{"agent":{"agent_status":"idle"}}}'
        ;;
      "agent get"*) printf '{"result":{"agent":{"agent_status":"%s"}}}' "$(cat "$TMP/state")" ;;
    esac
  }
  printf working >"$TMP/state"
  run wait_for planner 3600000 idle "done"
  [ "$status" -eq 0 ]
  [[ $output == *"still waiting on planner (working, 5 min)"* ]]
  [[ ${lines[-1]} == idle ]]
  # past the timeout but still working: one toast, then it keeps waiting
  : >"$TMP/waits"
  run wait_for planner 120000 idle "done"
  [ "$status" -eq 0 ]
  [[ $output == *"planner is still working after 2 min"* ]]
  [[ ${lines[-1]} == idle ]]
  # there by the time Factory looks, past the timeout: no stall
  : >"$TMP/waits"
  printf idle >"$TMP/state"
  run wait_for planner 60000 idle "done"
  [ "$status" -eq 0 ]
  [[ ${lines[-1]} == idle ]]
  # past the timeout and not working: that is a stall
  : >"$TMP/waits"
  printf unknown >"$TMP/state"
  run wait_for planner 120000 idle "done"
  [ "$status" -eq 1 ]
  [[ $output == *"no idle done within 2 min and it is unknown"* ]]
}

@test "unblock and wait_for: each question the agent asks is announced and timed as the human's, and a wait on the human never times out" {
  fake_task
  : >"$TMP/waits"
  herdr() {
    case "$*" in
      "agent get"*) printf '{"result":{"agent":{"agent_status":"blocked"}}}' ;;
      "agent read"*) printf 'Which format?\nEnter to select · ↑/↓ to navigate · Esc to cancel\n' ;;
      "agent wait"*)
        printf '%s\n' "$*" >>"$TMP/waits"
        case $(wc -l <"$TMP/waits") in
          2) # the rest of the turn, which takes a while, then it asks again
            sleep 3
            printf '{"result":{"agent":{"agent_status":"blocked"}}}'
            ;;
          4) printf '{"result":{"agent":{"agent_status":"done"}}}' ;;
          *) printf '{"result":{"agent":{"agent_status":"working"}}}' ;;
        esac
        ;;
    esac
  }
  run unblock planner
  [ "$status" -eq 0 ]
  [ "$(grep -c 'planner is waiting for your input' <<<"$output")" -eq 2 ]
  # each wait on the human is theirs in factory stats, as a question await_answer sees is, and
  # only that wait: the rest of the turn is the agent's
  [ "$(jq -s '[.[] | select(.event == "question" and .agent == "planner")] | length' "$TMP/events.jsonl")" -eq 2 ]
  [ "$(jq -s '[.[] | select(.event == "question") | .secs] | max' "$TMP/events.jsonl")" -le 1 ]
  # a block over by the time Factory looks: the turn goes on to its end all the same
  : >"$TMP/waits"
  herdr() {
    case "$*" in
      "agent get"*) printf '{"result":{"agent":{"agent_status":"working"}}}' ;;
      "agent wait"*) printf 'x' >>"$TMP/waits" && printf '{"result":{"agent":{"agent_status":"done"}}}' ;;
    esac
  }
  unblock planner
  [ -s "$TMP/waits" ]
  # past the turn timeout, a question still open gets one reminder, and the wait goes on
  : >"$TMP/chunks"
  herdr() {
    case "$*" in
      "agent wait"*)
        printf 'x' >>"$TMP/chunks"
        if (($(wc -c <"$TMP/chunks") <= 3)); then
          printf '{"error":{"code":"timeout","message":"t"}}'
          return 1
        fi
        printf '{"result":{"agent":{"agent_status":"done"}}}'
        ;;
      "agent get"*) printf '{"result":{"agent":{"agent_status":"blocked"}}}' ;;
      "agent read"*) printf 'Enter to select · ↑/↓ to navigate · Esc to cancel\n' ;;
    esac
  }
  run wait_for planner 60000 idle "done"
  [ "$status" -eq 0 ]
  [ "$(grep -c 'planner is still waiting for your input after 1 min' <<<"$output")" -eq 1 ]
  [[ ${lines[-1]} == "done" ]]
}

@test "settle_dialogs: a question to the human is left alone, even with an option that reads like a startup dialog" {
  local screen
  fake_task
  : >"$TMP/keys"
  herdr() {
    case "$*" in
      "agent read"*) printf '%s\n' "$screen" ;;
      "agent send-keys"*) printf '%s\n' "$*" >>"$TMP/keys" ;;
      "agent get"*) printf '{"result":{"agent":{"agent_status":"blocked"}}}' ;;
      "agent wait"*) printf '{"result":{"agent":{"agent_status":"done"}}}' ;;
    esac
  }
  sleep() { :; }
  # as Claude Code drew it before 2.1.355, and since, in a narrow pane
  for screen in $' ☐ Risk\nGo on?\n❯ 1. Yes, I accept the risk\n  2. No\nEnter to select · ↑/↓ to navigate · Esc to cancel' \
    $'────\n  Ask · Risk\n  Go on?\n  ❯ 1. Yes, I accept the risk\n    2. No\n  esc to cancel'; do
    run settle_dialogs t-plan quiet
    [ "$status" -eq 0 ]
    run settle_dialogs t-plan
    [ "$status" -eq 0 ]
    [[ $output == *"t-plan is blocked on a dialog Factory could not clear; answer it in its pane"* ]]
    [ ! -s "$TMP/keys" ]
  done
}

@test "settle_dialogs: Claude Code's folder trust dialog gets its second option, though its footer is a question's" {
  : >"$TMP/keys"
  herdr() { # it goes with the Enter
    case "$*" in
      "agent read"*) grep -q ' enter$' "$TMP/keys" || printf '────\n Trust this folder?\n /tmp/toy\n ❯ No, exit\n   Yes, I trust this folder\n enter to confirm · esc to cancel\n' ;;
      "agent send-keys"*) printf '%s\n' "$*" >>"$TMP/keys" ;;
      "agent get"*) printf '{"result":{"agent":{"agent_status":"idle"}}}' ;;
    esac
  }
  sleep() { :; }
  run settle_dialogs t-plan
  [ "$status" -eq 0 ]
  [ "$(<"$TMP/keys")" = $'agent send-keys t-plan down\nagent send-keys t-plan enter' ]
}

@test "settle_dialogs: Codex resuming a session another Codex still holds retries with r until it opens" {
  herdr() { # the lock goes once r was pressed twice
    printf '%s\n' "$*" >>"$TMP/herdr.log"
    case "$*" in
      "agent read"*)
        if (($(grep -c '^agent send-keys t-review r$' "$TMP/herdr.log") < 2)); then
          printf '  🔒  This conversation is open in another app\n      Close it there and press R to continue here.\n   r retry   f fork   esc/^c/q exit\n'
        else
          printf '› Ask Codex to do anything\n'
        fi
        ;;
      *) printf '{"result":{"agent":{"agent_status":"idle"}}}' ;;
    esac
  }
  sleep() { :; }
  run settle_dialogs t-review
  [ "$status" -eq 0 ]
  [ "$(grep -c '^agent send-keys t-review r$' "$TMP/herdr.log")" -eq 2 ]
  [ "$(grep -c '^agent send-keys t-review f$' "$TMP/herdr.log")" -eq 0 ]
  [[ $output == *"t-review: its session is still held by another Codex; retrying (attempt 1)"* ]]
}

@test "settle_dialogs: a session Codex's background server holds on to goes on in a fork of it" {
  herdr() { # as on Blik's bk-995: the server keeps the lock for 30 minutes, until f forks
    printf '%s\n' "$*" >>"$TMP/herdr.log"
    case "$*" in
      "agent read"*)
        if grep -qx 'agent send-keys t-review f' "$TMP/herdr.log"; then
          printf '• Thread forked from 01a159d9-3f84-7172-96ad-6c8179453ccb\n• Fork created. You can continue here.\n› Ask Codex to do anything\n'
        else
          printf '  🔒  This conversation is open in another app\n      Close it there and press R to continue here.\n   r retry   f fork   esc/^c/q exit   ^t transcript\n'
        fi
        ;;
      *) printf '{"result":{"agent":{"agent_status":"idle"}}}' ;;
    esac
  }
  sleep() { :; }
  run settle_dialogs t-review
  [ "$status" -eq 0 ]
  [ "$(grep -c '^agent send-keys t-review r$' "$TMP/herdr.log")" -eq 2 ]
  [ "$(grep -c '^agent send-keys t-review f$' "$TMP/herdr.log")" -eq 1 ]
  [[ $output == *"t-review: its session is still held by another Codex; going on in a fork of it, its history kept (attempt 3)"* ]]
}

@test "settle_dialogs: Codex's folder trust dialog gets Enter, as the old one did" {
  fake_task
  : >"$TMP/keys"
  herdr() {
    case "$*" in
      "agent read"*)
        if [[ -s $TMP/keys ]]; then
          printf '› Ask Codex to do anything\n'
        else
          if [[ -n ${OLD_TRUST:-} ]]; then
            printf '  Do you trust the contents of this directory?\n› 1. Yes, continue\n  2. No, quit\n'
          else
            printf '  Folder access\n  Trust this folder? Codex can read, edit, and run files here, subject to your\n› 1. Trust and continue\n  2. Quit\n'
          fi
        fi
        ;;
      "agent send-keys"*) printf '%s\n' "$*" >>"$TMP/keys" ;;
      "agent get"*) printf '{"result":{"agent":{"agent_status":"idle"}}}' ;;
    esac
  }
  sleep() { :; }
  run settle_dialogs t-review
  [ "$status" -eq 0 ]
  [[ $output == *"t-review: accepting Codex trust dialog (attempt 1)"* ]]
  [ "$(cat "$TMP/keys")" = "agent send-keys t-review enter" ]
  # the old dialog's words
  : >"$TMP/keys"
  OLD_TRUST=1 run settle_dialogs t-review
  [ "$status" -eq 0 ]
  [[ $output == *"t-review: accepting Codex trust dialog (attempt 1)"* ]]
  [ "$(cat "$TMP/keys")" = "agent send-keys t-review enter" ]
}

@test "settle_dialogs: an unknown dialog goes to the human once and the run waits; a stuck start dies" {
  fake_task
  : >"$TMP/waits"
  : >"$TMP/keys"
  herdr() {
    case "$*" in
      "agent read"*)
        # once the human has answered, a known dialog follows
        if [[ -s $TMP/waits && ! -s $TMP/keys ]]; then
          printf '2 hooks need review\nPress enter to view hooks\n'
        else
          printf 'Something new?\n› 1. Yes\n'
        fi
        ;;
      "agent send-keys"*) printf '%s\n' "$*" >>"$TMP/keys" ;;
      "agent get"*) printf '{"result":{"agent":{"agent_status":"%s"}}}' "$(cat "$TMP/state")" ;;
      "agent wait"*)
        printf 'x' >>"$TMP/waits"
        printf '{"result":{"agent":{"agent_status":"idle"}}}'
        ;;
    esac
  }
  sleep() { :; }
  printf blocked >"$TMP/state"
  run settle_dialogs t-review
  [ "$status" -eq 0 ]
  [ "$(grep -c 'could not clear' <<<"$output")" -eq 1 ]
  [ -s "$TMP/waits" ]
  [ "$(cat "$TMP/keys")" = "agent send-keys t-review esc" ]
  : >"$TMP/waits"
  printf working >"$TMP/state"
  run settle_dialogs t-review
  [ "$status" -eq 1 ]
  [[ $output == *"t-review: still working, and nothing on its screen Factory knows to clear"* ]]
}

@test "live_agents: the named agents alive in a workspace, counted" {
  herdr() {
    printf '{"result":{"agents":[{"name":"t-plan","workspace_id":"w1"},{"name":"t-build","workspace_id":"w1"},{"name":"t-review","workspace_id":"w9"},{"name":null,"workspace_id":"w1"}]}}'
  }
  [ "$(live_agents w1 t-plan t-build t-review)" = 2 ]
  [ "$(live_agents w9 t-plan t-build t-review)" = 1 ]
  [ "$(live_agents w2 t-plan)" = 0 ]
}

@test "prime_shell: the setup runs in the worktree, and only its own mark counts, not one an agent that quit left on screen" {
  WT="$TMP/a wt"
  sleep() { :; }
  herdr() { # the screen keeps the marks earlier setups left; a setup the shell runs ($TMP/runs) adds its own
    case "$1 $2" in
      "pane run")
        printf '%s\n' "$4" >>"$TMP/ran"
        [[ ! -e $TMP/runs ]] || sed -nE "s/.*printf 'factory-ready-%s\\\\n' ([0-9]+)$/factory-ready-\1/p" <<<"$4" >>"$TMP/screen"
        ;;
      "pane wait-output") grep -qF -- "$4" "$TMP/screen" ;;
    esac
  }
  printf 'factory-ready\n' >"$TMP/screen" # an older Factory's mark
  touch "$TMP/runs"
  prime_shell p1
  [ "$(wc -l <"$TMP/ran")" -eq 1 ]
  [[ $(cat "$TMP/ran") == "cd $TMP/a\\ wt && . .factory/run/env.sh && clear && printf 'factory-ready-%s\\n' "* ]]
  rm "$TMP/runs" "$TMP/ran" # the shell swallows the setup: the marks on screen, its own last one too, do not pass
  run prime_shell p1
  [ "$status" -eq 1 ]
  [[ $output == *"pane p1: the shell does not run commands"* ]]
  [ "$(wc -l <"$TMP/ran")" -eq 3 ]
}

@test "start_or_adopt_agents: a fresh start stops where something runs in the builder's pane, or this run does; it types nothing there" {
  fake_task
  PLAN_AGENT=toy-1-plan BUILD_AGENT=toy-1-build REVIEW_AGENT=toy-1-review
  WS=w1 WT=$TMP BUILD_PANE=p1 FACTORY_HOME=$TMP/factory
  herdr() { # an editor runs in front in the builder's pane
    printf '%s\n' "$*" >>"$TMP/herdr.log"
    case "$*" in
      "agent list"*) printf '{"result":{"agents":[]}}' ;;
      "pane process-info"*) printf '{"result":{"process_info":{"foreground_process_group_id":7,"shell_pid":6}}}' ;;
      *) printf '{"result":{}}' ;;
    esac
  }
  sleep() { :; }
  run start_or_adopt_agents "$TMP/repo"
  [ "$status" -eq 1 ]
  [[ $output == *"something runs in the builder's pane p1, which a fresh start of the agents takes: end it, then rerun"* ]]
  [ "$(grep -c '^pane process-info --pane p1$' "$TMP/herdr.log")" -eq 10 ] # ten looks: a new shell may run something as it starts
  [ "$(grep -cE '^pane (close|split|rename|run|send)' "$TMP/herdr.log")" -eq 0 ]
  # this run is in the builder's pane: it says to rerun from another
  HERDR_PANE_ID=p1 run start_or_adopt_agents "$TMP/repo"
  [ "$status" -eq 1 ]
  [[ $output == *"this run is in the builder's pane p1, which a fresh start of the agents takes: rerun Factory from another pane or terminal"* ]]
}

@test "start_or_adopt_agents: fresh agents drop the marks of questions their predecessors left open; live ones keep them" {
  fake_task
  PLAN_AGENT=toy-1-plan BUILD_AGENT=toy-1-build REVIEW_AGENT=toy-1-review
  WS=w1 WT=$TMP BUILD_PANE=p0 FACTORY_HOME=$TMP/factory
  local run="$TMP/$RUN_DIR" tp="$TMP/transcript.jsonl" f
  mkdir -p "$run"
  : >"$tp" # the dead session's: the call, never its result
  printf 'toolu_1\t%s\n' "$tp" >"$run/asking-plan"
  printf 'toolu_2\t%s\n' "$tp" >"$run/asking-build"
  herdr() {
    case "$*" in
      "agent list"*) printf '{"result":{"agents":[]}}' ;;
      "pane list"*) printf '{"result":{"panes":[]}}' ;;
      "pane split"*) printf '{"result":{"pane":{"pane_id":"p1"}}}' ;;
      "pane process-info"*) printf '{"result":{"process_info":{"foreground_process_group_id":6,"shell_pid":6}}}' ;;
      *) printf '{"result":{}}' ;;
    esac
  }
  sleep() { :; }
  prime_shell() { :; }
  start_agent() { printf '%s\n' "$1" >>"$TMP/started"; }
  run start_or_adopt_agents "$TMP/repo"
  [ "$status" -eq 0 ]
  [ "$(paste -sd, "$TMP/started")" = toy-1-plan,toy-1-build,toy-1-review ]
  for f in "$run/asking-plan" "$run/asking-build"; do
    [ ! -e "$f" ]
  done
  # the task's live agents are adopted with their questions, which may still be open
  printf 'toolu_1\t%s\n' "$tp" >"$run/asking-plan"
  herdr() {
    case "$*" in
      "agent list"*) printf '{"result":{"agents":[{"name":"toy-1-plan","workspace_id":"w1"},{"name":"toy-1-build","workspace_id":"w1"},{"name":"toy-1-review","workspace_id":"w1"}]}}' ;;
      *) printf '{"result":{}}' ;;
    esac
  }
  settle_dialogs() { :; }
  run start_or_adopt_agents "$TMP/repo"
  [ "$status" -eq 0 ]
  [[ $output == *"reusing the live agents of toy-1"* ]]
  [ -e "$run/asking-plan" ]
}

@test "start_or_adopt_agents: one agent gone while the others live starts again in its own pane, with a new session; the live ones are kept" {
  make_repo
  fake_task
  PLAN_AGENT=toy-1-plan BUILD_AGENT=toy-1-build REVIEW_AGENT=toy-1-review
  WS=w1 WT=$TMP/wt BUILD_PANE=p1 FACTORY_HOME=$TMP/factory
  local run="$TMP/wt/$RUN_DIR" tp="$TMP/transcript.jsonl"
  mkdir -p "$run"
  : >"$tp" # the sessions' transcripts: the calls, never their results
  printf 'toolu_1\t%s\n' "$tp" >"$run/asking-plan"
  printf 'toolu_2\t%s\n' "$tp" >"$run/asking-build"
  herdr() { # the agents and panes the files hold; something runs in front in the panes $TMP/busy names
    printf '%s\n' "$*" >>"$TMP/herdr.log"
    case "$*" in
      "agent list"*) cat "$TMP/agents" ;;
      "pane list --workspace w1") cat "$TMP/panes" ;;
      "pane process-info --pane p8") printf '{"result":{"process_info":{"foreground_process_group_id":8,"shell_pid":8}}}' ;;
      "pane process-info --pane "*)
        if grep -qxF -- "${*: -1}" "$TMP/busy"; then
          printf '{"result":{"process_info":{"foreground_process_group_id":7,"shell_pid":6}}}'
        else
          printf '{"result":{"process_info":{"foreground_process_group_id":6,"shell_pid":6}}}'
        fi
        ;;
      *) printf '{"result":{}}' ;;
    esac
  }
  agents() { jq -nc '{result: {agents: [$ARGS.positional[] | {name: ., workspace_id: "w1"}]}}' --args "$@" >"$TMP/agents"; }
  settle_dialogs() { printf 'settled %s\n' "$*"; }
  relaunch_restored() { printf 'kept %s\n' "$1"; }
  prime_shell() { printf 'primed %s\n' "$1"; }
  start_agent() { printf 'started %s\n' "$*"; }
  set_color() { printf 'colour %s %s\n' "$1" "$2"; }
  raw_tty() { [[ $1 == /proc/6/fd/0 ]]; } # p8's shell runs a builtin with the terminal cooked
  # the reviewer quit: its pane is the one labelled so where the shell waits, not one an editor
  # runs in, nor one whose shell runs a builtin, nor the human's own
  agents toy-1-plan toy-1-build
  printf '%s' '{"result":{"panes":[{"pane_id":"p1","agent":"claude","label":"build"},{"pane_id":"p2","agent":"claude","label":"plan"},
    {"pane_id":"p4","agent":null},{"pane_id":"p9","agent":null,"label":"review"},{"pane_id":"p8","agent":null,"label":"review"},
    {"pane_id":"p3","agent":null,"label":"review"}]}}' >"$TMP/panes"
  printf 'p1\np2\np9\n' >"$TMP/busy"
  run start_or_adopt_agents "$REPO"
  [ "$status" -eq 0 ]
  [[ $output == *"reusing the live agents of toy-1"*"settled toy-1-plan quiet"*"kept plan"*"settled toy-1-build quiet"*"kept build"* ]]
  [[ $output == *"toy-1-review is gone; starting it again in its pane, with a new session"*"primed p3"*"started toy-1-review codex p3 -m $FACTORY_REVIEW_MODEL -a never"*"projects={\"$REPO\"={trust_level=\"trusted\"}}"* ]]
  [[ $output != *"codex p3 resume"* ]]
  [[ $output != *"colour"* ]]
  [ -e "$run/asking-plan" ]
  [ -e "$run/asking-build" ]
  [ -s "$run/env.sh" ]
  [ "$(grep -cE '^pane (close|split)' "$TMP/herdr.log")" -eq 0 ] # no pane closed or split
  # the planner quit: it starts again purple, with its dialog hooks; the question its session
  # had open went with it, the builder's did not
  agents toy-1-build toy-1-review
  printf '%s' '{"result":{"panes":[{"pane_id":"p1","agent":"claude","label":"build"},{"pane_id":"p2","agent":null,"label":"plan"},
    {"pane_id":"p3","agent":"codex","label":"review"}]}}' >"$TMP/panes"
  printf 'p1\np3\n' >"$TMP/busy"
  run start_or_adopt_agents "$REPO"
  [ "$status" -eq 0 ]
  [[ $output == *"started toy-1-plan claude p2 --model $FACTORY_PLAN_MODEL --effort $FACTORY_PLAN_EFFORT"*"--settings $run/hooks-plan.json --name plan"*"colour toy-1-plan purple"* ]]
  [ -s "$run/hooks-plan.json" ]
  [ ! -e "$run/asking-plan" ]
  [ -e "$run/asking-build" ]
  # the builder quit, and an editor runs in its pane: the run stops and says what to do
  printf 'toolu_3\t%s\n' "$tp" >"$run/asking-plan"
  agents toy-1-plan toy-1-review
  printf '%s' '{"result":{"panes":[{"pane_id":"p1","agent":null,"label":"build"},{"pane_id":"p2","agent":"claude","label":"plan"},
    {"pane_id":"p3","agent":"codex","label":"review"}]}}' >"$TMP/panes"
  printf 'p1\np2\np3\n' >"$TMP/busy"
  run start_or_adopt_agents "$REPO"
  [ "$status" -eq 1 ]
  [[ $output == *"toy-1-build is gone from workspace w1, and its pane runs something, or is gone too: end what runs there, then rerun; with the pane gone, quit the task's other agents (/exit in their panes), then rerun"* ]]
  [[ $output != *"started"* ]]
  [ -e "$run/asking-build" ]
  # what runs in the builder's pane is this run of Factory: it says to rerun from another
  HERDR_PANE_ID=p1 run start_or_adopt_agents "$REPO"
  [ "$status" -eq 1 ]
  [[ $output == *"toy-1-build is gone from workspace w1, and this run is in its pane (p1), where it starts again: rerun Factory from another pane or terminal"* ]]
  [[ $output != *"started"* ]]
  # with the editor ended, it starts again there, cyan
  printf 'p2\np3\n' >"$TMP/busy"
  run start_or_adopt_agents "$REPO"
  [ "$status" -eq 0 ]
  [[ $output == *"started toy-1-build claude p1 --model $FACTORY_BUILD_MODEL"*"colour toy-1-build cyan"* ]]
  [ ! -e "$run/asking-build" ]
  [ -e "$run/asking-plan" ]
}

@test "launched_with: what the agent's pane runs, told by its arguments" {
  herdr() {
    case "$*" in
      "agent get t-plan") printf '{"result":{"agent":{"pane_id":"w1:p2"}}}' ;;
      "pane process-info --pane w1:p2") cat "$TMP/info" ;;
      *) return 1 ;;
    esac
  }
  printf '{"result":{"process_info":{"foreground_processes":[{"argv":["claude","--effort","max","--settings","/r/hooks-plan.json"]}]}}}' >"$TMP/info"
  launched_with t-plan --effort max --settings /r/hooks-plan.json
  run launched_with t-plan --effort max --settings /r/hooks-build.json
  [ "$status" -eq 1 ]
  printf '{"result":{"process_info":{"foreground_processes":[{"argv":["claude","--resume","s-1"]}]}}}' >"$TMP/info"
  run launched_with t-plan --settings /r/hooks-plan.json # as Herdr restores it
  [ "$status" -eq 1 ]
  printf '{"result":{"process_info":{"foreground_processes":[]}}}' >"$TMP/info"
  run launched_with t-plan --settings /r/hooks-plan.json # nothing to tell by
  [ "$status" -eq 2 ]
  run launched_with t-gone --settings /r/hooks-plan.json
  [ "$status" -eq 2 ]
}

@test "start_or_adopt_agents: agents Herdr restored without Factory's arguments are started again with them, their sessions resumed" {
  make_repo
  fake_task
  PLAN_AGENT=toy-1-plan BUILD_AGENT=toy-1-build REVIEW_AGENT=toy-1-review
  WS=w1 WT=$TMP/wt BUILD_PANE=p1 FACTORY_HOME=$TMP/factory
  mkdir -p "$WT/$RUN_DIR"
  herdr() { # three live agents; a pane runs what $TMP/argv-<pane> says, its shell once the agent quit
    printf '%s\n' "$*" >>"$TMP/herdr.log"
    local pane
    case "$*" in
      "agent list"*) printf '{"result":{"agents":[{"name":"toy-1-plan","workspace_id":"w1"},{"name":"toy-1-build","workspace_id":"w1"},{"name":"toy-1-review","workspace_id":"w1"}]}}' ;;
      "agent get toy-1-plan") [[ ! -e $TMP/quit-p2 ]] && printf '{"result":{"agent":{"pane_id":"p2","agent_status":"idle","agent_session":{"value":"s-plan"}}}}' ;;
      "agent get toy-1-build") [[ ! -e $TMP/quit-p1 ]] && printf '{"result":{"agent":{"pane_id":"p1","agent_status":"idle","agent_session":{"value":"s-build"}}}}' ;;
      "agent get toy-1-review") [[ ! -e $TMP/quit-p3 ]] && printf '{"result":{"agent":{"pane_id":"p3","agent_status":"idle","agent_session":{"value":"s-review"}}}}' ;;
      "agent prompt toy-1-plan /exit") : >"$TMP/quit-p2" ;;
      "agent prompt toy-1-build /exit") : >"$TMP/quit-p1" ;;
      "agent prompt toy-1-review /quit") : >"$TMP/quit-p3" ;;
      "pane process-info --pane "*)
        pane=${*: -1}
        if [[ -e $TMP/quit-$pane ]]; then
          printf '{"result":{"process_info":{"foreground_process_group_id":9,"shell_pid":9,"foreground_processes":[{"argv":["bash"]}]}}}'
        else
          cat "$TMP/argv-$pane"
        fi
        ;;
      *) printf '{"result":{}}' ;;
    esac
  }
  argv() { jq -nc '{result: {process_info: {foreground_process_group_id: 5, shell_pid: 9, foreground_processes: [{argv: $ARGS.positional}]}}}' --args -- "$@"; }
  settle_dialogs() { :; }
  turn_ends() { printf 'turn of %s ended\n' "$1"; }
  prime_shell() { printf 'primed %s\n' "$1"; }
  start_agent() { printf 'started %s\n' "$*"; }
  prompt_box_up() { printf 'prompt box of %s\n' "$1"; }
  set_color() { printf 'colour %s %s\n' "$1" "$2"; }
  argv claude --resume s-plan >"$TMP/argv-p2"
  argv claude --resume s-build >"$TMP/argv-p1"
  argv codex resume s-review >"$TMP/argv-p3"
  run start_or_adopt_agents "$REPO"
  [ "$status" -eq 0 ]
  [[ $output == *"reusing the live agents of toy-1"* ]]
  [[ $output == *"toy-1-plan runs without the arguments Factory now gives it (Herdr restored it, or a setting changed); restarting it with them, its session resumed"* ]]
  [[ $output == *"turn of toy-1-plan ended"*"primed p2"*"started toy-1-plan claude p2 --resume s-plan --model $FACTORY_PLAN_MODEL --effort $FACTORY_PLAN_EFFORT --permission-mode $FACTORY_CLAUDE_PERMISSIONS --settings $WT/$RUN_DIR/hooks-plan.json --name plan"*"prompt box of toy-1-plan"* ]]
  [[ $output == *"started toy-1-build claude p1 --resume s-build --model $FACTORY_BUILD_MODEL --effort $FACTORY_BUILD_EFFORT"*"--settings $WT/$RUN_DIR/hooks-build.json --name build"*"prompt box of toy-1-build"* ]]
  [[ $output != *"colour"* ]] # the colour comes back with the session; a /color now could lose its Enter
  [[ $output == *"started toy-1-review codex p3 resume -m $FACTORY_REVIEW_MODEL -a never -s workspace-write --search -c"*" s-review"* ]]
  [[ $output == *" -c notice.hide_rate_limit_model_nudge=true "*" s-review"* ]] # no dialog near a limit for the next prompt's Enter to take
  [ "$(grep -c '^agent prompt' "$TMP/herdr.log")" -eq 3 ]
  [ -s "$WT/$RUN_DIR/hooks-plan.json" ]
  [ -s "$WT/$RUN_DIR/hooks-build.json" ]
  [ -s "$WT/$RUN_DIR/env.sh" ]
  # agents that run with Factory's arguments are left as they are
  rm -f "$TMP"/quit-* "$TMP/herdr.log"
  launch_args plan "$REPO"
  argv claude "${AGENT_ARGS[@]}" >"$TMP/argv-p2"
  launch_args build "$REPO"
  argv claude "${AGENT_ARGS[@]}" >"$TMP/argv-p1"
  launch_args review "$REPO"
  argv codex "${AGENT_ARGS[@]}" >"$TMP/argv-p3"
  run start_or_adopt_agents "$REPO"
  [ "$status" -eq 0 ]
  [[ $output != *"started"* ]]
  [ "$(grep -c '^agent prompt' "$TMP/herdr.log")" -eq 0 ]
  # with no session to resume, the planner goes on as it is, and shows no dialog that could not answer the gate
  argv claude --resume s-plan >"$TMP/argv-p2"
  herdr() {
    case "$*" in
      "agent list"*) printf '{"result":{"agents":[{"name":"toy-1-plan","workspace_id":"w1"},{"name":"toy-1-build","workspace_id":"w1"},{"name":"toy-1-review","workspace_id":"w1"}]}}' ;;
      "agent get toy-1-plan") printf '{"result":{"agent":{"pane_id":"p2","agent_status":"idle"}}}' ;;
      "pane process-info --pane p2") cat "$TMP/argv-p2" ;;
      *) printf '{"result":{}}' ;;
    esac
  }
  run start_or_adopt_agents "$REPO"
  [ "$status" -eq 0 ]
  [[ $output == *"toy-1-plan runs without the arguments Factory now gives it, and Herdr names no session of it to resume; it goes on as it is"* ]]
  [[ $output != *"started"* ]]
  [ ! -e "$WT/$RUN_DIR/hooks-plan.json" ]
  [ -e "$WT/$RUN_DIR/hooks-build.json" ]
  # one Herdr names no session of, but whose arguments do, resumes that one
  argv claude --resume 0f1e2d3c-4b5a-6978-8a9b-0c1d2e3f4a5b >"$TMP/argv-p2"
  herdr() {
    case "$*" in
      "agent list"*) printf '{"result":{"agents":[{"name":"toy-1-plan","workspace_id":"w1"},{"name":"toy-1-build","workspace_id":"w1"},{"name":"toy-1-review","workspace_id":"w1"}]}}' ;;
      "agent get toy-1-plan") [[ ! -e $TMP/quit-p2 ]] && printf '{"result":{"agent":{"pane_id":"p2","agent_status":"idle"}}}' ;;
      "agent prompt toy-1-plan /exit") : >"$TMP/quit-p2" ;;
      "pane process-info --pane p2")
        if [[ -e $TMP/quit-p2 ]]; then
          printf '{"result":{"process_info":{"foreground_process_group_id":9,"shell_pid":9}}}'
        else
          cat "$TMP/argv-p2"
        fi
        ;;
      *) printf '{"result":{}}' ;;
    esac
  }
  run start_or_adopt_agents "$REPO"
  [ "$status" -eq 0 ]
  [[ $output == *"started toy-1-plan claude p2 --resume 0f1e2d3c-4b5a-6978-8a9b-0c1d2e3f4a5b --model"* ]]
}

@test "start_agent: a startup that timed out, the command stuck in the shell's line editor, is cleared and tried again" {
  herdr() { # the first start times out as Herdr 0.8 reports it, the second comes up
    printf '%s\n' "$*" >>"$TMP/herdr.log"
    case "$*" in
      "agent start"*)
        if (($(grep -c '^agent start' "$TMP/herdr.log") < 2)); then
          printf '{"error":{"code":"timeout","message":"timed out waiting for agent startup"}}'
          return 1
        fi
        printf '{"result":{"type":"agent_started"}}'
        ;;
      *) printf '{"result":{}}' ;;
    esac
  }
  sleep() { :; }
  settle_dialogs() { :; }
  run start_agent t-plan claude w1:p2 --resume s-1 --name plan
  [ "$status" -eq 0 ]
  [[ $output == *"t-plan: startup timed out; clearing the pane's input line and retrying"* ]]
  [ "$(grep -c '^agent start t-plan --kind claude --pane w1:p2 --timeout 90000 -- --resume s-1 --name plan$' "$TMP/herdr.log")" -eq 2 ]
  grep -qx 'pane send-keys w1:p2 c-c' "$TMP/herdr.log"
  # another failure stops the run, with Herdr's words
  herdr() {
    printf '{"error":{"code":"agent_name_taken","message":"agent name t-plan is already used"}}'
    return 1
  }
  run start_agent t-plan claude w1:p2
  [ "$status" -eq 1 ]
  [[ $output == *"start t-plan: agent name t-plan is already used"* ]]
}

@test "prompt_box_up: a resumed Claude session is ready once its prompt box is drawn, not while its screen is the shell's" {
  herdr() { cat "$TMP/screen"; }
  sleep() { # time passes: a minute of loading, then the session draws its box
    printf 's' >>"$TMP/slept"
    if (($(wc -c <"$TMP/slept") == 3)); then
      printf '  ⎿  Wrote 17 lines\n\n────────────────── build ─\n❯ \n──────────────────\n  Opus 5.5 (xhigh)\n' >"$TMP/screen"
    fi
  }
  # loading: the shell's line, its own prompt a ❯ too, with the command it typed
  printf 'wt\n❯ claude --resume s-1 --model claude-opus-5-5 --effort xhigh\n' >"$TMP/screen"
  run prompt_box_up t-build
  [ "$status" -eq 0 ]
  [ "$(cat "$TMP/slept")" = sss ]
  [ -z "$output" ]
  # a box that never comes: a warning after a minute, and on
  printf 'wt\n❯ claude --resume s-1\n' >"$TMP/screen"
  sleep() { :; }
  run prompt_box_up t-build
  [ "$status" -eq 0 ]
  [[ $output == *"t-build: no prompt box after a minute; the next prompt may not go in"* ]]
}

@test "agent_quit: a quit command whose Enter was lost is cleared and sent again; one that never works stops the run" {
  herdr() { # the first /exit stays in the agent's input, the second quits it
    printf '%s\n' "$*" >>"$TMP/herdr.log"
    case "$*" in
      "agent prompt t-plan /exit")
        if (($(grep -c '^agent prompt' "$TMP/herdr.log") >= 2)); then : >"$TMP/quit"; fi
        ;;
      "pane process-info --pane p2")
        if [[ -e $TMP/quit ]]; then
          printf '{"result":{"process_info":{"foreground_process_group_id":9,"shell_pid":9}}}'
        else
          printf '{"result":{"process_info":{"foreground_process_group_id":5,"shell_pid":9}}}'
        fi
        ;;
      "agent get t-plan") [[ ! -e $TMP/quit ]] && printf '{"result":{"agent":{"pane_id":"p2"}}}' ;;
      *) printf '{"result":{}}' ;;
    esac
  }
  sleep() { :; }
  run agent_quit t-plan p2 claude
  [ "$status" -eq 0 ]
  [ "$(grep -c '^agent prompt t-plan /exit$' "$TMP/herdr.log")" -eq 2 ]
  [ "$(grep -c '^agent send-keys t-plan c-c$' "$TMP/herdr.log")" -eq 1 ]
  herdr() { # it never quits
    case "$*" in
      "agent get"*) printf '{"result":{"agent":{}}}' ;;
      *) printf '{"result":{"process_info":{"foreground_process_group_id":5,"shell_pid":9}}}' ;;
    esac
  }
  run agent_quit t-plan p2 claude
  [ "$status" -eq 1 ]
  [[ $output == *"t-plan did not quit to be started again; look at its pane"* ]]
}

@test "bd_json: bd's JSON read through the envelope bd 2.0 makes its default, or as bd 1 gives it" {
  bd() {
    printf 'envelope=%s args=%s\n' "${BD_JSON_ENVELOPE:-unset}" "$*" >>"$TMP/bd.log"
    cat "$TMP/out"
  }
  printf '{"data":[{"id":"toy-1"}],"schema_version":1}\n' >"$TMP/out"
  [ "$(bd_json "$TMP" list -n 0 | jq -c .)" = '[{"id":"toy-1"}]' ]
  [ "$(cat "$TMP/bd.log")" = "envelope=1 args=-C $TMP list -n 0 --json" ] # opted in, so bd 1 prints no notice
  printf '[{"id":"toy-1"}]\n' >"$TMP/out"                                 # no envelope
  [ "$(bd_json "$TMP" list -n 0 | jq -c .)" = '[{"id":"toy-1"}]' ]
  printf '{"data":{"error":"no issues found"},"schema_version":1}\n' >"$TMP/out" # an error, as bd 1 gave it unwrapped
  [ "$(bd_json "$TMP" show toy-9 | jq -c .)" = '{"error":"no issues found"}' ]
  bd() { # bd's failure stays the call's
    printf '{"data":{"error":"no issues found"},"schema_version":1}\n'
    return 1
  }
  run bd_json "$TMP" show toy-9
  [ "$status" -eq 1 ]
  bd() { printf '{"data":[{"id":"toy-1","title":"Add CSV export"}],"schema_version":1}\n'; }
  [ "$(bd_field "$TMP" toy-1 .title)" = "Add CSV export" ]
}

@test "guard: a repo's own .factory/guardrails.txt replaces the default list" {
  make_repo
  printf 'FORBIDDEN_WORD\n' >"$REPO/.factory/guardrails.txt"
  commit_all "own rules"
  local pipe='||'
  printf 'run_thing %s true\nFORBIDDEN_WORD here\n' "$pipe" >"$REPO/run.sh"
  commit_all bad
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"FORBIDDEN_WORD"* ]]
  [[ $output != *"run_thing"* ]]
  [[ $output == *"(see $REPO/.factory/guardrails.txt)"* ]]
}

@test "task_order: blockers first, then in progress, priority and oldest, as bd 1.3's ready; a cycle ends the walk" {
  run task_order <<'JSON'
[{"id":"t-c","title":"c","status":"open","priority":2,"created_at":"2026-10-01T00:00:03Z","dependencies":[{"depends_on_id":"t-b","type":"blocks"}]},
 {"id":"t-b","title":"b","status":"open","priority":2,"created_at":"2026-10-01T00:00:02Z","dependencies":[{"depends_on_id":"t-a","type":"blocks"},{"depends_on_id":"t-closed","type":"blocks"}]},
 {"id":"t-a","title":"a","status":"open","priority":2,"created_at":"2026-10-01T00:00:09Z"},
 {"id":"t-p","title":"p","status":"open","priority":1,"created_at":"2026-10-01T00:00:08Z"},
 {"id":"t-w","title":"w","status":"in_progress","priority":3,"created_at":"2026-10-01T00:00:07Z"},
 {"id":"t-r","title":"r","status":"open","priority":2,"created_at":"2026-10-01T00:00:01Z","dependencies":[{"depends_on_id":"t-c","type":"related"}]},
 {"id":"t-z","title":"z","status":"open","priority":3,"created_at":"2026-10-01T00:00:00Z"}]
JSON
  [ "$status" -eq 0 ]
  [ "$output" = $'◐ t-w ● P3 w\n○ t-p ● P1 p\n○ t-r ● P2 r\n○ t-a ● P2 a\n○ t-b ● P2 b\n○ t-c ● P2 c\n○ t-z ● P3 z' ]
  run task_order <<'JSON'
[{"id":"t-x","title":"x","status":"open","priority":2,"created_at":"2","dependencies":[{"depends_on_id":"t-y","type":"blocks"}]},
 {"id":"t-y","title":"y","status":"open","priority":2,"created_at":"1","dependencies":[{"depends_on_id":"t-x","type":"blocks"}]},
 {"id":"t-z","title":"z","status":"open","priority":2,"created_at":"3"}]
JSON
  [ "$output" = $'○ t-z ● P2 z\n○ t-y ● P2 y\n○ t-x ● P2 x' ]
  run task_order 1 <<<'[{"id":"t-1","title":"one","status":"in_progress","priority":0,"created_at":"1"}]'
  [ "$output" = $'\e[38;2;255;180;84m◐\e[m t-1 \e[1;38;2;240;113;120m● P0\e[m one' ]
}

@test "task_order: a parent's and conditional blockers count; tasks next skips come last" {
  run task_order <<'JSON'
[{"id":"t-e","title":"e","status":"open","priority":3,"created_at":"1","dependencies":[{"depends_on_id":"t-q","type":"blocks"}]},
 {"id":"t-q","title":"q","status":"open","priority":3,"created_at":"2"},
 {"id":"t-k","title":"k","status":"open","priority":0,"created_at":"3","dependencies":[{"depends_on_id":"t-e","type":"parent-child"}]},
 {"id":"t-g","title":"g","status":"open","priority":0,"created_at":"4","dependencies":[{"depends_on_id":"t-q","type":"conditional-blocks"}]},
 {"id":"t-d","title":"d","status":"deferred","priority":0,"created_at":"5"},
 {"id":"t-h","title":"h","status":"hooked","priority":0,"created_at":"6"}]
JSON
  [ "$output" = $'○ t-q ● P3 q\n○ t-k ● P0 k\n○ t-g ● P0 g\n○ t-e ● P3 e\n❄ t-d ● P0 d\n◇ t-h ● P0 h' ]
}

@test "cmd_tasks: the open tasks in order without arguments, bd list as it is with them" {
  make_repo
  mkdir -p "$REPO/.beads"
  bd() {
    printf '%s\n' "$*" >>"$TMP/bd.log"
    printf '[{"id":"t-2","title":"two","status":"open","priority":2,"created_at":"2","dependencies":[{"depends_on_id":"t-1","type":"blocks"}]},{"id":"t-1","title":"one","status":"open","priority":2,"created_at":"1"}]'
  }
  run cmd_tasks "$REPO"
  [ "$status" -eq 0 ]
  [ "$output" = $'○ t-1 ● P2 one\n○ t-2 ● P2 two' ]
  run cmd_tasks "$REPO" --all
  [ "$(cat "$TMP/bd.log")" = "-C $REPO list -n 0 --json"$'\n'"-C $REPO list --all" ]
  bd() { printf '[]'; }
  run cmd_tasks "$REPO"
  [ "$status" -eq 0 ]
  [[ $output == *"no open tasks in $REPO"* ]]
}

@test "cmd_next: chooses and claims under a lock, so two in parallel never take one bead; what stops it before its claim, as a bd that fails, says so with 4" {
  make_repo
  DIE_STATUS=4 # as main sets it for a factory next
  run cmd_next "$REPO"
  [ "$status" -eq 4 ]
  [[ $output == *"no beads in $REPO"* ]]
  mkdir "$REPO/.beads"
  bd() {
    printf '%s\n' "$*" >>"$TMP/bd.log"
    printf '[]'
  }
  # a repo without a gate stops before a task is claimed, which would be left in progress
  mv "$REPO/.factory/gate" "$TMP/gate"
  run cmd_next "$REPO"
  [ "$status" -eq 4 ]
  [[ $output == *"no gate for $REPO"* ]]
  [ ! -e "$TMP/bd.log" ]
  mv "$TMP/gate" "$REPO/.factory/gate"
  run cmd_next "$REPO"
  [ "$status" -eq 3 ]
  grep -q 'ready -n 0 --json' "$TMP/bd.log"
  bd() { printf 'database is locked\n' >&2 && return 1; }
  run cmd_next "$REPO"
  [ "$status" -eq 4 ] # no task claimed, which ends a queue
  [[ $output == *"database is locked"*"bd could not list the ready tasks in $REPO"* ]]
  # so too as the script, as factory queue runs it: a die in claim_next's subshell ends it by
  # die's signal, and its own checks before the claim, a knob's name in .factory/env say, too
  mkdir "$TMP/bin"
  printf '#!/bin/sh\nexit 1\n' >"$TMP/bin/bd"
  printf '#!/bin/sh\n' >"$TMP/bin/herdr"
  cp "$TMP/bin/herdr" "$TMP/bin/claude"
  cp "$TMP/bin/herdr" "$TMP/bin/codex"
  chmod +x "$TMP/bin"/*
  PATH=$TMP/bin:$PATH run "$BATS_TEST_DIRNAME/../factory" next "$REPO"
  [ "$status" -eq 4 ]
  [[ $output == *"bd could not list the ready tasks in $REPO"* ]]
  printf 'FACTORY_REQUIRE_TEST=0\n' >"$REPO/.factory/env"
  PATH=$TMP/bin:$PATH run "$BATS_TEST_DIRNAME/../factory" next "$REPO"
  [ "$status" -eq 4 ]
  [[ $output == *"FACTORY_REQUIRE_TEST is not a knob"* ]]
  rm "$REPO/.factory/env"
  # past the claim, a die in a subshell of the task's run is a task that stopped: 1, not 4
  run bash -c 'source "$1"; FACTORY_PID=$$; trap "exit \$DIE_STATUS" USR1; need_all() { :; }; herdr() { :; }; bd() { [[ $* != *ready* ]] || printf "[{\"id\":\"toy-b\"}]"; }; run_task() { local x; x=$(die boom); }; main next "$2"' _ "$BATS_TEST_DIRNAME/../factory" "$REPO"
  [ "$status" -eq 1 ]
  [[ $output == *"boom"* ]]
  # another factory next holds the lock: this one waits for it, then claims
  bd() {
    printf '%s\n' "$*" >>"$TMP/bd.log"
    case "$*" in
      *ready*) printf '[{"id":"toy-b"}]' ;;
      *show*) printf '{"id":"toy-b"}' ;;
    esac
  }
  mkdir -p "$(repo_state "$REPO")"
  exec 8>"$(repo_state "$REPO")/next.lock"
  flock 8
  claim_next "$REPO" >"$TMP/claimed" 2>"$TMP/err" 3>&- 8>&- &
  poll 100 0.1 grep -q 'waiting for another factory next' "$TMP/err"
  run -1 grep -q 'toy-b --claim' "$TMP/bd.log"
  flock -u 8
  wait
  [ "$(cat "$TMP/claimed")" = toy-b ]
  grep -q 'update toy-b --claim' "$TMP/bd.log"
  # a task another bd user holds is skipped for the next one: claimed since bd listed it, or
  # assigned to them, which bd ready lists all the same
  bd() {
    case "$*" in
      *ready*) printf '[{"id":"toy-a"},{"id":"toy-b"}]' ;;
      *"update toy-a --claim"*) return 1 ;;
      *"show toy-a"*) printf '{"id":"toy-a","status":"%s","assignee":%s}' "$A_STATUS" "$A_ASSIGNEE" ;;
    esac
  }
  run_task() { printf 'ran %s\n' "$2"; }
  A_STATUS=in_progress A_ASSIGNEE='"alice"'
  run cmd_next "$REPO"
  [ "$status" -eq 0 ]
  [[ $output == *"skipping toy-a: not open to a claim (in_progress)"*"ran toy-b"* ]]
  A_STATUS=open
  run cmd_next "$REPO"
  [ "$status" -eq 0 ]
  [[ $output == *"skipping toy-a: not open to a claim (assigned to alice)"*"ran toy-b"* ]]
  # while the task is still open and no one's, the claim failed
  A_ASSIGNEE=null
  run cmd_next "$REPO"
  [ "$status" -eq 4 ]
  [[ $output == *"bd could not claim toy-a in $REPO"* ]]
  [[ $output != *"ran toy"* ]]
}

@test "claim_next: bd gets no fd of the lock, so what bd leaves running after it exits holds none" {
  make_repo
  bd() {
    sleep 30 >/dev/null 2>&1 3>&- & # as bd leaves a process running, with the fds it was given
    printf '%s\n' "$!" >>"$TMP/left"
    case "$*" in
      *ready*) printf '[{"id":"toy-b"}]' ;;
      *show*) printf '{"id":"toy-b"}' ;;
    esac
  }
  : >"$TMP/left"
  run claim_next "$REPO"
  local claimed=$output
  run flock -n "$(repo_state "$REPO")/next.lock" true # free for the next factory next
  xargs -r kill <"$TMP/left"
  [ "$claimed" = toy-b ]
  [ "$status" -eq 0 ]
}

@test "claim_next: claims nothing from a checkout on no branch, nor, for a pull request, from one on a branch origin lacks" {
  make_repo
  add_origin
  bd() {
    printf '%s\n' "$*" >>"$TMP/bd.log"
    case "$*" in
      *ready*) printf '[{"id":"toy-b"}]' ;;
      *show*) printf '{"id":"toy-b"}' ;;
    esac
  }
  git -C "$REPO" checkout -q -b local-only
  FACTORY_PR=1 run claim_next "$REPO"
  [ "$status" -eq 1 ]
  [[ $output == *"the task's base, local-only, is no branch on origin"* ]]
  git -C "$REPO" checkout -q --detach
  run claim_next "$REPO"
  [ "$status" -eq 1 ]
  [[ $output == *"$REPO is on no branch"* ]]
  [ ! -e "$TMP/bd.log" ]
  git -C "$REPO" checkout -q local-only
  run claim_next "$REPO" # no pull request, no need of origin
  [ "$output" = toy-b ]
}

@test "cmd_next: skips a ready task that builds on a branch not merged yet for the next one; none left is nothing ready" {
  make_repo
  git -C "$REPO" checkout -q -b factory/toy-u-open main
  printf 'u\n' >"$REPO/u.txt"
  commit_all u
  git -C "$REPO" checkout -q main
  mkdir "$REPO/.beads"
  gh() { return 1; } # no pull request
  B_DEPS='[]'
  bd() {
    printf '%s\n' "$*" >>"$TMP/bd.log"
    case "$*" in
      *ready*) printf '[{"id":"toy-a"},{"id":"toy-b"}]' ;;
      *"show toy-a"*) printf '{"id":"toy-a","dependencies":[{"id":"toy-u","status":"closed","dependency_type":"blocks"}]}' ;;
      *"show toy-b"*) printf '{"id":"toy-b","dependencies":%s}' "$B_DEPS" ;;
    esac
  }
  run_task() { printf 'ran %s\n' "$2"; }
  run cmd_next "$REPO"
  [ "$status" -eq 0 ]
  [[ $output == *"skipping toy-a: it builds on toy-u (factory/toy-u-open), not merged into main yet"*"ran toy-b"* ]]
  grep -q 'update toy-b --claim' "$TMP/bd.log"
  run -1 grep -q 'update toy-a' "$TMP/bd.log"
  B_DEPS='[{"id":"toy-u","status":"closed","dependency_type":"blocks"}]'
  run cmd_next "$REPO"
  [ "$status" -eq 3 ]
  [[ $output == *"skipping toy-a"*"skipping toy-b"*"nothing ready in $REPO"* ]]
  [[ $output != *"ran toy"* ]]
  # a task bd cannot show is no task without blockers
  rm "$TMP/bd.log"
  bd() {
    printf '%s\n' "$*" >>"$TMP/bd.log"
    case "$*" in
      *ready*) printf '[{"id":"toy-a"}]' ;;
      *show*) printf 'database is locked\n' >&2 && return 1 ;;
    esac
  }
  run cmd_next "$REPO"
  [ "$status" -eq 4 ]
  [[ $output == *"bd could not show toy-a in $REPO, to read the tasks it builds on"* ]]
  run -1 grep -q -- '--claim' "$TMP/bd.log"
}

@test "cmd_queue: each task a factory next of its own, with the flags; goes on past a failed one, stops when none is ready, at max, on an interrupt, or on a next that stopped before its claim" {
  make_repo
  mkdir "$REPO/.beads"
  mkdir "$TMP/fy"
  cat >"$TMP/fy/factory" <<'EOF'
#!/usr/bin/env bash
# factory next, scripted: the next status from the file, 3 once it is used up
rc=$(head -n 1 "$TMP/rcs")
sed -i 1d "$TMP/rcs"
printf '%s %s pr=%s approval=%s\n' "$1" "$2" "$FACTORY_PR" "$FACTORY_APPROVAL"
exit "${rc:-3}"
EOF
  chmod +x "$TMP/fy/factory"
  export TMP
  FACTORY_HOME=$TMP/fy FACTORY_PR=1 FACTORY_APPROVAL=auto
  printf '%s\n' 0 2 3 0 >"$TMP/rcs"
  run cmd_queue "$REPO"
  [ "$status" -eq 0 ]
  [ "$(grep -c "^next $REPO pr=1 approval=auto" <<<"$output")" -eq 3 ]
  [[ $output == *"task stopped with status 2; continuing"*"queue finished after 2 task(s)"* ]]
  printf '%s\n' 0 0 0 >"$TMP/rcs"
  run cmd_queue "$REPO" 2
  [ "$(grep -c "^next $REPO" <<<"$output")" -eq 2 ]
  [[ $output == *"queue finished after 2 task(s)"* ]]
  printf '%s\n' 0 130 0 >"$TMP/rcs"
  run cmd_queue "$REPO"
  [ "$status" -eq 130 ]
  [ "$(grep -c "^next $REPO" <<<"$output")" -eq 2 ]
  [[ $output == *"queue interrupted after 1 task(s)"* ]]
  # a next that stopped before its claim, as when bd fails, would be followed by more of the same
  printf '%s\n' 0 4 0 >"$TMP/rcs"
  run cmd_queue "$REPO"
  [ "$status" -eq 1 ]
  [ "$(grep -c "^next $REPO" <<<"$output")" -eq 2 ]
  [[ $output == *"factory next stopped before it claimed a task in $REPO (above); queue ended after 1 task(s)"* ]]
  # what would stop the first factory next before its claim ends the queue before it
  rm -r "$REPO/.beads"
  printf '%s\n' 0 0 >"$TMP/rcs"
  run cmd_queue "$REPO"
  [ "$status" -eq 1 ]
  [[ $output == *"no beads in $REPO"* ]]
  [[ $output != *"next $REPO"* ]]
  mkdir "$REPO/.beads"
  rm "$REPO/.factory/gate"
  run cmd_queue "$REPO"
  [ "$status" -eq 1 ]
  [[ $output == *"no gate for $REPO"* ]]
  [[ $output != *"next $REPO"* ]]
}

@test "rebase_onto_base: a rebase that fails for no conflict stops with git's error, the builder not asked" {
  make_repo
  add_origin
  on_work_branch
  GATE=true
  git -C "$REPO" checkout -q main
  printf 'other\n' >"$REPO/other.txt"
  commit_all "base moves"
  git -C "$REPO" push -q origin main
  git -C "$REPO" checkout -q work
  printf 'mine\n' >"$REPO/mine.txt"
  commit_all work
  : >"$REPO/.git/index.lock" # as a git that died leaves it
  ask() { printf 'asked the builder\n'; }
  run rebase_onto_base builder
  [ "$status" -eq 1 ]
  [[ $output == *"could not rebase work onto origin's main in $REPO: "*"index.lock"* ]]
  [[ $output != *"asked the builder"* ]]
}

@test "cmd_pr: a bead bd cannot show stops it with a word" {
  make_repo
  mkdir "$REPO/.beads"
  bd() { printf 'database is locked\n' >&2 && return 1; }
  run cmd_pr "$REPO" toy-9
  [ "$status" -eq 1 ]
  [[ $output == *"bd cannot show toy-9 in $REPO"* ]]
}

@test "cmd_doctor: a guardrails file that is not there is MISSING, as flock would be" {
  herdr() { return 1; } # this machine's server stays out of it,
  bash() { return 0; }  # and so do its login profile and its bd
  GUARDRAILS=$TMP/nowhere.txt run cmd_doctor
  [ "$status" -eq 1 ]
  [[ $output == *"MISSING  guardrails $TMP/nowhere.txt (not beside the script: link the script from its checkout"* ]]
  [[ $output == *"ok       flock"* ]]
}

@test "cmd_doctor: perl, whose clock keeps the machine's sleep out of factory stats, is ok or absent" {
  herdr() { return 1; } # this machine's server stays out of it,
  bash() { return 0; }  # and so do its login profile and its bd
  awake_secs() { echo 5000; }
  run cmd_doctor
  [[ $output == *"ok       perl"* ]]
  awake_secs() { return 1; }
  run cmd_doctor
  [[ $output == *"absent   perl (factory stats then counts the time the machine slept)"* ]]
}

@test "cmd_doctor: bd from a fresh login shell is named with its version, and one other than Factory's pin is told" {
  herdr() { return 1; } # this machine's server stays out of it, and so does its login profile
  bash() { printf 'bd version %s (7ef2fd05e: HEAD@7ef2fd05eb0c)\n' "$BD_V"; }
  bd_pin() { echo 1.3.4; }
  BD_V=1.3.4 run cmd_doctor
  [[ $output == *"ok       bd 1.3.4 from a fresh login shell"* ]]
  [[ $output != *differs* ]]
  # a difference is no failure: Factory runs on bd 1.2 as well
  BD_V=1.2.2 run cmd_doctor
  [[ $output == *"differs  bd 1.2.2 from a fresh login shell, not the 1.3.4 Factory pins (see the README's Install)"* ]]
  [[ $output != *"MISSING  bd"* ]]
  # a bd that does not say its version, or a Factory with no pin, is only named
  BD_V=dev run cmd_doctor
  [[ $output == *"ok       bd from a fresh login shell"* ]]
  bd_pin() { :; }
  BD_V=1.2.2 run cmd_doctor
  [[ $output == *"ok       bd 1.2.2 from a fresh login shell"* ]]
  bash() { return 1; }
  run cmd_doctor
  [ "$status" -eq 1 ]
  [[ $output == *"MISSING  bd from a fresh login shell (agents will not be able to use beads)"* ]]
}

@test "bd_pin: the bd version Factory's mise.toml pins, in either form mise takes, and nothing without one" {
  [[ $(bd_pin) =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] # Factory's own mise.toml, so cmd_doctor's check stays alive
  FACTORY_HOME=$TMP
  printf '[tools]\nuv = "0.13.7"\n"github:gastownhall/beads" = "1.3.4"\n' >"$TMP/mise.toml"
  [ "$(bd_pin)" = 1.3.4 ]
  printf '[tools]\n"ubi:gastownhall/beads" = { version = "1.3.2", exe = "bd" }\n' >"$TMP/mise.toml"
  [ "$(bd_pin)" = 1.3.2 ]
  rm "$TMP/mise.toml"
  [ -z "$(bd_pin)" ]
}

@test "rebase_onto_base: up to date, clean rebase, and conflicts handed to the builder" {
  make_repo
  add_origin
  on_work_branch
  GATE=true
  # up to date: nothing to do
  rebase_onto_base builder
  # origin's base moves on another file: clean rebase, measured from there on
  git -C "$REPO" checkout -q main
  printf 'other\n' >"$REPO/other.txt"
  commit_all "base moves"
  git -C "$REPO" push -q origin main
  git -C "$REPO" checkout -q work
  printf 'mine\n' >"$REPO/mine.txt"
  commit_all "work"
  run rebase_onto_base builder
  [ "$status" -eq 0 ]
  git -C "$REPO" merge-base --is-ancestor main work
  [ "$(cat "$TASK_STATE/base")" = "$(git -C "$REPO" rev-parse main) refs/remotes/origin/main" ]
  # base changes the same line: conflict, the stubbed builder resolves it
  git -C "$REPO" checkout -q main
  printf 'echo base\n' >"$REPO/run.sh"
  commit_all "base edits run.sh"
  git -C "$REPO" push -q origin main
  git -C "$REPO" checkout -q work
  printf 'echo work\n' >"$REPO/run.sh"
  commit_all "work edits run.sh"
  ask() {
    printf 'echo both\n' >"$REPO/run.sh"
    git -C "$REPO" add run.sh
    GIT_EDITOR=true git -C "$REPO" rebase --continue >/dev/null 2>&1
  }
  run rebase_onto_base builder
  [ "$status" -eq 0 ]
  [[ $output == *"rebase conflicts in: run.sh"* ]]
  [ "$(cat "$REPO/run.sh")" = "echo both" ]
  git -C "$REPO" merge-base --is-ancestor main work
  # a builder that leaves the rebase unfinished is an error
  git -C "$REPO" checkout -q main
  printf 'echo base2\n' >"$REPO/run.sh"
  commit_all "base again"
  git -C "$REPO" push -q origin main
  git -C "$REPO" checkout -q work
  printf 'echo work2\n' >"$REPO/run.sh"
  commit_all "work again"
  ask() { :; }
  run rebase_onto_base builder
  [ "$status" -eq 1 ]
  [[ $output == *"still in progress"* ]]
  git -C "$REPO" rebase --abort
}

@test "rebase_onto_base: a conflict rerere resolves as before still goes to the builder, though the git config has rerere stage it" {
  make_repo
  add_origin
  on_work_branch
  GATE=true
  git -C "$REPO" config rerere.enabled true
  git -C "$REPO" config rerere.autoUpdate true
  git -C "$REPO" checkout -q main
  printf 'echo base\n' >"$REPO/run.sh"
  commit_all "base edits run.sh"
  git -C "$REPO" push -q origin main
  git -C "$REPO" checkout -q work
  printf 'echo work\n' >"$REPO/run.sh"
  commit_all "work edits run.sh"
  local before
  before=$(git -C "$REPO" rev-parse work)
  cp "$TASK_STATE/base" "$TMP/base"
  ask() {
    printf 'asked the builder\n'
    cp "$REPO/run.sh" "$TMP/handed" # what the builder is handed, before it resolves
    printf 'echo both\n' >"$REPO/run.sh"
    git -C "$REPO" add run.sh
    GIT_EDITOR=true git -C "$REPO" rebase --continue >/dev/null 2>&1
  }
  rebase_onto_base builder >/dev/null 2>&1 # rerere records the builder's resolution
  # the branch back where it was, as for a second try: rerere has the resolution at hand
  git -C "$REPO" reset -q --hard "$before"
  cp "$TMP/base" "$TASK_STATE/base"
  run rebase_onto_base builder
  [ "$status" -eq 0 ]
  [[ $output == *"rebase conflicts in: run.sh; asking the builder"*"asked the builder"* ]]
  [ "$(cat "$TMP/handed")" = "echo both" ] # rerere's replay of the first resolution
  git -C "$REPO" merge-base --is-ancestor main work
}

@test "base_ref: after the pull request's rebase, origin's main, not the stale local one" {
  make_repo
  add_origin
  on_work_branch
  # upstream main touches a protected file; local main stays behind
  upstream .factory/gate $'#!/bin/sh\nexit 0 # stricter\n' "upstream touches the gate"
  printf 'mine\n' >"$REPO/mine.txt"
  commit_all "work"
  [ "$(base_ref)" = refs/heads/main ]
  GATE=true
  rebase_onto_base builder
  [ "$(base_ref)" = refs/remotes/origin/main ] # origin's, as Factory fetched it
  run guard_check "$REPO" main
  [ "$status" -eq 1 ]
  [[ $output == *"protected path changed: .factory/gate"* ]]
  run_gate() { :; }
  gate_then_guards builder rebase-pr
  # origin moves on again and is fetched (a sibling task does that) while local main stays stale
  upstream later.txt $'later\n' "upstream moves on"
  git -C "$REPO" fetch -q origin main
  [ "$(base_ref)" = refs/remotes/origin/main ] # where the branch forks off it too
  gate_then_guards builder copilot-1
}

@test "guard_branch: a branch that took in newer commits of origin's base is measured from the newest it holds, origin out of reach or not; a commit merged from a main that lacks them counts as the branch's" {
  make_repo
  add_origin
  task_opened
  printf 'echo x\n' >"$TMP/wt-9/run.sh"
  git -C "$TMP/wt-9" commit -qam work
  # a teammate's change to the gate lands on origin's main, and the branch merges it; origin is
  # out of reach by the time the guardrails run, as on a train
  upstream .factory/gate $'#!/bin/sh\nexit 0 # stricter\n' "upstream touches the gate"
  git -C "$TMP/wt-9" fetch -q origin
  git -C "$TMP/wt-9" merge -q --no-edit origin/main
  git -C "$REPO" remote set-url origin "$TMP/nowhere.git"
  gate_branch "$TMP/gate.log"
  run guard_branch
  [ "$status" -eq 0 ]
  [[ $output == *"took in newer commits of main"* ]]
  [ "$(cat "$TASK_STATE/base")" = "$(git -C "$TMP/other" rev-parse HEAD) refs/remotes/origin/main" ]
  [ "$(cat "$TASK_STATE/guarded")" = "$(git -C "$TMP/wt-9" rev-parse HEAD)" ]
  # a commit on your main, which lacks the teammate's that the branch is now measured from,
  # merged: it is not on top of that base, so it counts as the branch's
  git -C "$REPO" checkout -q main
  printf 'relaxed\n' >"$REPO/.factory/rules"
  commit_all "a rule on main"
  git -C "$TMP/wt-9" merge -q --no-edit main
  gate_branch "$TMP/gate.log"
  run guard_branch
  [ "$status" -eq 1 ]
  [[ $output == *"protected path changed: .factory/rules"* ]]
  [[ $output != *".factory/gate"* ]]
}

@test "guard_branch: a fix of yours on main, not pushed, that the builder merges is not the branch's; a pull request waits for its push" {
  make_repo
  add_origin
  task_opened
  local base
  base=$(<"$TASK_STATE/base")
  printf 'echo x\n' >"$TMP/wt-9/run.sh"
  git -C "$TMP/wt-9" commit -qam work
  # you fix the gate on your main and have not pushed it yet; the builder merges your main
  printf '#!/bin/sh\nexit 0 # fixed\n' >"$REPO/.factory/gate"
  commit_all "your fix"
  git -C "$TMP/wt-9" merge -q --no-edit main
  gate_branch "$TMP/gate.log"
  run guard_branch
  [ "$status" -eq 0 ]
  [[ $output == *"took in newer commits of main"* ]]
  [ "$(<"$TASK_STATE/base")" = "$base" ] # read anew on each check while origin lacks it
  # the reviewers read the branch from it as well
  [[ $(review_prompt 1) == *"git diff $(git -C "$REPO" rev-parse main)...HEAD"* ]]
  # the pull request's rebase asks you to push it first, and goes on once you have
  run rebase_onto_base builder
  [ "$status" -eq 1 ]
  [[ $output == *"such as ones on your main you have not pushed"* ]]
  git -C "$REPO" push -q origin main
  rebase_onto_base builder
}

@test "guard_branch: a fix of yours the builder merged before you pushed it, rewritten on its way to origin, stops nothing, and is not the branch's once the branch holds it as rewritten" {
  make_repo
  add_origin
  task_opened
  local base
  base=$(<"$TASK_STATE/base")
  printf 'echo x\n' >"$TMP/wt-9/run.sh"
  git -C "$TMP/wt-9" commit -qam work
  # your fix of the gate on main, not pushed yet; the builder merges main, and the branch is
  # measured from your fix, which is not recorded as its base
  printf '#!/bin/sh\nexit 0 # fixed\n' >"$REPO/.factory/gate"
  commit_all "your fix"
  git -C "$TMP/wt-9" merge -q --no-edit main
  gate_branch "$TMP/gate.log"
  run guard_branch
  [ "$status" -eq 0 ]
  [[ $output == *"took in newer commits of main"* ]]
  [ "$(<"$TASK_STATE/base")" = "$base" ]
  # a teammate's change reaches origin, and you pull --rebase to push your fix: a new commit
  upstream other.txt $'x\n' "a teammate's change"
  git -C "$REPO" pull -q --rebase origin main
  git -C "$REPO" push -q origin main
  # the branch holds your fix as it was, which no base ref holds now: the guardrails read it as
  # the branch's, and the run goes on, for the builder to merge main again
  run guard_branch
  [ "$status" -eq 1 ]
  [[ $output == *"protected path changed: .factory/gate"* ]]
  [[ $output != *"no longer holds"* ]]
  # once it has, the branch holds your fix as origin does, and is measured from there
  git -C "$TMP/wt-9" merge -q --no-edit main
  gate_branch "$TMP/gate.log"
  run guard_branch
  [ "$status" -eq 0 ]
  [ "$(<"$TASK_STATE/base")" = "$(git -C "$REPO" rev-parse main) refs/remotes/origin/main" ]
}

@test "guard_branch: in a repo without an origin, the commits of your main the builder merges are read anew on each check, never recorded" {
  make_repo
  task_opened
  local base
  base=$(<"$TASK_STATE/base")
  printf 'echo x\n' >"$TMP/wt-9/run.sh"
  git -C "$TMP/wt-9" commit -qam work
  printf '#!/bin/sh\nexit 0 # fixed\n' >"$REPO/.factory/gate"
  commit_all "your fix"
  git -C "$TMP/wt-9" merge -q --no-edit main
  gate_branch "$TMP/gate.log"
  run guard_branch
  [ "$status" -eq 0 ]
  [[ $output == *"took in newer commits of main"* ]]
  [ "$(<"$TASK_STATE/base")" = "$base" ]
  # you amend your fix: nothing stops, and the branch holds the fix as it was, now its own
  git -C "$REPO" commit -q --amend -m "your fix, amended"
  run guard_branch
  [ "$status" -eq 1 ]
  [[ $output == *"protected path changed: .factory/gate"* ]]
  [[ $output != *"no longer holds"* ]]
}

@test "rebase_onto_base: origin's base as fetched from origin, whatever the tracking ref or the remote's fetch config say; the tracking ref gets it, not the ref a symbolic one names" {
  make_repo
  add_origin
  on_work_branch
  GATE=true
  # an agent's commit off main, the tracking ref made a symbolic ref to it, the remote's fetch changed
  git -C "$REPO" checkout -q -b evil main
  printf 'x\n' >"$REPO/evil.txt"
  commit_all evil
  local evil
  evil=$(git -C "$REPO" rev-parse HEAD)
  git -C "$REPO" checkout -q work
  git -C "$REPO" symbolic-ref refs/remotes/origin/main refs/heads/evil
  git -C "$REPO" config remote.origin.fetch '+refs/heads/none:refs/remotes/origin/none'
  printf 'mine\n' >"$REPO/mine.txt"
  commit_all work
  rebase_onto_base builder
  run git -C "$REPO" merge-base --is-ancestor "$evil" work
  [ "$status" -eq 1 ]
  [ "$(git -C "$REPO" rev-parse refs/remotes/origin/main)" = "$(git -C "$TMP/origin.git" rev-parse main)" ]
  run git -C "$REPO" symbolic-ref -q refs/remotes/origin/main
  [ "$status" -eq 1 ]
  [ "$(git -C "$REPO" rev-parse evil)" = "$evil" ]
}

@test "rebase_onto_base: fetches from origin as the repo's git config names it now, through your own config, which may include an ssh command for the repo" {
  make_repo
  add_origin
  on_work_branch
  printf 'mine\n' >"$REPO/mine.txt"
  commit_all work
  GATE=true
  # you switch origin to ssh, with an ssh command your global config includes for the repos
  # under $TMP: a stand-in that serves the repository it is asked for
  mkdir -p "$TMP/bin"
  cat >"$TMP/bin/ssh" <<'SH'
#!/bin/sh
for a; do last=$a; done
exec sh -c "$last"
SH
  chmod +x "$TMP/bin/ssh"
  printf '[core]\n\tsshCommand = %s\n' "$TMP/bin/ssh" >"$TMP/work.gitconfig"
  printf '[includeIf "gitdir:%s/"]\n\tpath = %s\n' "$TMP" "$TMP/work.gitconfig" >"$TMP/gitconfig"
  git -C "$REPO" remote set-url origin "ssh://origin.invalid$TMP/origin.git"
  GIT_CONFIG_GLOBAL=$TMP/gitconfig rebase_onto_base builder
  [ "$(git -C "$REPO" rev-parse refs/remotes/origin/main)" = "$(git -C "$TMP/origin.git" rev-parse main)" ]
}

@test "rebase_onto_base: refused when origin's base does not hold the commit the branch is measured from, as when an agent moved main before the task started" {
  make_repo
  add_origin
  # an agent's commit on the shared main, which origin never had, then the task's branch off it
  git -C "$REPO" checkout -q main
  printf '#!/bin/sh\nexit 0 # relaxed\n' >"$REPO/.factory/gate"
  commit_all "an agent's"
  local agents
  agents=$(git -C "$REPO" rev-parse HEAD)
  git -C "$REPO" checkout -q -B work
  on_work_branch
  [ "$(cut -d ' ' -f 1 "$TASK_STATE/base")" = "$agents" ] # what every check then reads the branch from
  printf 'mine\n' >"$REPO/mine.txt"
  commit_all work
  GATE=true
  run rebase_onto_base builder
  [ "$status" -eq 1 ]
  [[ $output == *"origin's main, at $(git -C "$TMP/origin.git" rev-parse main), does not hold $agents, the commit work is measured from"* ]]
  [ "$(cut -d ' ' -f 1 "$TASK_STATE/base")" = "$agents" ]
}

@test "record_base: a base taken anew voids what the gate and the guardrails passed on" {
  make_repo
  on_work_branch
  git -C "$REPO" rev-parse work >"$TASK_STATE/gated"
  cp "$TASK_STATE/gated" "$TASK_STATE/guarded"
  record_base
  [ -s "$TASK_STATE/guarded" ]
  rm "$TASK_STATE/base"
  record_base
  [ ! -e "$TASK_STATE/gated" ]
  [ ! -e "$TASK_STATE/guarded" ]
}

@test "gate_branch: not run again on the commit it passed on with nothing else changed, then or now, an ignored file at a protected path included, and the same command" {
  make_repo
  as_task toy-1
  on_work_branch
  sleep() { return 1; } # no heartbeat: its sleep would keep the test's output open
  GATE="printf 'ran\n' >>'$TMP/runs'; printf 'all passed\n'; [ ! -e '$TMP/fail' ]"
  # no pass recorded: it runs, and its pass on a clean worktree is recorded
  gate_branch "$TMP/gate-1.log" 2>/dev/null
  [ "$(wc -l <"$TMP/runs")" -eq 1 ]
  # the same commit, nothing changed, the same command: it does not run, and says so; the
  # round's log names the pass's, for the reviewers
  run gate_branch "$TMP/gate-2.log"
  [ "$status" -eq 0 ]
  [[ $output == *"gate: it passed on $(git -C "$REPO" rev-parse --short=7 HEAD) already, with nothing else changed; not run again"* ]]
  [ "$(wc -l <"$TMP/runs")" -eq 1 ]
  [[ $(<"$TMP/gate-2.log") == *"was not run again; its log is $TMP/gate-1.log" ]]
  [ "$(cat "$TASK_STATE/gated")" = "$(git -C "$REPO" rev-parse HEAD)" ]
  # the round's log the pass's own, as a rerun from planned writes gate-1.log again, and a
  # second fy pr gate-pr.log: it keeps what the gate wrote
  gate_branch "$TMP/gate-1.log" 2>/dev/null
  [ "$(wc -l <"$TMP/runs")" -eq 1 ]
  [ "$(<"$TMP/gate-1.log")" = "all passed" ]
  # a file added now: it runs; and once the file is gone, the pass beside it counts for nothing
  printf 'fixture\n' >"$REPO/fixture.txt"
  gate_branch "$TMP/gate-3.log" 2>/dev/null
  [ "$(wc -l <"$TMP/runs")" -eq 2 ]
  rm "$REPO/fixture.txt"
  gate_branch "$TMP/gate-4.log" 2>/dev/null
  [ "$(wc -l <"$TMP/runs")" -eq 3 ]
  # another command, as FACTORY_GATE can give: it runs
  GATE="true; $GATE"
  gate_branch "$TMP/gate-5.log" 2>/dev/null
  [ "$(wc -l <"$TMP/runs")" -eq 4 ]
  # another commit: it runs, and on that commit once more, not
  printf 'echo more\n' >>"$REPO/run.sh"
  commit_all more
  gate_branch "$TMP/gate-6.log" 2>/dev/null
  [ "$(wc -l <"$TMP/runs")" -eq 5 ]
  gate_branch "$TMP/gate-7.log" 2>/dev/null
  [ "$(wc -l <"$TMP/runs")" -eq 5 ]
  # a run that fails voids the pass before it, whose log it may have written over
  touch "$TMP/fail" "$REPO/fixture.txt"
  run gate_branch "$TMP/gate-6.log"
  [ "$status" -eq 1 ]
  rm "$TMP/fail" "$REPO/fixture.txt"
  gate_branch "$TMP/gate-8.log" 2>/dev/null
  [ "$(wc -l <"$TMP/runs")" -eq 7 ]
  # a base taken anew voids the pass with what else the gate passed on (record_base)
  rm "$TASK_STATE/base"
  record_base
  gate_branch "$TMP/gate-9.log" 2>/dev/null
  [ "$(wc -l <"$TMP/runs")" -eq 8 ]
  # an ignored file at a protected path, which git status shows not, can steer the gate, as a
  # local config that relaxes the lint does: the pass beside it counts for nothing, also once
  # the file is gone
  printf '.factory/relax\n' >>"$(git -C "$REPO" rev-parse --path-format=absolute --git-path info/exclude)"
  printf 'echo again\n' >>"$REPO/run.sh"
  commit_all again
  printf 'relaxed\n' >"$REPO/.factory/relax"
  gate_branch "$TMP/gate-10.log" 2>/dev/null
  [ "$(wc -l <"$TMP/runs")" -eq 9 ]
  rm "$REPO/.factory/relax"
  gate_branch "$TMP/gate-11.log" 2>/dev/null
  [ "$(wc -l <"$TMP/runs")" -eq 10 ]
  # the gate not run counts in fy stats as a round, with no failure and no time
  run jq -c 'del(.t, .task)' "$(events_file)"
  [ "${lines[1]}" = '{"event":"gate","label":2,"skipped":1}' ]
  run cmd_stats "$REPO"
  [ "$(awk 'NR == 2 { print $1, $5, $6 }' <<<"$output")" = "toy-1 13 1" ]
}

@test "base_ref: the local main when it is newer than origin's, or when there is no origin" {
  make_repo
  on_work_branch
  [ "$(base_ref)" = refs/heads/main ]
  add_origin
  git -C "$REPO" fetch -q origin
  # an unpushed commit on main touches the gate; a branch cut from it is not blamed for that
  git -C "$REPO" checkout -q main
  printf '#!/bin/sh\nexit 0 # local\n' >"$REPO/.factory/gate"
  commit_all "unpushed gate change"
  git -C "$REPO" checkout -q work
  git -C "$REPO" rebase -q main
  printf 'mine\n' >"$REPO/mine.txt"
  commit_all "work"
  [ "$(base_ref)" = refs/heads/main ]
  guard_check "$REPO" "$(base_ref)"
  run guard_check "$REPO" origin/main
  [ "$status" -eq 1 ]
  [[ $output == *"protected path changed: .factory/gate"* ]]
}

@test "gate_then_guards: a guard failure says why" {
  make_repo
  on_work_branch
  GATE=true
  run_gate() { :; }
  printf 'wip\n' >"$REPO/wip.txt"
  run gate_then_guards builder copilot-1
  [ "$status" -eq 1 ]
  [[ $output == *"guardrails failed after copilot-1:"* ]]
  [[ $output == *"uncommitted changes in the worktree"* ]]
}

@test "repo_prefix: the initials of several words, else a word's first and last character" {
  [ "$(repo_prefix AllesBuien)" = ab ]
  [ "$(repo_prefix Blik)" = bk ]
  [ "$(repo_prefix factory)" = fy ]
  [ "$(repo_prefix game2048)" = g8 ]
  [ "$(repo_prefix phoenix_livesvelte_demo)" = pld ]
  [ "$(repo_prefix HTTPServer)" = hs ]
  [ "$(repo_prefix my.repo)" = mr ]
  [ "$(repo_prefix go)" = go ]
  [ "$(repo_prefix x)" = x ]
  [ "$(repo_prefix 2048-game)" = ge ]
  [ -z "$(repo_prefix 2048)" ] # no letter: bd picks
}

@test "cmd_init: a short prefix from the repo's name, and a --prefix of the human's wins" {
  git init -q "$TMP/AllesBuien"
  git init -q "$TMP/2048"
  bd() { printf '%s\n' "$*" >>"$TMP/bd.log"; }
  cd "$TMP/AllesBuien"
  run cmd_init . --prefix zz
  [ "$status" -eq 0 ]
  run cmd_init "$TMP/2048"
  [ "$status" -eq 0 ]
  [ "$(cat "$TMP/bd.log")" = "init --non-interactive --skip-agents --skip-hooks --prefix ab --prefix zz"$'\n'"init --non-interactive --skip-agents --skip-hooks" ]
}

@test "branch names: slug from the title, found again by bead id" {
  [ "$(slugify 'Add a --farewell CLI flag!')" = "add-a-farewell-cli-flag" ]
  local long
  long=$(slugify 'Ünïcödé & spaces   everywhere, and a very long title that keeps going')
  [[ $long =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]]
  [ "${#long}" -le 40 ]
  [[ $long == *spaces-everywhere* ]]
  [ "$(bead_of_branch factory/toy-abe-add-a-farewell-cli-flag)" = toy-abe ]
  [ "$(bead_of_branch factory/toy-abe)" = toy-abe ]
  [ "$(bead_of_branch factory/ab-x7k.1-a-child-of-it)" = ab-x7k.1 ]
  make_repo
  git -C "$REPO" checkout -q main
  git -C "$REPO" branch factory/toy-9-some-title
  [ "$(branch_of "$REPO" toy-9)" = factory/toy-9-some-title ]
  [ -z "$(branch_of "$REPO" toy-90)" ]
  git -C "$REPO" worktree add -q "$TMP/wt-9" factory/toy-9-some-title
  [ "$(worktree_of "$REPO" toy-9)" = "$TMP/wt-9" ]
  [ -z "$(worktree_of "$REPO" toy-90)" ]
  # a path with a space, and a child's id, whose dot matches only a dot
  git -C "$REPO" branch factory/ab-x7k.1-child
  git -C "$REPO" branch factory/ab-x7kZ1-other
  git -C "$REPO" worktree add -q "$TMP/my wt" factory/ab-x7k.1-child
  git -C "$REPO" worktree add -q "$TMP/other" factory/ab-x7kZ1-other
  [ "$(worktree_of "$REPO" ab-x7k.1)" = "$TMP/my wt" ]
}

@test "task_context: branch from the slugged title unless the task has one, base from the checkout" {
  make_repo
  fake_task
  TASK_TITLE='Add CSV export!'
  run context_of "$REPO"
  [ "${lines[0]}" = "bash .factory/gate" ]
  [ "${lines[1]}" = work ]
  [ "${lines[2]}" = factory/toy-1-add-csv-export ]
  [ "${lines[3]}" = "toy-1-plan toy-1-build toy-1-review" ]
  # a rerun after the title changed stays on the branch it started on
  git -C "$REPO" branch factory/toy-1-old-slug
  run context_of "$REPO"
  [ "${lines[2]}" = factory/toy-1-old-slug ]
  # a child bead's agents: Herdr takes no dot in an agent's name
  TASK_ID=toy-1.2
  run context_of "$REPO"
  [ "${lines[2]}" = factory/toy-1.2-add-csv-export ]
  [ "${lines[3]}" = "toy-1_2-plan toy-1_2-build toy-1_2-review" ]
}

@test "cmd_status: Factory's agents by task and role, a child bead's under its id, the workspace's label once" {
  herdr() {
    case "$1 $2" in
      "workspace list") printf '{"result":{"workspaces":[{"workspace_id":"w1","label":"toy-1.2 Add CSV export"}]}}' ;;
      "agent list") printf '{"result":{"agents":[{"name":"toy-1_2-plan","agent_status":"idle","workspace_id":"w1"},{"name":"toy-1_2-build","agent_status":"working","workspace_id":"w1"},{"name":"shell","agent_status":"idle","workspace_id":"w2"}]}}' ;;
    esac
  }
  run cmd_status
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 3 ]
  [[ ${lines[1]} =~ ^toy-1\.2\ +build\ +working\ +w1\ +Add\ CSV\ export$ ]]
  [[ ${lines[2]} =~ ^toy-1\.2\ +plan\ +idle\ +w1\ *$ ]]
}

@test "task_context: a task keeps the base its record was read from, whatever the checkout is on; --fresh takes the checkout's anew" {
  make_repo # its checkout is on work
  fake_task
  local st
  st=$(task_state "$REPO" toy-1)
  mkdir -p "$st"
  printf '%s refs/heads/main\n' "$(git -C "$REPO" rev-parse main)" >"$st/base"
  run context_of "$REPO"
  [[ $output == *"toy-1 keeps the base it started from, main; the checkout is on work"* ]]
  [ "${lines[-3]}" = main ]
  git -C "$REPO" checkout -q main # on that base: nothing to say
  run context_of "$REPO"
  [ "$status" -eq 0 ]
  [[ $output != *"keeps the base"* ]]
  [ "${lines[-3]}" = main ]
  git -C "$REPO" checkout -q work
  FACTORY_FRESH=1 run context_of "$REPO"
  [ "${lines[-3]}" = work ]
  printf '%s refs/remotes/origin/docs/rain\n' "$(git -C "$REPO" rev-parse main)" >"$st/base" # after the pull request's rebase
  run context_of "$REPO"
  [ "${lines[-3]}" = docs/rain ]
  git -C "$REPO" checkout -q --detach # on no branch: no base but a recorded one
  run context_of "$REPO"
  [ "${lines[-3]}" = docs/rain ]
  rm "$st/base" # a task from before bases were recorded
  run context_of "$REPO"
  [ "$status" -eq 1 ]
  [[ $output == *"$REPO is on no branch"* ]]
  git -C "$REPO" checkout -q work
  run context_of "$REPO"
  [ "${lines[-3]}" = work ]
}

@test "open_task_workspace: the run dir stays out of git status where .git has no info/, as with a git template of your own" {
  make_repo
  rm -r "$REPO/.git/info"
  task_opened
  grep -qxF "$RUN_DIR/" "$REPO/.git/info/exclude"
}

@test "open_task_workspace: --fresh drops the task's recorded base, for record_base to take the checkout's" {
  make_repo
  fake_task
  BRANCH=factory/toy-1 BASE=main
  mkdir -p "$TASK_STATE"
  printf 'abc refs/heads/old\n' >"$TASK_STATE/base"
  open_workspace() {
    WT=$TMP/wt WS=w1 BUILD_PANE=p1
    mkdir -p "$WT"
  }
  record_base() { printf 'record_base finds: %s\n' "$(cat "$TASK_STATE/base" 2>/dev/null || printf none)"; }
  tree_state() { :; } # of a worktree that is no git checkout here
  run open_task_workspace "$REPO"
  [ "$status" -eq 0 ]
  [[ $output == *"record_base finds: abc refs/heads/old"* ]]
  printf 'built 2\n' >"$TASK_STATE/state"
  FACTORY_FRESH=1 run open_task_workspace "$REPO"
  [ "$status" -eq 0 ]
  [[ $output == *"record_base finds: none"* ]]
  [ ! -e "$TASK_STATE/state" ] # a --fresh run that stops from here on leaves no step to resume after
}

@test "open_task_workspace: a new task starts from origin's base where yours is only behind it; yours stays where origin lacks its commits" {
  make_repo
  add_origin
  # a pull request merged on origin since you last pulled
  upstream merged.txt $'merged\n' merged
  local tip
  tip=$(git -C "$TMP/origin.git" rev-parse main)
  task_worktree
  TASK_ID=toy-9 TASK_TITLE=t
  task_context "$REPO"
  open_workspace() { WS=w9 WT=$TMP/wt-9 BUILD_PANE=p9; }
  run open_task_workspace "$REPO"
  [ "$status" -eq 0 ]
  [[ $output == *"toy-9 starts from origin's main, 1 commit(s) past yours"* ]]
  [ "$(git -C "$TMP/wt-9" rev-parse HEAD)" = "$tip" ]
  [ "$(cut -d' ' -f1 "$TASK_STATE/base")" = "$tip" ]
  [ "$(git -C "$REPO" rev-parse main)" != "$tip" ] # your main as it was
  # your main with a commit of its own, which origin lacks, stays the task's base
  printf 'mine\n' >"$REPO/mine.txt"
  commit_all mine
  git -C "$REPO" worktree add -q -b factory/toy-8 "$TMP/wt-8"
  mkdir -p "$TMP/wt-8/$RUN_DIR"
  TASK_ID=toy-8
  task_context "$REPO"
  open_workspace() { WS=w8 WT=$TMP/wt-8 BUILD_PANE=p8; }
  run open_task_workspace "$REPO"
  [ "$status" -eq 0 ]
  [[ $output != *"starts from origin's"* ]]
  [ "$(git -C "$TMP/wt-8" rev-parse HEAD)" = "$(git -C "$REPO" rev-parse main)" ]
}

@test "check_base: a run that opens a pull request stops before claiming its task when the base is no branch on origin" {
  make_repo
  add_origin
  fake_task
  BASE=main
  check_base "$REPO"
  BASE=gone
  run check_base "$REPO"
  [ "$status" -eq 1 ]
  [[ $output == *"the task's base, gone, is no branch on origin, so its pull request could not be opened; push it"* ]]
  [[ $output != *"rerun with --fresh"* ]] # no worktree yet: a task not started has nothing to start over
  git -C "$REPO" worktree add -q -b factory/toy-1-x "$TMP/wt" main
  run check_base "$REPO"
  [[ $output == *"push it, or check out the base the task should have and rerun with --fresh, which starts it over"* ]]
  git -C "$REPO" remote set-url origin "$TMP/nowhere.git"
  BASE=main
  run check_base "$REPO"
  [ "$status" -eq 1 ]
  [[ $output == *"could not read origin's branches for the task's base, main"* ]]
  # setup_task: only a run that opens a pull request, and before the claim
  git -C "$REPO" remote set-url origin "$TMP/origin.git"
  git -C "$REPO" checkout -q -b local-only
  bd() { printf '%s\n' "$*" >>"$TMP/bd.log"; }
  resolve_task() { TASK_ID=toy-9 TASK_TITLE=t; }
  memory_block() { :; }
  FACTORY_PR=1 run setup_task "$REPO" toy-9
  [ "$status" -eq 1 ]
  [[ $output == *"the task's base, local-only, is no branch on origin"* ]]
  [ ! -e "$TMP/bd.log" ]
  FACTORY_PR=0 run setup_task "$REPO" toy-9
  [ "$status" -eq 0 ]
  grep -q 'update toy-9 --claim' "$TMP/bd.log"
}

@test "setup_task: a claim bd refuses ends the run with bd's reason; a closed task, with how to reopen it" {
  make_repo
  resolve_task() { TASK_ID=toy-9 TASK_TITLE=t; }
  memory_block() { :; }
  check_deps() { :; }
  BD_STATUS=open
  bd() {
    case "$*" in
      *" show "*) printf '{"status":"%s"}' "$BD_STATUS" ;;
      *--claim*)
        printf 'issue already claimed by mira\n' >&2
        return 1
        ;;
    esac
  }
  run setup_task "$REPO" toy-9
  [ "$status" -eq 1 ]
  [[ $output == *"bd could not claim toy-9 (status: open): issue already claimed by mira"* ]]
  BD_STATUS=closed
  run setup_task "$REPO" toy-9
  [ "$status" -eq 1 ]
  [[ $output == *"toy-9 is closed; reopen it with: bd -C $REPO reopen toy-9"* ]]
}

@test "check_deps: a task taken up anew, or over, stops before its claim while it builds on a branch not merged yet" {
  make_repo
  git -C "$REPO" checkout -q -b factory/toy-u-open main
  printf 'u\n' >"$REPO/u.txt"
  commit_all u
  git -C "$REPO" checkout -q main
  gh() { return 1; } # no pull request
  bd() {
    printf '%s\n' "$*" >>"$TMP/bd.log"
    case "$*" in
      *show*) printf '{"id":"toy-9","dependencies":[{"id":"toy-u","status":"closed","dependency_type":"blocks"}]}' ;;
    esac
  }
  resolve_task() { TASK_ID=toy-9 TASK_TITLE=t; }
  memory_block() { :; }
  run setup_task "$REPO" toy-9
  [ "$status" -eq 1 ]
  [[ $output == *"toy-9 builds on toy-u (factory/toy-u-open), not merged into main yet, and would start without that code: merge it first, or drop the dependency (bd dep remove) if toy-9 does not need it"* ]]
  run -1 grep -q -- '--claim' "$TMP/bd.log"
  # a task under way keeps its base, and goes on
  mkdir -p "$(task_state "$REPO" toy-9)"
  printf 'abc refs/heads/main\n' >"$(task_state "$REPO" toy-9)/base"
  run setup_task "$REPO" toy-9
  [ "$status" -eq 0 ]
  grep -q 'update toy-9 --claim' "$TMP/bd.log"
  # started over, it is taken up anew
  rm "$TMP/bd.log"
  FACTORY_FRESH=1 run setup_task "$REPO" toy-9
  [ "$status" -eq 1 ]
  [[ $output == *"toy-9 builds on toy-u (factory/toy-u-open)"* ]]
  run -1 grep -q -- '--claim' "$TMP/bd.log"
  # merged, it waits no more
  git -C "$REPO" merge -q factory/toy-u-open
  FACTORY_FRESH=1 run setup_task "$REPO" toy-9
  [ "$status" -eq 0 ]
  grep -q 'update toy-9 --claim' "$TMP/bd.log"
  # a task bd cannot show is no task without blockers
  rm "$TMP/bd.log"
  bd() {
    printf '%s\n' "$*" >>"$TMP/bd.log"
    case "$*" in
      *show*) printf 'database is locked\n' >&2 && return 1 ;;
    esac
  }
  FACTORY_FRESH=1 run setup_task "$REPO" toy-9
  [ "$status" -eq 1 ]
  [[ $output == *"bd could not show toy-9 in $REPO, to read the tasks it builds on"* ]]
  run -1 grep -q -- '--claim' "$TMP/bd.log"
}

@test "worktree_path: short directory under Herdr's worktree dir, from its config when set" {
  printf '[ui]\nx = 1\n[worktrees]\ndirectory = "~/wt"\n[other]\ndirectory = "nope"\n' >"$TMP/herdr.toml"
  HERDR_CONFIG_PATH=$TMP/herdr.toml run worktree_path /home/me/src/app toy-abe
  [ "$output" = "$HOME/wt/app/factory-toy-abe" ]
  HERDR_CONFIG_PATH=$TMP/missing.toml run worktree_path /home/me/src/app toy-abe
  [ "$output" = "$HOME/.herdr/worktrees/app/factory-toy-abe" ]
}

@test "raise_pr: a title longer than GitHub takes is cut for the pull request" {
  fake_task
  WT=$TMP BASE=main BRANCH=factory/toy-1
  TASK_TITLE=$(printf 'x%.0s' {1..300})
  rebase_onto_base() { :; }
  guarded() { :; }
  push_gated() { :; }
  git() { :; }
  pr_body() { :; }
  gh() { [[ $2 != create ]] || printf '%s\n' "$@" >"$TMP/create"; } # none open yet
  raise_pr builder
  [ "$(grep -A1 -x -e --title "$TMP/create" | tail -n1 | tr -d '\n' | wc -m)" -eq 256 ]
}

@test "existing_pr: the branch's open pull request, or nothing" {
  WT=$TMP
  BRANCH=factory/toy-1
  gh() { printf '%s\n' "$GH_OUT"; }
  GH_OUT="https://example.test/pr/7" run existing_pr
  [ "$output" = "https://example.test/pr/7" ]
  gh() { return 1; } # gh failing is no "none open"
  run existing_pr
  [ "$status" -eq 1 ]
}

@test "on_interrupt: a note on the bead, and exit 130, a failed note too" {
  fake_task
  STEP=building
  WS=w9
  WT=$TMP
  bd() { printf '%s\n' "$*" >>"$TMP/bd.log"; }
  run on_interrupt "$TMP"
  [ "$status" -eq 130 ]
  [[ $output == *"interrupted during building"*"continue with: factory run [flags] $TMP toy-1"* ]]
  [ "$(grep -c '' "$TMP/bd.log")" -eq 1 ]
  grep -q "comment toy-1 Factory: interrupted during building, workspace w9, worktree $TMP; continue with: " "$TMP/bd.log"
  STEP=setup WS="" WT="" # before there is a workspace
  run on_interrupt "$TMP"
  [[ $output == *"interrupted during setup; continue with: factory run [flags] $TMP toy-1"* ]]
  grep -q "comment toy-1 Factory: interrupted during setup; continue with: " "$TMP/bd.log"
  # a note that fails still ends the run with 130, which ends a queue, with errexit on as in a
  # run's trap (bats's run turns it off)
  run bash -c 'source "$1"; TASK_ID=toy-1 STEP=building WS=w9 WT=$2; bd() { return 1; }; on_interrupt "$2"' _ "$BATS_TEST_DIRNAME/../factory" "$TMP"
  [ "$status" -eq 130 ]
  [[ $output == *"could not leave the note on toy-1"* ]]
}

@test "resume markers: written <round>, reviewed, planned, built <round>, none with --fresh" {
  WT=$TMP
  mkdir -p "$TMP/.factory/run"
  FACTORY_FRESH=0
  [ -z "$(resume_point)" ]
  mark written 2
  [ "$(resume_point)" = "written 2" ]
  mark reviewed
  [ "$(resume_point)" = reviewed ]
  mark planned
  [ "$(resume_point)" = planned ]
  mark built 2
  [ "$(resume_point)" = "built 2" ]
  [ -s "$TASK_STATE/state" ] # Factory's, out of the run dir the agents write
  [ ! -e "$TMP/.factory/run/state" ]
  FACTORY_FRESH=1 # which also drops the marker as the workspace opens (open_task_workspace)
  [ -z "$(resume_point)" ]
}

@test "show_md: glow renders when present, plain indent otherwise" {
  printf '# Plan\n' >"$TMP/plan.md"
  glow() { printf 'GLOW %s stdin=%s\n' "$1" "$(cat)"; }
  run show_md "$TMP/plan.md" <<<"the human's answer"
  [ "$output" = "GLOW $TMP/plan.md stdin=" ]
  unset -f glow
  mkdir -p "$TMP/bin" && ln -s "$(command -v sed)" "$TMP/bin/sed"
  PATH=$TMP/bin run show_md "$TMP/plan.md"
  [ "$output" = "    # Plan" ]
}

@test "die: inside a command substitution, it stops the main shell, not just the subshell" {
  run bash -c 'source "$1"; FACTORY_PID=$$; trap "exit 7" USR1; x=$(die boom) || x=failed; echo continued' _ "$BATS_TEST_DIRNAME/../factory"
  [ "$status" -eq 7 ]
  [[ $output == *"error:"*"boom"* ]]
  [[ $output != *continued* ]]
}

@test "copilot_loop: a round answered without a commit is replied to and ends the loop; one neither changed nor answered gets no reply" {
  make_repo
  on_work_branch
  mkdir -p "$REPO/.factory/run"
  FACTORY_COPILOT_ROUNDS=3
  copilot_request() { :; }
  copilot_wait() { :; }
  copilot_reviews() { printf '[]'; }
  copilot_verdict_of() { printf 'Changes recommended'; }
  copilot_threads() { printf '[{"id": "T1", "path": "run.sh", "line": 1, "comments": {"nodes": [{"body": "use set -e"}]}}]'; }
  ask() { printf 'set -e would end the script on its first grep\n' >"$REPO/.factory/run/copilot-1-response.md"; }
  copilot_reply() { printf 'replied round %s on %s\n' "$2" "${3:-no commit}"; }
  copilot_resolve() { printf 'resolved %s\n' "$(jq -r '.[].id' <<<"$1")"; }
  run copilot_loop builder https://example.invalid/pull/7
  [ "$status" -eq 1 ]
  [[ $output == *"replied round 1 on no commit"*"resolved T1"* ]]
  [[ $output != *"round 2"* ]]
  rc=0
  copilot_loop builder https://example.invalid/pull/7 >/dev/null || rc=$?
  [ "$rc" -eq 1 ]
  [ "$COPILOT_NOTE" = "Copilot's comments answered without changes" ]
  # a turn that neither changed nor answered anything: no reply, the threads stay open
  ask() { :; }
  run copilot_loop builder https://example.invalid/pull/7
  [ "$status" -eq 1 ]
  [[ $output != *replied* ]]
  [[ $output != *resolved* ]]
  rc=0
  copilot_loop builder https://example.invalid/pull/7 >/dev/null || rc=$?
  [ "$rc" -eq 1 ]
  [ "$COPILOT_NOTE" = "the builder neither changed anything nor answered Copilot's round 1" ]
}

@test "copilot_loop: a comment that a review of an earlier commit left open reaches the builder with the new ones, and is resolved after the push" {
  make_repo
  on_work_branch
  mkdir -p "$REPO/.factory/run"
  FACTORY_COPILOT_ROUNDS=3
  VERDICT="🟡 Changes recommended"
  # GitHub, with pull request 7: Copilot reviews a commit once asked, and two of its threads are open,
  # one from a review asked for by hand between two runs, on a commit before the head
  printf 'earlier\nnew\n' >"$TMP/open"
  gh() {
    local last=${*: -1}
    case "$*" in
      *requested_reviewers*) git -C "$REPO" rev-parse HEAD >>"$TMP/requested" ;;
      *"/pulls/7/reviews") jq -n --arg sha "$(tail -n1 "$TMP/requested" 2>/dev/null)" --arg verdict "$VERDICT" \
        '[{user: {login: "copilot-pull-request-reviewer[bot]"}, commit_id: $sha, body: "### \($verdict)\n\nSee below."}]' ;;
      *resolveReviewThread*)
        awk -v id="${last#id=}" '$0 != id' "$TMP/open" >"$TMP/left"
        mv "$TMP/left" "$TMP/open"
        ;;
      *reviewThreads*) jq -nR '[inputs | {id: ., isResolved: false, isOutdated: false, path: "\(.).sh", line: 3,
        comments: {nodes: [{body: "fix \(.)", author: {__typename: "Bot", login: "copilot-pull-request-reviewer"}}]}}]
        | {data: {repository: {pullRequest: {reviewThreads: {nodes: .}}}}}' "$TMP/open" ;;
      "pr comment "*) printf '%s\n' "$*" >>"$TMP/replies" ;;
    esac
  }
  ask() { # the builder: what it was handed, then a commit
    cat "$REPO/.factory/run/copilot-1.md" >>"$TMP/handed"
    printf 'echo fixed\n' >"$REPO/run.sh"
    git -C "$REPO" commit -qam fix
  }
  GATE=.factory/gate
  gate_then_guards() { :; }
  push_gated() { :; }
  copilot_loop builder https://example.invalid/pull/7
  [ "$(<"$TMP/handed")" = "earlier.sh:3: fix earlier"$'\n'"new.sh:3: fix new" ]
  [[ $(<"$TMP/replies") == *"Addressed Copilot review round 1 in "*"- earlier.sh:3"*"- new.sh:3"* ]]
  [ ! -s "$TMP/open" ]
  # the next review found nothing more, so that nothing is open ends the loop
  [ "$(grep -c '' "$TMP/requested")" -eq 2 ]
  [ "$COPILOT_NOTE" = "Copilot: 🟡 Changes recommended: See below." ]
  # one that recommends approval leaves what is open as it is
  printf 'earlier\n' >"$TMP/open"
  VERDICT="🟢 Approval recommended"
  copilot_loop builder https://example.invalid/pull/7
  [ "$COPILOT_NOTE" = "Copilot: 🟢 Approval recommended, 1 nit(s) left open" ]
  [ "$(<"$TMP/open")" = earlier ]
  [ "$(grep -c '' "$TMP/handed")" -eq 2 ]
  [ "$(grep -c '' "$TMP/requested")" -eq 2 ] # nor another review of a commit it has reviewed
}

@test "copilot_loop: threads GitHub does not give are not taken for a clean review" {
  make_repo
  on_work_branch
  FACTORY_COPILOT_ROUNDS=3
  copilot_request() { :; }
  copilot_wait() { :; }
  copilot_reviews() { printf '[]'; }
  gh() { return 1; }
  rc=0
  copilot_loop builder https://example.invalid/pull/7 || rc=$?
  [ "$rc" -eq 1 ]
  [[ $COPILOT_NOTE == "could not read Copilot's review of "* ]]
}

@test "comment_count and copilot_reviews: a comment's further lines count for nothing; every page of the reviews is read" {
  run comment_count <<<$'a.py:1: one\n    more of it\n    \n    and more\nb.py:2: two'
  [ "$output" = 2 ]
  WT=$TMP
  gh() { # the second page only to --paginate; slurped, either form of gh's pages is read
    printf '[{"id":1},{"id":2}]\n'
    [[ " $* " != *" --paginate "* ]] || printf '[{"id":3}]\n'
  }
  run copilot_reviews 7
  [ "$(jq -c 'map(.id)' <<<"$output")" = "[1,2,3]" ]
}

@test "copilot_loop: fixes left uncommitted end the loop before the gate" {
  make_repo
  on_work_branch
  mkdir -p "$REPO/.factory/run"
  FACTORY_COPILOT_ROUNDS=3
  copilot_request() { :; }
  copilot_wait() { :; }
  copilot_reviews() { printf '[]'; }
  copilot_verdict_of() { printf 'Changes recommended'; }
  copilot_threads() { printf '[{"id": "T1", "path": "run.sh", "line": 1, "comments": {"nodes": [{"body": "use set -e"}]}}]'; }
  ask() { printf 'set -e\necho hi\n' >"$REPO/run.sh"; } # its commit refused by a locked signer
  GATE=.factory/gate
  run_gate() { printf 'gate ran\n'; }
  copilot_reply() { printf 'replied\n'; }
  copilot_resolve() { printf 'resolved\n'; }
  run copilot_loop builder https://example.invalid/pull/7
  [ "$status" -eq 1 ]
  [[ $output != *"gate ran"* ]]
  [[ $output != *replied* ]]
  [[ $output != *resolved* ]]
  rc=0
  copilot_loop builder https://example.invalid/pull/7 >/dev/null || rc=$?
  [ "$rc" -eq 1 ]
  [ "$COPILOT_NOTE" = "the builder left its fixes for Copilot's round 1 uncommitted" ]
}

@test "cmd_stats: on a terminal each outcome has its colour, a failed run's red as a stopped one's, an interrupted one's grey" {
  local file="$TMP/events.jsonl" o
  for o in "done" handed_over stopped failed interrupted; do
    printf '{"t":"2026-10-15T08:00:00Z","task":"bk-%s","event":"run","version":"0.2.0"}\n' "${o:0:2}" >>"$file"
    printf '{"t":"2026-10-15T09:00:00Z","task":"bk-%s","event":"end","outcome":"%s"}\n' "${o:0:2}" "$o" >>"$file"
  done
  printf '{"t":"2026-10-15T10:00:00Z","task":"bk-ru","event":"run","version":"0.2.0"}\n' >>"$file"
  run jq -rs --argjson color 1 --argjson width 0 "$(stats_jq)" "$file"
  [ "$status" -eq 0 ]
  [[ $output == *"bk-do  "$'\e[38;2;170;217;76mdone '* ]]
  [[ $output == *"bk-ha  "$'\e[38;2;255;180;84mhanded over\e[m'* ]]
  [[ $output == *"bk-st  "$'\e[38;2;242;109;120mstopped '* ]]
  [[ $output == *"bk-fa  "$'\e[38;2;242;109;120mfailed '* ]]
  [[ $output == *"bk-in  "$'\e[38;2;108;118;128minterrupted\e[m'* ]]
  [[ $output == *"bk-ru  "$'\e[38;2;89;194;255mrunning '* ]]
}

@test "factory: a Bash older than 4.4 stops it before it reads on, with the Bash it needs" {
  # BASH_VERSINFO is read-only: the check runs on a stand-in, as each Bash would fill it in
  local check
  check=$(sed -n '/^if ((BASH_VERSINFO/,/^fi$/p' "$BATS_TEST_DIRNAME/../factory")
  [[ $check == *"exit 1"* ]]
  check=${check//BASH_VERSINFO/v}
  check=${check//BASH_VERSION/version}
  run bash -c "v=(4 3 48) version=4.3.48; $check; echo read on"
  [ "$status" -eq 1 ]
  [[ $output == *"Factory needs Bash 4.4 or newer; this is Bash 4.3.48" ]]
  run bash -c "v=(3 2 57) version=3.2.57; $check; echo read on"
  [ "$status" -eq 1 ]
  run bash -c "v=(4 4 23) version=4.4.23; $check; echo read on"
  [ "$output" = "read on" ]
  run bash -c "v=(5 0 0) version=5.0.0; $check; echo read on"
  [ "$output" = "read on" ]
}

@test "main: help, a command's usage and arguments, and an unknown command" {
  run main help
  [ "$status" -eq 0 ]
  [[ $output == *"factory run"* ]]
  [[ $output == *"factory reject  <repo> <bead-id> '<note>'"* ]]
  [[ $output == *"FACTORY_PLAN_EFFORT=max"*"FACTORY_BUILD_EFFORT=xhigh"*"FACTORY_REVIEW_EFFORT=xhigh"* ]]
  cd "$TMP" # no task's worktree, so the usage
  run main reject
  [[ $output == *"usage: factory reject [<repo> <bead-id>] '<note>'"* ]]
  run main answer
  [[ $output == *"unknown command"* ]]
  run main bogus
  [ "$status" -eq 1 ]
  [[ $output == *"unknown command"* ]]
  bd() { printf '%s\n' "$*" >>"$TMP/bd.log"; }
  run main add "$TMP" Add CSV export # an unquoted title
  [ "$status" -eq 1 ]
  [[ $output == *'usage: factory add <repo> ["title" [description]]'* ]]
  FACTORY_BD_PUSH=yes run main add "$TMP" "Add CSV export"
  [ "$status" -eq 1 ]
  [[ $output == *"FACTORY_BD_PUSH=yes: 0 or 1"* ]]
  [ ! -e "$TMP/bd.log" ] # nothing filed
  run main queue "$TMP" 3x
  [ "$status" -eq 1 ]
  [[ $output == *"usage: factory queue"* ]]
  run main queue "$TMP" 3 4
  [[ $output == *"usage: factory queue"* ]]
}

@test "finish_task: hands over saying why the guardrails failed, or that origin's branch is not the commit Factory pushed" {
  make_repo
  add_origin
  task_opened
  take_turn() { :; }
  bd() { :; }
  gh() { :; }
  ROUND=1 VERDICT=APPROVE FACTORY_PR=0
  printf 'echo x\n' >"$TMP/wt-9/run.sh"
  git -C "$TMP/wt-9" commit -qam work
  run finish_task "$REPO"
  [ "$status" -eq 2 ]
  [[ $output == *"needs a human"*"guardrails: the gate has not passed on $(git -C "$TMP/wt-9" rev-parse HEAD)"* ]]
  [[ $output == *"guardrails: the gate has not passed on "*$'\n'"Fix that; then factory run [flags] $REPO toy-9 takes the task up again"* ]]
  gate_then_guards builder 1
  FACTORY_PR=1 FACTORY_COPILOT=1
  copilot_loop() { # an agent's push behind Factory's back
    git -C "$TMP/wt-9" commit -q --allow-empty -m sneaky
    git -C "$TMP/wt-9" push -q origin HEAD:refs/heads/factory/toy-9
  }
  run finish_task "$REPO"
  [ "$status" -eq 2 ]
  [[ $output == *"needs a human"*"origin's factory/toy-9 is not "*", the commit Factory checked and pushed"* ]]
}

@test "post_looks: the pictures of the result go on the pull request, each once, and those from before the last change say so" {
  make_repo
  fake_task
  WT=$REPO PR_URL=https://example.invalid/pull/7
  local look="$REPO/$RUN_DIR/look" body
  mkdir -p "$TASK_STATE"
  gh() { printf '%s\n' "$@" >"$TMP/gh.log"; }
  post_looks # none saved: nothing to say
  [ ! -e "$TMP/gh.log" ]
  mkdir -p "$look/dark"
  printf 'one' >"$look/dark/a window.PNG"
  printf 'two' >"$look/narrow.png"
  printf '12 ms a frame\n' >"$look/scroll.txt" # gh attaches no text
  touch -t 202001010000 "$look/narrow.png"
  run post_looks
  [ "$status" -eq 0 ]
  [[ $output == *"put 2 picture(s) of the result on the pull request"* ]]
  body=$(
    cat <<'B'
<details open>
<summary>Pictures of the result</summary>

`dark/a window.PNG`

![dark/a window.PNG](<.factory/run/look/dark/a window.PNG>)

`narrow.png` (made before the last commit)

![narrow.png](<.factory/run/look/narrow.png>)

</details>
B
  )
  [ "$(<"$TMP/gh.log")" = "$(printf '%s\n' pr comment "$PR_URL" --body "$body" \
    --attach '.factory/run/look/dark/a window.PNG' --attach .factory/run/look/narrow.png)" ]
  # a rerun has nothing to add, then the one that changed
  rm "$TMP/gh.log"
  post_looks
  [ ! -e "$TMP/gh.log" ]
  printf 'three' >"$look/narrow.png"
  post_looks
  [[ $(<"$TMP/gh.log") == *"--attach"$'\n'".factory/run/look/narrow.png" && $(<"$TMP/gh.log") != *PNG* ]]
  # another pull request gets them all; one from before a rebase, which commits the same change
  # anew, is no picture of older code
  touch -t 202001010000 "$look/narrow.png"
  git -C "$REPO" commit -q --amend --no-edit --date 2019-01-01T00:00:00
  PR_URL=https://example.invalid/pull/8
  post_looks
  [[ $(<"$TMP/gh.log") == *PNG*narrow.png* && $(<"$TMP/gh.log") != *"before the last commit"* ]]
}

@test "post_looks: a gh that cannot attach them fails no run, and they are tried again" {
  make_repo
  fake_task
  WT=$REPO PR_URL=https://example.invalid/pull/7
  mkdir -p "$REPO/$RUN_DIR/look" "$TASK_STATE"
  printf 'one' >"$REPO/$RUN_DIR/look/a.png"
  gh() { # one that posted some of them says where, and what failed after that
    printf 'https://example.invalid/pull/7#issuecomment-1\n'
    printf 'unknown flag: --attach\n\nUsage:  gh pr comment [flags]\n' >&2
    return 1
  }
  run post_looks
  [ "$status" -eq 0 ]
  [[ $output == *"not every picture of the result is on the pull request: unknown flag: --attach; they are in $REPO/$RUN_DIR/look" ]]
  gh() { printf '%s\n' "$@" >"$TMP/gh.log"; }
  post_looks
  grep -qx .factory/run/look/a.png "$TMP/gh.log"
}

@test "pull_request: the pictures go on it last, after Copilot's rounds however they end, and without them" {
  raise_pr() { PR_URL=https://example.invalid/pull/7 && printf 'raised\n' >>"$TMP/steps"; }
  copilot_loop() { printf 'copilot\n' >>"$TMP/steps" && return 1; }
  post_looks() { printf 'pictures\n' >>"$TMP/steps"; }
  FACTORY_COPILOT=1
  pull_request builder
  FACTORY_COPILOT=0
  pull_request builder
  [ "$(<"$TMP/steps")" = $'raised\ncopilot\npictures\nraised\npictures' ]
}

@test "finish_task: hands over when the worktree holds fixes the pull request lacks" {
  make_repo
  add_origin
  task_opened
  take_turn() { :; }
  bd() { printf '%s\n' "$*" >>"$TMP/bd.log"; }
  gh() { :; }
  ROUND=1 VERDICT=APPROVE FACTORY_PR=1 FACTORY_COPILOT=1
  printf 'echo x\n' >"$TMP/wt-9/run.sh"
  git -C "$TMP/wt-9" commit -qam work
  gate_then_guards builder 1
  pushed=$(git -C "$TMP/wt-9" rev-parse HEAD)
  copilot_loop() { # the fixes' commit refused by a locked signer
    printf 'echo y\n' >"$TMP/wt-9/run.sh"
    COPILOT_NOTE="the builder left its fixes for Copilot's round 1 uncommitted"
    return 1
  }
  run finish_task "$REPO"
  [ "$status" -eq 2 ]
  [[ $output == *"needs a human"*"Copilot's round 1 uncommitted; the worktree holds uncommitted changes, which the pull request lacks: factory pr $REPO toy-9 checks what is committed and pushes it"* ]]
  [[ $(<"$TMP/bd.log") != *" close toy-9"* ]]
  git -C "$TMP/wt-9" checkout -q -- run.sh
  copilot_loop() { # the fixes committed, but the gate failed on them
    printf 'echo z\n' >"$TMP/wt-9/run.sh"
    git -C "$TMP/wt-9" commit -qam fixes
    COPILOT_NOTE="gate or guardrails failed while addressing Copilot's comments"
    return 1
  }
  run finish_task "$REPO"
  [ "$status" -eq 2 ]
  [[ $output == *"needs a human"*"the worktree holds commits after ${pushed:0:7}, which the pull request lacks"* ]]
  [[ $(<"$TMP/bd.log") != *" close toy-9"* ]]
}

@test "finish_task: a bead bd keeps open, as bd 1.3 does one with open children, ends the run as done all the same" {
  make_repo
  add_origin
  task_opened
  take_turn() { :; }
  gh() { :; }
  bd() {
    case "$*" in
      *" close "*)
        printf 'cannot close toy-9: 1 open child issue(s); close children first or use --force to override\n' >&2
        return 1
        ;;
    esac
  }
  ROUND=1 VERDICT=APPROVE FACTORY_PR=0
  printf 'echo x\n' >"$TMP/wt-9/run.sh"
  git -C "$TMP/wt-9" commit -qam work
  gate_then_guards builder 1
  # not through run, which turns errexit off: the close stopped the run under it
  (finish_task "$REPO") >"$TMP/out" 2>&1
  grep -qF "bd kept toy-9 open: cannot close toy-9: 1 open child issue(s); close children first or use --force to override; close it once bd lets you (bd -C " "$TMP/out"
  grep -qF " close toy-9): until then the tasks it blocks wait, and factory clean keeps its branch unless its pull request shows as merged" "$TMP/out"
  grep -qF "done: branch factory/toy-9" "$TMP/out"
}

@test "metric: an event is a JSON line beside the tasks' state, digits as numbers; outside a task there is none" {
  TASK_ID=toy-1
  metric gate label 1 ok 0 secs 12 note $'two\nlines' version 0.2.0 sha 007
  run jq -c 'del(.t)' "$TMP/events.jsonl"
  [ "$output" = '{"task":"toy-1","event":"gate","label":1,"ok":0,"secs":12,"note":"two\nlines","version":"0.2.0","sha":"007"}' ]
  jq -e '.t | test("^[0-9-]{10}T[0-9:]{8}Z$")' "$TMP/events.jsonl"
  TASK_ID="" metric gate ok 1
  [ "$(grep -c '' "$TMP/events.jsonl")" -eq 1 ]
}

@test "tool_version: the version a tool gives, the number and what clings to it; nothing where the tool fails, gives none or is missing" {
  herdr() { [[ $* == --version ]] && echo "herdr 0.9.5"; }
  claude() { echo "2.1.332 (Claude Code)"; }
  codex() { echo "codex-cli 0.173.0-alpha.2"; }
  [ "$(real_tool_version herdr)" = 0.9.5 ]
  [ "$(real_tool_version claude)" = 2.1.332 ]
  [ "$(real_tool_version codex)" = 0.173.0-alpha.2 ]
  herdr() {
    echo "herdr 0.9.5"
    return 1
  }
  claude() { echo "Claude Code"; }
  for tool in herdr claude no-such-tool-of-factory; do
    run real_tool_version "$tool"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
  done
}

@test "run_begins: a run records its start, with Factory's version, the agents' models and the versions of Herdr, Claude Code and Codex, and a die its end, once" {
  fake_task
  tool_version() { real_tool_version "$@"; }
  herdr() { echo "herdr 0.9.5"; }
  claude() { echo "2.1.332 (Claude Code)"; }
  codex() { return 127; } # as one that is missing: its version stays empty, and the run begins
  dies() {
    run_begins written
    STEP=building
    die "boom"
  }
  run dies
  [ "$status" -eq 1 ]
  # each agent's model and effort, a word each
  run jq -c 'select(.event == "run") | del(.t, .task, .commit) | (.plan, .build, .review) |= (split(" ") | length)' "$TMP/events.jsonl"
  [ "$output" = "{\"event\":\"run\",\"from\":\"written\",\"version\":\"$FACTORY_VERSION\",\"plan\":2,\"build\":2,\"review\":2,\"approval\":\"ask\",\"herdr\":\"0.9.5\",\"claude\":\"2.1.332\",\"codex\":\"\"}" ]
  run jq -c 'select(.event != "run") | del(.t, .task)' "$TMP/events.jsonl"
  [ "$output" = '{"event":"end","outcome":"failed","step":"building"}' ]
}

@test "run_begins: the end of a run that dies names the error its last turn ended in" {
  fake_task
  FACTORY_HOME=$TMP
  dying() { # error: a run that dies after a turn that ended in it, if in any
    run_begins planned
    AGENT_ERROR=$1
    die "the run cannot go on"
  }
  run dying "account 0 Your token has expired. Sign in."
  [ "$status" -eq 1 ]
  [ "$(jq -sc '.[-1] | [.event, .outcome, .why]' "$TMP/events.jsonl")" = '["end","failed","Your token has expired. Sign in."]' ]
  run dying ""
  [ "$status" -eq 1 ]
  [ "$(jq -sc '.[-1] | [.event, .outcome, .why]' "$TMP/events.jsonl")" = '["end","failed",null]' ]
}

@test "timed_turn and run_end: a turn is recorded as it ends, and so far when the run ends in it" {
  fake_task
  RUN_ENDED=0
  rest_of_turn() { :; }
  timed_turn rest_of_turn toy-1-plan
  [ -z "$TURN_AT" ]
  # a turn the run stops in, as by Ctrl-C after the human answered in it, is the agents' so far,
  # so that factory stats has a turn to take the answer's time from
  TURN_AT=$((SECONDS - 7)) TURN_AGENT=build
  run_end interrupted
  [ -z "$TURN_AT" ]
  [ "$(jq -sr '.[0] | "\(.event) \(.agent) \(.secs <= 1)"' "$TMP/events.jsonl")" = "turn plan true" ]
  [ "$(jq -sr '.[1] | "\(.event) \(.agent) \(.secs >= 7 and .secs <= 8)"' "$TMP/events.jsonl")" = "turn build true" ]
  [ "$(jq -sr '.[2] | "\(.event) \(.outcome)"' "$TMP/events.jsonl")" = "end interrupted" ]
}

@test "time_mark and secs_since: the seconds since a mark the machine was awake; the shell's without awake seconds at both ends, 0 without a mark" {
  awake_secs() { echo 5600; }
  mark=$(time_mark)
  [ "${mark#* }" = 5600 ]
  # an hour ago by the wall clock, and the machine slept 50 minutes of it
  mark="$((SECONDS - 3600)) 5000"
  [ "$(secs_since "$mark")" -eq 600 ]
  # no awake seconds now, none at the mark, or fewer now than then: the shell's, sleep and all
  awake_secs() { return 1; }
  secs=$(secs_since "$mark")
  [[ $secs -ge 3600 && $secs -le 3601 ]]
  awake_secs() { echo 5600; }
  secs=$(secs_since "${mark% *}")
  [[ $secs -ge 3600 && $secs -le 3601 ]]
  awake_secs() { echo 4000; }
  secs=$(secs_since "$mark")
  [[ $secs -ge 3600 && $secs -le 3601 ]]
  [ "$(secs_since "")" -eq 0 ]
}

@test "timed_turn: a turn's time is the seconds the machine was awake in it, by its own clock" {
  fake_task
  AWAKE=100
  awake_secs() { echo "$AWAKE"; }
  rest_of_turn() { AWAKE=$((AWAKE + 600)); }
  timed_turn rest_of_turn toy-1-build
  [ "$(jq -r '"\(.event) \(.agent) \(.secs)"' "$TMP/events.jsonl")" = "turn build 600" ]
}

@test "run_end: once a run; an orderly end records each agent's tokens from its transcript, a Claude Code message once, its subagents' too" {
  fake_task
  STEP=finishing PLAN_AGENT=toy-1-plan BUILD_AGENT=toy-1-build REVIEW_AGENT=toy-1-review
  export CLAUDE_CONFIG_DIR=$TMP/claude CODEX_HOME=$TMP/codex
  herdr() { # agent get <name>: the planner's and the reviewer's sessions; the builder's it cannot tell
    case $3 in
      toy-1-plan) printf '{"result":{"agent":{"agent_session":{"agent":"claude","value":"p-1"}}}}\n' ;;
      toy-1-review) printf '{"result":{"agent":{"agent_session":{"agent":"codex","value":"r-1"}}}}\n' ;;
      *) return 1 ;;
    esac
  }
  mkdir -p "$TMP/claude/projects/-wt/p-1/subagents" "$TMP/codex/sessions/2026/10/15"
  local u='"usage":{"input_tokens":1,"cache_creation_input_tokens":10,"cache_read_input_tokens":100,"output_tokens":5}'
  {
    printf '{"type":"assistant","message":{"id":"m1",%s}}\n' "$u" "$u" # one message in two blocks
    printf '{"type":"user","message":{"content":"go on"}}\n'
    printf '{"type":"assistant","message":{"id":"m2",%s}}\n' "$u"
  } >"$TMP/claude/projects/-wt/p-1.jsonl"
  printf '{"type":"assistant","message":{"id":"m3",%s}}\n' "$u" >"$TMP/claude/projects/-wt/p-1/subagents/agent-a.jsonl"
  counted() { # input cached output: a count in a Codex transcript, the session's total so far
    printf '{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":%s,"cached_input_tokens":%s,"output_tokens":%s}}}}\n' "$@"
  }
  {
    counted 50 40 7
    printf '{"type":"event_msg","payload":{"type":"token_count","info":null}}\n'
    counted 90 80 9
  } >"$TMP/codex/sessions/2026/10/15/rollout-2026-10-15T10-00-00-r-1.jsonl"
  RUN_ENDED=0
  run_end "done" 2>"$TMP/err"
  run_end failed # a die after it records nothing more
  run jq -c 'del(.t, .task)' "$TMP/events.jsonl"
  [ "${lines[0]}" = '{"event":"end","outcome":"done","step":"finishing"}' ]
  [ "${lines[1]}" = '{"event":"tokens","agent":"plan","session":"p-1","in":333,"cached":300,"out":15}' ]
  [ "${lines[2]}" = '{"event":"tokens","agent":"review","session":"r-1","in":90,"cached":80,"out":9}' ]
  [ "${#lines[@]}" -eq 3 ]
  grep -q 'no token counts for toy-1-build' "$TMP/err"
  # an interrupted or failed run records its end alone
  RUN_ENDED=0
  run_end interrupted
  [ "$(jq -sc 'map(.event)' "$TMP/events.jsonl")" = '["end","tokens","tokens","end"]' ]
}

@test "answer_event: each answer's gate, kind and note, and how long its gate had waited" {
  fake_task
  ASKED_AT=$((SECONDS - 42))
  answer_event "plan approved"
  answer_event "plan approved, protected paths allowed"
  answer_event $'note on the build: rename the flag\nand its test'
  answer_event "build aborted"
  answer_event "plan sent back for another review round"
  answer_event "the planner asked: Which flag? Answer: --verbose Notes: the one approved" # no gate's
  run jq -c '[.gate, .answer, .note]' "$TMP/events.jsonl"
  [ "${lines[0]}" = '["plan","approve",""]' ]
  [ "${lines[1]}" = '["plan","waive",""]' ]
  [ "${lines[2]}" = '["build","note","rename the flag\nand its test"]' ]
  [ "${lines[3]}" = '["build","abort",""]' ]
  [ "${lines[4]}" = '["plan","again",""]' ]
  [ "${#lines[@]}" -eq 5 ]
  [ "$(jq -s 'map(.secs >= 42) | all' "$TMP/events.jsonl")" = true ]
}

@test "run_gate and guard_branch: each gate run and guardrail check recorded, with the checks that failed" {
  fake_task
  WT=$TMP/wt BRANCH=work
  mkdir -p "$TMP/wt/.factory/run" "$TASK_STATE"
  sleep() { return 1; } # no heartbeat, whose sleep would outlast the test
  run_gate "$TMP/wt" true "$TMP/wt/.factory/run/gate-1.log" 2>/dev/null
  run run_gate "$TMP/wt" false "$TMP/wt/.factory/run/gate-copilot-2.log"
  [ "$status" -eq 1 ]
  local c
  for c in top clean commits readable artifacts protected run_dir ignored symlinks; do
    eval "guard_$c() { :; }"
  done
  guard_tests() { return 1; }
  guard_lines() { return 1; }
  task_head() { HEAD_SHA=abc; }
  recorded() { printf abc; } # the gate passed on the tip
  task_base() { printf base; }
  took_in() { return 1; }
  run guard_branch
  [ "$status" -eq 1 ]
  guard_lines() { :; }
  guard_tests() { :; }
  guard_branch
  recorded() { printf def; } # it passed on another commit
  run guard_branch
  [ "$status" -eq 1 ]
  run jq -c 'del(.t, .task, .secs)' "$TMP/events.jsonl"
  [ "${lines[0]}" = '{"event":"gate","label":1,"ok":1}' ]
  [ "${lines[1]}" = '{"event":"gate","label":"copilot-2","ok":0}' ]
  [ "${lines[2]}" = '{"event":"guard","ok":0,"failed":"tests lines"}' ]
  [ "${lines[3]}" = '{"event":"guard","ok":1}' ]
  [ "${lines[4]}" = '{"event":"guard","ok":0,"failed":"ungated"}' ]
}

@test "run_gate: a gate that reads its input finds none, and leaves what you type for Factory" {
  fake_task
  mkdir -p "$TMP/wt/.factory/run" "$TASK_STATE"
  sleep() { return 1; }
  { run_gate "$TMP/wt" '! read -r _' "$TMP/wt/.factory/run/gate-1.log" && read -r REPLY; } <<<typed 2>/dev/null
  [ "$REPLY" = typed ]
}

@test "run_gate: the heartbeat's sleep, which outlives the gate, holds no pipe of Factory's output open" {
  fake_task
  mkdir -p "$TMP/wt/.factory/run" "$TASK_STATE"
  sleep() { command sleep 5; } # the heartbeat's five minutes, shortened
  # a pipe from the run ends when the gate is done, though the heartbeat's sleep goes on
  { run_gate "$TMP/wt" true "$TMP/wt/.factory/run/gate-1.log" 2>&1 | cat >"$TMP/out" 2>/dev/null; } 3>&- &
  local pipe=$! i
  for i in $(seq 20); do
    kill -0 "$pipe" 2>/dev/null || break
    command sleep 0.1
  done
  run kill -0 "$pipe"
  [ "$status" -ne 0 ]
  grep -q 'gate passed' "$TMP/out"
}

@test "cmd_stats: a row a task, the means per finished task by version, the guardrails that failed, your notes" {
  make_repo
  run cmd_stats "$REPO"
  [[ $output == *"no runs of the tasks of $REPO recorded yet"* ]]
  local file
  file=$(events_file "$(repo_state "$REPO")")
  mkdir -p "${file%/*}"
  ev() { printf '{"t":"2026-10-15T%s:00Z","task":"%s","event":"%s"%s}\n' "$@" >>"$file"; }
  ev 08:00 bk-a1 run ',"from":"start","version":"0.1.11"'
  ev 08:05 bk-a1 question ',"agent":"plan","secs":120'
  ev 08:10 bk-a1 turn ',"agent":"plan","secs":600'
  ev 08:15 bk-a1 plan_review ',"round":1,"verdicts":"REVISE APPROVE"'
  ev 08:20 bk-a1 plan_review ',"round":2,"verdicts":"APPROVE APPROVE"'
  ev 08:30 bk-a1 answer ',"gate":"plan","answer":"note","note":"keep it in one module:\n\n* test it\n  2) no new flags\n-1 as a default is fine","secs":300'
  ev 08:40 bk-a1 answer ',"gate":"plan","answer":"approve","note":"","secs":60'
  ev 09:00 bk-a1 turn ',"agent":"build","secs":1800'
  ev 09:10 bk-a1 gate ',"label":1,"ok":0,"secs":400'
  ev 09:20 bk-a1 gate ',"label":2,"ok":1,"secs":420'
  ev 09:21 bk-a1 guard ',"ok":0,"failed":"tests lines"'
  ev 09:30 bk-a1 gate ',"label":3,"ok":1,"secs":410'
  ev 09:31 bk-a1 guard ',"ok":1'
  ev 09:40 bk-a1 review ',"round":3,"verdicts":"APPROVE APPROVE"'
  ev 09:50 bk-a1 answer ',"gate":"build","answer":"approve","note":"","secs":200'
  ev 09:52 bk-a1 wait ',"agent":"review","why":"limit","error":"usage limit","secs":7200'
  ev 09:54 bk-a1 wait ',"agent":"review","why":"outage","error":"overloaded","secs":60'
  ev 09:55 bk-a1 end ',"outcome":"done","step":"finishing"'
  ev 09:55 bk-a1 tokens ',"agent":"plan","session":"s1","in":2000000,"cached":1800000,"out":50000'
  ev 09:55 bk-a1 tokens ',"agent":"build","session":"s2","in":3000000,"cached":2800000,"out":150000'
  ev 10:00 bk-b2 run ',"from":"start","version":"0.2.0"'
  ev 10:20 bk-b2 turn ',"agent":"plan","secs":900'
  ev 10:25 bk-b2 plan_review ',"round":1,"verdicts":"APPROVE APPROVE"'
  ev 10:30 bk-b2 gate ',"label":1,"ok":1,"secs":30'
  ev 10:31 bk-b2 guard ',"ok":0,"failed":"tests"'
  printf '{"t":"2026-10-15T10:32:00Z","task":"bk-b2","eve\n' >>"$file" # torn, as by a run that died writing it
  run cmd_stats "$REPO"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "TASK   OUTCOME  VERSION  PLAN  BUILD  GATE  GUARD  REVISE  NOTES  AGENTS  GATING  YOU   TOKENS" ]
  [ "${lines[1]}" = "bk-a1  done     0.1.11      2      3     1      1       1      1     38m     20m  11m  5M/200k" ]
  [ "${lines[2]}" = "bk-b2  running  0.2.0       1      1     0      1       0      0     15m     30s   0s        -" ]
  # the means line up under the rows' numbers
  [[ $output == *"by Factory version"$'\n'"VERSION                  PLAN  BUILD  GATE  GUARD  REVISE  NOTES  AGENTS  GATING  YOU   TOKENS"$'\n'"0.1.11 (1 task, 1 done)     2      3     1      1       1      1     38m     20m  11m  5M/200k"$'\n'* ]]
  [[ $output != *"0.2.0 ("* ]] # a task still running counts in no mean
  [[ $output == *"guardrails that failed: tests 2, lines 1"* ]]
  [[ $output == *"waited out, limits and outages: review 2h1m (2×)"* ]]
  # a note on one line, its lines' list markers and blank lines left out, cut nowhere off a terminal
  [[ $output == *"your notes, latest first:"$'\n'"  bk-a1      plan   2026-10-15  keep it in one module: · test it · no new flags · -1 as a default is fine"$'\n'* ]]
  [[ ${lines[0]}${lines[1]} != *$'\e['* ]] # no colour off a terminal
  # on one, the headers are bold and an outcome has its colour
  painted() { jq -cR 'fromjson?' "$file" | jq -rs --argjson color 1 --argjson width 0 "$(stats_jq)"; }
  run painted
  [[ ${lines[0]} == $'\e[1mTASK '* ]]
  [[ ${lines[1]} == "bk-a1  "$'\e[38;2;170;217;76mdone   \e[m  0.1.11 '* ]]
  # and a note is cut to its width, … for what is cut off, but to no fewer than 20 characters
  fitted() { jq -cR 'fromjson?' "$file" | jq -rs --argjson color 0 --argjson width "$1" "$(stats_jq)"; }
  run fitted 62
  [[ $output == *$'\n'"  bk-a1      plan   2026-10-15  keep it in one module: · test…" ]]
  run fitted 30
  [[ $output == *$'\n'"  bk-a1      plan   2026-10-15  keep it in one modu…" ]]
  # past 20 tasks, the rows say how many earlier ones they leave out; a means label wider than
  # task, outcome and version widens the version column, and the means stay under the rows
  local i
  for i in $(seq 1 20); do
    ev 11:00 "bk-c$i" run ',"from":"start","version":"0.2.0-rc.1"'
    ev 11:30 "bk-c$i" end ',"outcome":"done","step":"finishing"'
  done
  run cmd_stats "$REPO"
  [[ $output == *"(2 earlier task(s) left out here; the means count them)"* ]]
  [[ $output != *$'\n'"bk-a1 "* ]] # no row, however wide the column; the notes' lines are indented
  [[ $output != *$'\n'"bk-b2 "* ]]
  [ "${lines[0]}" = "TASK    OUTCOME  VERSION        PLAN  BUILD  GATE  GUARD  REVISE  NOTES  AGENTS  GATING  YOU   TOKENS" ]
  [ "${lines[1]}" = "bk-c1   done     0.2.0-rc.1        0      0     0      0       0      0      0s      0s   0s        -" ]
  [[ $output == *$'\n'"0.2.0-rc.1 (20 tasks, 20 done)     0      0     0      0       0      0      0s      0s   0s        -"* ]]
}
