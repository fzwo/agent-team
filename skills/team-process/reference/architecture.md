# Architecture without an architect (interim rule)

Parked for a fuller discussion. Until then:

## What still matters when change is cheap

- **Duplicated logic drifts.** A bug fixed in one copy stays in the others, because whoever fixes it does not know they exist. One place per rule. When you find a second copy, merge them in the same PR if it is cheap, or file an `idea` issue naming both; never fix one copy silently.
- **Unclear ownership of state** produces the concurrency bugs review rounds keep finding. Every piece of mutable state has one owner, named in `ARCHITECTURE.md`.
- **Missing boundaries make every change touch everything.** Each change then needs more context to make safely, and context is what the owner pays for. Modules with a stated interface keep changes local.
- **Tests coupled to implementation** block refactors the agent would otherwise do for free.

## What matters less

Speculative abstractions for future needs, strict layering for its own sake, and saving typing. If a thing is used once, it can be plain.

## The rule

- Engineering keeps `ARCHITECTURE.md`: the module map (what each module does and depends on), where each kind of state lives and who may change it, the invariants that must hold, and the two or three decisions a newcomer would otherwise get wrong. One page; update it in the PR that changes the structure.
- The reviewer brief asks: does this change fit `ARCHITECTURE.md`? If not, is the change wrong or is the document? Either answer is a finding.
- Every thirty merged PRs, or monthly, a structure review (its PR number and date are kept in `.agent-team/state.md`, "Review audits"): a fresh subagent reads for duplication, boundary leaks, dead code and state with unclear ownership, and files `idea` issues. The engineering agent takes the cheap ones as low-tier PRs. The same subagent, in the same round, answers the prevention question below.

## From findings to prevention

A review that returns a long list of separate bugs, sorted by severity, gets them fixed one by one; nobody asks what they have in common. The owner's guidance (2026-12-31): "we don't want to just look back and say what's bad. Ideally, we get actionable advice for how to prevent whole classes of problems in the future (such as making contradictory states impossible, or how to avoid letting new cases implicitly go to the fallthrough, etc)." So the question **which mistakes keep coming back, and what makes the next one impossible?** is answered at two occasions, each time by a fresh subagent: after a whole-codebase review, which is a review of the code as it stands rather than of a PR, run when the owner asks for one (a project's first review under the process, a large import), by a fresh subagent given that review's findings; and in every structure review, by the subagent that runs it. The input in the second case is the PRs merged since the last structure review's PR number in `.agent-team/state.md` ("Review audits", the "Last structure review" line, not the audit counter above it, which moves every few PRs), read from their titles and bodies with the merged-PR listing in `reference/review.md` without its `Tier: standard` filter, since classes form in every tier (the REST form works in a cloud session; `git log --merges` sees nothing on a squash-merging repository), each a fix with a cause. The output is one `idea` issue per class, with the guard, the bugs it would have prevented, the converted places and what the proof showed; the owner decides on the issue before anything wide is built, and the engineering agent takes an agreed guard as a PR of its own tier.

1. **Group by cause.** Input: the findings of the review, or the fixes merged since the last structure review. Give each one the reason the mistake could be made and go unnoticed, not the place where it showed.
2. **Three or more with one cause is a class.** Decide on the guard for the class first, then on the order of the single fixes. A bug the user must not keep (money, data loss, security) is still fixed at once.
3. **Pick the strongest guard that is worth its cost**, from the top:
   1. It cannot be written: one enum instead of flags that can contradict each other; a type that carries what belongs together (an amount with its currency, a result with what it was loaded for); one function where there were copies.
   2. It does not compile: no catch-all branch over the project's own enums, so a new case forces a decision everywhere; a constructor only the owning module can call.
   3. CI refuses it: warnings as errors where the compiler only warns (an unused result, a must-use value); a lint whose message names the right way.
   4. A test goes through all cases, including ones added later.
   5. A written rule. Only where nothing above works.
4. **State it for future code:** the rule in one sentence, what applies from today, and the one or two old places converted first as the example to copy. No big rewrite.
5. **Prove it before filing:** add the old mistake back on a scratch branch and show that the guard catches it. Name what it does not catch. The issue carries the result.

At most three classes per round, each with the bugs it would have prevented. If the evidence is thin, say so and propose nothing. The owner decides on guards that touch many files or change how others work.

The step comes from one trial on one project (a banking app, 2026-12-31): its first whole-codebase review had returned one long list, fixed one by one until the owner asked whether the bugs could be prevented; sorting 388 merged fixes by cause then found 20 where something the user had entered was lost on copy or merge, 23 that acted on outdated information after a wait, and 17 that treated "unknown" as an answer, turned up two bugs not known before, and proposed one guard per group. The thresholds (three or more; at most three classes) are that trial's guess, to be adjusted when a second project has run the step.
