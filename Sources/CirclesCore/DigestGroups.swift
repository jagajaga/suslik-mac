/// The group each card ready_reason is counted in (frontdesk/vectors/digest_groups.json): desk-core's digest counts and
/// lines and the apps' Asks row group cards by this one table, so the row and the digest line never disagree.
/// ready: ready to send; held: a hold, over budget, a suspension, an own text the draft check held; needs_answer: no template draft at all; review: a full
/// template draft the owner checks before it goes (every other reason, a new one too).
public enum DigestGroups {
  public static let groups = ["ready", "held", "needs_answer", "review"]
  public static let reasons: [String: String] = [
    "ready": "ready",
    "hold": "held", "over_budget": "held", "suspended": "held", "check_held": "held",
    "no_draft": "needs_answer", "owner_only": "needs_answer", "unread": "needs_answer", "unreadable": "needs_answer",
    // on a list that blocks (suslik#295): only the polite no goes
    "blocked": "needs_answer",
    "blocking": "review", "checking": "review", "first_ask": "review", "no_approval": "review", "quote": "review",
    "stale": "review", "today": "review", "unconfirmed": "review",
  ]
  public static func group(_ reason: String) -> String { reasons[reason] ?? "review" }
}
