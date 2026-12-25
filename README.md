# DynamicPlanTree

A Rust workspace implementing a hierarchical state-machine, planning, and concurrent execution framework (`dynamic_plan_tree`), accompanied by runtime enum downcasting helpers (`enum_cast`, `enum_cast_derive`) and an early Godot 3 editor prototype (`plan_tree_editor`).

`DynamicPlanTree` models execution as a recursive tree of `Plan` nodes. Each node pairs an optional `Behaviour` (lifecycle hooks, completion `status`, and `utility`) with sorted child subplans and predicate-guarded `Transition` rules that switch sets of active subplans each tick.

## Overview & Execution Model

Each call to `Plan::run` on the root node advances the tree by one tick:

1. **Enter (`enter`)**: If the plan is inactive (`run_countdown == u32::MAX`), sets `run_countdown = 0`, creates a `tracing` debug span, calls `Behaviour::on_entry`, and recursively enters inactive child subplans with `autostart: true`.
2. **Evaluate transitions**: Snapshots the names of currently active child plans into a `HashSet`, then evaluates `transitions`. For each transition whose `src` plans are all active and whose `Predicate::evaluate` returns `true`, exits any `src` plan not in `dst` and enters any `dst` plan not in `src`.
3. **Prepare (`on_prepare`)**: If `run_interval > 0` and `run_countdown == 0`, calls `Behaviour::on_prepare`. If the plan became inactive during `on_prepare`, the tick returns early without running children or `on_run`.
4. **Run active children**: Recursively calls `run()` on every active child subplan. Children are stored sorted by `name` (lexicographic priority order) and executed sequentially by default, or bridged through `rayon::par_bridge()` when the `rayon` feature is enabled.
5. **Run (`on_run`) & countdown**: If `run_interval == 0`, returns without calling `on_run`. Otherwise, if `run_countdown == 0`, calls `Behaviour::on_run` and resets `run_countdown = run_interval`, then decrements `run_countdown` by `1`.
6. **Exit (`exit` / `Drop`)**: Exiting a plan recursively exits all active child plans, calls `Behaviour::on_exit` (unless `exclude_self` is `true`), sets `run_countdown = u32::MAX`, and clears the `tracing` span. Dropping an active `Plan` also triggers `Behaviour::on_exit` on its behaviour.

During every behaviour callback, `Plan` temporarily moves `behaviour` out via `std::mem::take` so the callback receives both `&mut Self` (the behaviour) and `&mut Plan<C>` without aliasing, then puts it back afterward.

### `Plan::run` Tick Lifecycle

```mermaid
flowchart TD
    Start["Plan::run()"] --> Enter["enter(None) if inactive: on_entry + autostart children"]
    Enter --> Snapshot["Snapshot active child names"]
    Snapshot --> Trans["Evaluate transitions (all src active and predicate true)"]
    Trans --> Switch["exit_plan(src not in dst) and enter_plan(dst not in src)"]
    Switch --> PrepCheck{"run_interval > 0 and run_countdown == 0?"}
    PrepCheck -- "Yes" --> OnPrepare["on_prepare(plan)"]
    PrepCheck -- "No" --> ActiveCheck
    OnPrepare --> ActiveCheck{"plan.active()?"}
    ActiveCheck -- "No" --> EarlyExit["Return early (exited during prepare)"]
    ActiveCheck -- "Yes" --> Children["Recursively run() active child subplans (sorted or rayon)"]
    Children --> IntervalCheck{"run_interval == 0?"}
    IntervalCheck -- "Yes" --> Done["Return"]
    IntervalCheck -- "No" --> RunCheck{"run_countdown == 0?"}
    RunCheck -- "Yes" --> OnRun["on_run(plan) and reset countdown = run_interval"]
    RunCheck -- "No" --> Dec["run_countdown -= 1"]
    OnRun --> Dec
    Dec --> Done
    Switch -. "on exit_plan / exit" .-> OnExit["Recursive child exit + on_exit(plan)"]
```

### Workspace Crates & Prototype

```mermaid
flowchart LR
    DPT["dynamic_plan_tree (core crate)"] --> EC["enum_cast (EnumCast / EnumRef / IntoEnum)"]
    EC --> ECD["enum_cast_derive (proc-macro)"]
    DPT --> ED["enum_dispatch 0.3"]
    DPT --> SV["serde-value 0.7"]
    DPT --> TR["tracing 0.1"]
    DPT -. "optional feature: serde" .-> Serde["serde 1.0"]
    DPT -. "optional feature: rayon" .-> Rayon["rayon 1.5"]
    Editor["plan_tree_editor (Godot 3 WIP prototype)"] -. "early JSON/schema snapshot" .-> DPT
```

