#!/usr/bin/env bats
# R324 (T227): a plan never closes with a task its builder did not carry out. The build
# workflow's builder answer reports each task of the plan as done or not done with a reason;
# when one is not done the workflow blocks the plan through vbw naming that task (vbw plan
# block ID --task N REASON) and never counts it done. The Dev's instructions say a task it
# cannot carry out (it needs a lane, lock, resource, access or the main session it does not
# have; running a check that cannot run in an agent is such a task) is blocked naming the
# task, never finished or skipped. L1: the workflow with a stubbed runtime
# (tests/helpers/run-workflow.js, no model) and the text of plugin/agents/dev.md.

load helper

RUN="$BATS_TEST_DIRNAME/helpers/run-workflow.js"
WF="$PLUGIN_ROOT/workflows"
CLOSE='{"ended":true,"recorded":true,"report":"all recorded; run ended","refused":[],"state":"{\"open\":false,\"recorded\":{\"P1.1\":true,\"P1.2\":true}}"}'

# build_run DEV_P1.1 DEV_P1.2: the build workflow for P1.1 and P1.2 with those builder answers.
build_run() {
  node "$RUN" "$WF/building.js" '{"plans":["P1.1","P1.2"],"session":"s1"}' \
    "$(jq -nc --argjson a "$1" --argjson b "$2" --argjson k "$CLOSE" '{"dev P1.1": $a, "dev P1.2": $b, "close run": $k}')"
}
answer() { jq -nc --argjson t "$1" '{status: "done", summary: "s", notes: [], refused: [], tasks: $t}'; }

@test "R324 build: the builder's answer must report each task as done or not done with a reason" {
  local out
  out=$(build_run "$(answer '[{"task":1,"done":true,"reason":""}]')" "$(answer '[{"task":1,"done":true,"reason":""}]')")
  printf '%s' "$out" | jq -e '[.calls[] | select(.opts.label == "dev P1.1")][0].opts.schema
    | (.required | index("tasks")) != null
    and .properties.tasks.type == "array"
    and (.properties.tasks.items.required | sort) == ["done", "reason", "task"]
    and .properties.tasks.items.properties.task.type == "integer"
    and .properties.tasks.items.properties.done.type == "boolean"
    and .properties.tasks.items.properties.reason.type == "string"' > /dev/null \
    || { printf '%s' "$out" | jq -c '[.calls[] | select(.opts.label == "dev P1.1")][0].opts.schema'; false; }
}

@test "R324 build: a task not done blocks its plan through vbw naming the task and the reason, the plan never counts as done, and a plan whose tasks were all done is left alone" {
  local out prompts
  out=$(build_run "$(answer '[{"task":1,"done":true,"reason":""},{"task":2,"done":false,"reason":"the merge gates need the main session lane"}]')" \
                  "$(answer '[{"task":1,"done":true,"reason":""}]')")
  prompts=$(printf '%s' "$out" | jq -r '[.calls[] | select(.opts.label | startswith("dev ") | not) | .prompt] | join("\n----\n")')
  [[ "$prompts" == *"vbw plan block P1.1 --task 2"* ]] || { echo "no agent was asked to block P1.1 naming task 2:"; echo "$prompts"; false; }
  [[ "$prompts" == *"the merge gates need the main session lane"* ]] || { echo "the block does not carry the builder's reason:"; echo "$prompts"; false; }
  [[ "$prompts" != *"vbw plan block P1.2"* ]] || { echo "P1.2, whose tasks were all done, was blocked"; false; }
  [[ "$prompts" != *"vbw plan done P1.1"* ]] || { echo "the workflow asked for P1.1 to be recorded done"; false; }
  printf '%s' "$out" | jq -e '[.result.results[] | select(.plan == "P1.1")][0].status == "blocked"' > /dev/null \
    || { printf '%s' "$out" | jq -c .result.results; false; }
  printf '%s' "$out" | jq -e '[.result.results[] | select(.plan == "P1.2")][0].status == "done"' > /dev/null \
    || { printf '%s' "$out" | jq -c .result.results; false; }
}

@test "R324 build: the Dev's instructions say a task it cannot carry out is blocked naming the task, never finished or skipped, running a check that cannot run in an agent included" {
  local dev
  dev=$(tr '\n' ' ' < "$PLUGIN_ROOT/agents/dev.md" | tr -s ' ')
  [[ "$dev" == *"vbw plan block P1.2 --task"* ]] || { echo "dev.md does not show vbw plan block with --task"; false; }
  [[ "$dev" == *"lane"* && "$dev" == *"lock"* && "$dev" == *"main session"* ]] || { echo "dev.md does not name what a Dev may lack (a lane, a lock, the main session)"; false; }
  [[ "$dev" == *"never finish"* || "$dev" == *"never mark"* || "$dev" == *"never skip"* ]] || { echo "dev.md does not say such a task is never finished or skipped"; false; }
  [[ "$dev" == *"cannot run in an agent"* ]] || { echo "dev.md does not name a check that cannot run in an agent"; false; }
}
