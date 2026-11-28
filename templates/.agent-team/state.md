# State for the next session

Updated: <date> by <role>, plugin <version>
Shift: 0

## In flight
<!-- one line per piece of work: issue, branch, PR, what is done, what is next -->
- nothing

## Next
<!-- what to pick up first, and why -->

## Review audits
<!-- derived bookkeeping for the fresh audit rounds (review.md) and the structure review (architecture.md); the count since the last audit comes from GitHub -->
Last audited PR: 0
Audits (PR, date, blocking finding yes/no):
-
Standard tier on fresh reviewers since: no
Last structure review (architecture.md): none  <!-- PR number and date -->

## Promised
<!-- one line per promise made in an issue: "#123: check after the next night (engineering)"; the next shift's sweep answers or flags each -->

## Before each builder
<!-- the project's short checklist, run before every builder is launched; the three items below are the generic ones, the project adds its own -->
- free disk against the profile's floor
- the test simulators' caches, each simulator shut down first (under its `sim:<name>` lock)
- no lock of a previous shift's builder on the resource the builder needs (`agentlock status`)

## Things a fresh session would not know
<!-- a build that needs a workaround, a lock someone holds, a device that is away -->