## Core Concepts & Traits

| Item | Location | Description |
| --- | --- | --- |
| `Config` | `dynamic_plan_tree/src/plan.rs` | Marker trait binding concrete `Predicate` and `Behaviour` types (with feature-gated `Send`, `Serialize`, and `DeserializeOwned` bounds). |
| `Plan<C>` | `dynamic_plan_tree/src/plan.rs` | Tree node holding `name`, `run_countdown`, `run_interval`, `autostart`, `behaviour`, `transitions`, sorted `plans`, `data: HashMap<String, serde_value::Value>`, and a `tracing::Span`. |
| `Transition<P>` | `dynamic_plan_tree/src/plan.rs` | State transition with `src: Vec<String>`, `dst: Vec<String>`, and `predicate: P`. |
| `Behaviour<C>` | `dynamic_plan_tree/src/behaviour.rs` | Trait (via `behaviour_trait!()` + `#[enum_dispatch]`) defining `status`, `utility`, `on_entry`, `on_exit`, `on_prepare`, and `on_run`. |
| `Predicate` | `dynamic_plan_tree/src/predicate.rs` | Trait (via `predicate_trait!()` + `#[enum_dispatch]`) defining `evaluate(&self, plan: &Plan<impl Config>, src: &[String]) -> bool`. |
| `EnumCast` / `EnumRef` / `IntoEnum` | `enum_cast/src/lib.rs` | Traits (plus `enum_cast!` macro and `#[derive(EnumCast)]`) for dynamic downcasting and construction of `enum_dispatch` enums and structs. |

> **Note:** `behaviour_trait!()` and `predicate_trait!()` are exported so downstream crates can redefine those traits locally when using `#[enum_dispatch]` across crate boundaries.

### Key `Plan` Details

- **Tri-state status**: `Behaviour::status` returns `Option<bool>`, representing `None` (in progress), `Some(true)` (success), or `Some(false)` (failure). Both `status()` and `utility()` may be queried on inactive plans.
- **Sorted subplans**: `Plan::insert` inserts children in lexicographic order of `name` and overwrites any existing child with the same name. `Plan::priority` performs binary search on `name`.
- **Dynamic insertion**: Inserting an active child into an inactive parent exits the child; inserting an inactive child with `autostart: true` into an active parent enters it immediately.
- **Dynamic downcasting**: `Plan::cast`, `Plan::cast_mut`, `Plan::get_cast`, and `Plan::get_cast_mut` wrap `EnumCast` for accessing concrete behaviour structs inside an enum wrapper.
- **Missing transition targets**: `Plan::enter_plan` creates and inserts a non-autostart stub plan if the target name does not exist yet (only when the parent plan is active).

## Built-in Behaviours

`dynamic_plan_tree/src/behaviour.rs` provides a template `Behaviours<C: Config>` enum containing the following behaviours (along with helper functions `evaluate_status` and `max_utility`):

