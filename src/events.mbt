// Event pipeline. Every state change the engine reports funnels through
// these helpers, so emission stays uniform and easy to extend (filtering,
// metrics) without touching call sites.

///|
/// Emits a Rule lifecycle event for `rule`. Callers pass the state the rule
/// is entering; the slug conversion and field wiring live here.
fn Manager::emit_rule_event(
  self : Manager,
  rule : Rule,
  state~ : RuleState,
  message~ : String = "",
) -> Unit {
  (self.emit)({
    kind: Rule,
    server_id: rule.server_id,
    rule_id: rule.id,
    state: state.slug(),
    message,
  })
}