| Behaviour | Form | `status` | `utility` | Runtime Behaviour |
| --- | --- | --- | --- | --- |
| `AllSuccessStatus` | Unit struct | `Some(true)` if `AllSuccess`, `Some(false)` if `AnyFailure`, else `None` | Default (`0.0`) | Status-only wrapper using `evaluate_status`. |
| `AnySuccessStatus` | Unit struct | `Some(true)` if `AnySuccess`, `Some(false)` if `AllFailure`, else `None` | Default (`0.0`) | Status-only wrapper using `evaluate_status`. |
| `EvaluateStatus<C>` | Tuple `(true_pred, false_pred)` | `Some(false)` if second holds, else `Some(true)` if first holds, else `None` | Default (`0.0`) | Evaluates failure predicate before success predicate via `evaluate_status`. |
| `ModifyStatus<C>` | Tuple `(Box<C::Behaviour>, Option<bool>)` | Maps inner `Some(x)` to `self.1.unwrap_or(!x)`; keeps `None` | Inner `utility` | Forwards all lifecycle hooks to inner behaviour; inverts status when `None` or overrides when `Some(bool)`. |
| `MultiBehaviour<C>` | Tuple `(Vec<C::Behaviour>)` | Aggregate AND (`Some(false)` on any failure, else `None` on any `None`, else `Some(true)`) | Sum of inner utilities | Forwards `on_entry`, `on_exit`, `on_prepare`, and `on_run` to each behaviour in order. |
| `RepeatBehaviour<C>` | Struct (`behaviour`, `condition`, `iterations`, `stop_value`) | `None` while repeating; `Some(stop_value)` if inner hits `stop_value`; `Some(!stop_value)` when stopped by `condition` or `iterations` | Inner `utility` | Construct via `RepeatBehaviour::new(b)` (`condition: None`, `iterations: usize::MAX`, `stop_value: false`). Resets inner behaviour (`on_exit` then `on_entry`) on each completed non-stop iteration. |
| `SequenceBehaviour` | Tuple `(Vec<String>)` (`Default`) | Delegates to `AllSuccessStatus` | Default (`0.0`) | Expects linear success transitions with one active child at a time. On `on_prepare`, jumps back to the first previously visited inactive child whose status is no longer `Some(true)`. |
| `FallbackBehaviour` | Tuple `(Vec<String>)` (`Default`) | Delegates to `AnySuccessStatus` | Default (`0.0`) | Expects linear failure transitions with one active child at a time. On `on_prepare`, jumps back to the first previously visited inactive child whose status is no longer `Some(false)`. |
| `MaxUtilBehaviour` | Unit struct | Active child's `status` (or `None`) | Max utility across child plans (`0.0` if empty) | Expects no transitions and one active child at a time. On `on_prepare`, switches to the child returned by `max_utility`. |

## Built-in Predicates

`dynamic_plan_tree/src/predicate.rs` provides a template `Predicates` enum containing constant, boolean combinator, and child-status predicates:

| Predicate | Form | Evaluation Semantics |
| --- | --- | --- |
| `True` | Unit struct | Always returns `true`. |
| `False` | Unit struct | Always returns `false`. |
| `And<P>` | Tuple `(Vec<P>)` | `true` if all inner predicates return `true`. |
| `Or<P>` | Tuple `(Vec<P>)` | `true` if any inner predicate returns `true`. |
| `Xor<P>` | Tuple `(Vec<P>)` | `true` if an odd number of inner predicates return `true`. |
| `Not<P>` | Tuple `(Box<P>)` | Logical negation of inner predicate. |
| `Nand<P>` | Tuple `(Vec<P>)` | `true` if not all inner predicates return `true`. |
| `Nor<P>` | Tuple `(Vec<P>)` | `true` if no inner predicate returns `true`. |
| `Xnor<P>` | Tuple `(Vec<P>)` | `true` if an even number of inner predicates return `true`. |
| `AllSuccess` | Unit struct | Checks `src` children (or all `plan.plans` if `src` is empty); `true` if all return `Some(true)` (`None` counts as not-success). |
| `AnySuccess` | Unit struct | Checks `src` children (or all `plan.plans` if `src` is empty); `true` if any returns `Some(true)` (`None` counts as not-success). |
| `AllFailure` | Unit struct | Checks `src` children (or all `plan.plans` if `src` is empty); `true` if all return `Some(false)` (`None` counts as not-failure). |
| `AnyFailure` | Unit struct | Checks `src` children (or all `plan.plans` if `src` is empty); `true` if any returns `Some(false)` (`None` counts as not-failure). |

> Missing plan names in `src` are skipped via `filter_map(|p| plan.get(p))`.

## Cargo Features & Requirements

All Rust crates target **Rust edition 2021** (version `0.1.0`). No custom `[features]` table is declared; `dynamic_plan_tree` exposes optional dependencies directly as features:

| Feature | Optional Crate | Effect |
| --- | --- | --- |
| *(default)* | — | Sequential execution over sorted subplans; no `Serialize`/`Deserialize` derives or `Send` bounds. |
| `serde` | `serde = "1.0"` (`derive`) | Re-exports `Serialize`/`Deserialize`, derives them on `Transition`, `Plan` (`run_countdown` defaults to `u32::MAX`, `span` is skipped), built-in behaviours, and built-in predicates; adds `Serialize + DeserializeOwned` bounds to `Config::Predicate` and `Config::Behaviour`. |
| `rayon` | `rayon = "1.5"` | Parallelizes child subplan iteration in `Plan::run`, `Plan::enter`, and `Plan::exit` via `par_bridge()`; adds `Send` bounds to `Config::Predicate` and `Config::Behaviour`. Child execution order is no longer guaranteed to follow sorted priority order. |

Other dependencies of `dynamic_plan_tree`: `enum_cast` (path), `enum_dispatch = "0.3"`, `serde-value = "0.7"` (always enabled for `Plan::data`), and `tracing = "0.1"`. `enum_cast_derive` depends on `syn = "1.0"` and `quote = "1.0"`.

## Build, Test & Usage

### Build & Test Commands

```bash
# Default (no optional features)
cargo test

# With serde serialization and schema tests (generate_schema, generate_plan)
cargo test --features serde

# With rayon parallel execution
cargo test --features rayon

# With all optional features enabled
cargo test --all-features
```

### Minimal Usage Example

Adapted from the `cycle_plans` test in `dynamic_plan_tree/src/plan.rs`:

```rust
use dynamic_plan_tree::{
    predicate, Behaviour, Config, EnumCast, IntoEnum, Plan, Transition,
};

#[derive(Default, Debug, EnumCast)]
struct RunCountBehaviour {
    entry_count: u32,
    exit_count: u32,
    run_count: u32,
}

impl<C: Config> Behaviour<C> for RunCountBehaviour {
    fn status(&self, _plan: &Plan<C>) -> Option<bool> {
        None
    }
    fn on_entry(&mut self, _plan: &mut Plan<C>) {
        self.entry_count += 1;
    }
    fn on_exit(&mut self, _plan: &mut Plan<C>) {
        self.exit_count += 1;
    }
    fn on_run(&mut self, _plan: &mut Plan<C>) {
        self.run_count += 1;
    }
}

struct AppConfig;

impl Config for AppConfig {
    type Predicate = predicate::Predicates;
    type Behaviour = RunCountBehaviour;
}

fn new_plan(name: &str, autostart: bool) -> Plan<AppConfig> {
    Plan::new(RunCountBehaviour::default(), name, 1, autostart)
}

fn main() {
    let mut root = new_plan("root", true);
    root.transitions = vec![
        Transition {
            src: vec!["A".into()],
            dst: vec!["B".into()],
            predicate: predicate::True.into_enum().unwrap(),
        },
        Transition {
            src: vec!["B".into()],
            dst: vec!["C".into()],
            predicate: predicate::True.into_enum().unwrap(),
        },
        Transition {
            src: vec!["C".into()],
            dst: vec!["A".into()],
            predicate: predicate::True.into_enum().unwrap(),
        },
    ];
    root.insert(new_plan("A", true));
    root.insert(new_plan("B", false));
    root.insert(new_plan("C", false));

    // Each call to `run()` advances one tick: A -> B -> C -> A.
    root.run();
    assert!(root.get("B").unwrap().active());

    root.run();
    assert!(root.get("C").unwrap().active());

    root.exit(false);
}
```

When enabling the `serde` feature on `dynamic_plan_tree`, also derive `Serialize` and `Deserialize` on your custom `Behaviour` (and `Predicate`, if custom) types. When deriving `EnumCast` on an `enum` of newtype variants, bring `EnumRef` into scope alongside `EnumCast` (e.g., via `use dynamic_plan_tree::*;`).

## Project Structure

| Path | Type | Description |
| --- | --- | --- |
| `dynamic_plan_tree/` | Workspace crate | Core library: `Plan`, `Config`, `Transition`, `Behaviour`, `Predicate`, built-in template enums, and unit/serialization tests. |
| `enum_cast/` | Workspace crate | Runtime enum inspection and downcasting traits (`EnumCast`, `EnumRef`, `IntoEnum`) and the `enum_cast!` macro. |
| `enum_cast_derive/` | Workspace proc-macro crate | Implements `#[derive(EnumCast)]` for newtype-variant enums and structs. |
| `plan_tree_editor/` | Non-workspace directory | **Early WIP Godot 3 prototype** (`config_version=4`, GLES2) for loading and viewing JSON plan trees and `serde-reflection` schemas in a `GraphEdit` UI. Its bundled `schema.json` and `plan_tree.json` reflect an older schema snapshot (`BehaviourEnum`/`PredicateEnum`, `RepeatBehaviour.retry`, `active`) than the current Rust crates (`Behaviours`/`Predicates`, `RepeatBehaviour.stop_value`, `run_countdown`). |

## Related Repos

- [`wzli/future_behavior_states`](https://github.com/wzli/future_behavior_states) — Compose Behavior Trees and State Machines for Rust Async with minimal abstraction.
- [`wzli/screeps-arena-starter-rust`](https://github.com/wzli/screeps-arena-starter-rust) — Starter Rust AI for Screeps Arena, the JavaScript-based strategy game.
