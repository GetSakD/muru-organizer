---
name: build-app
description: Runs the app team (planner, builder, tester, reviewer) on a feature, change or bug in this app and ends with a pull request. Use when the person asks for the team, or asks to build or fix something in the app with it.
argument-hint: what to build or fix
---

# Build with the team

The job: $ARGUMENTS

If no job is given, use the one in the conversation. If there is none, ask for it.

You lead the team. Each agent starts without this conversation, so give it the person's exact words, what it needs from the others, and the folder of the repository. Pass on findings, not whole files.

## Pick the smallest team that fits

- **Small** (wording, one clear fix, one file): builder, then tester.
- **Normal** (a feature, or a bug with an unknown cause): planner, builder, then tester and reviewer.
- **Stress test** or "pure testing": only the tester, on the whole app. Change nothing, and report what it found.
- **Anything that moves, deletes or overwrites files, or handles keys or personal data**: always include the reviewer, even if it is small.

Every agent costs usage. Run one of each, don't plan what is already clear, and don't repeat an agent's work yourself.

## Steps

1. Work on a branch, never on `main`. Leave changes that were already there alone.
2. Planner. If it has a question that changes the product, or is on the "Ask first" list in `.claude/app-style.md`, ask the person once, with its options and pick. Never ask about technical choices. If it split a big idea into parts, build the first one and say what comes next.
3. Builder, with the plan.
4. Tester and reviewer, at the same time.
5. If either found a real problem, send all of them to the builder in one message, then have the tester check those again. Do this once. If problems remain, stop and say what they are.
6. Commit and open a pull request. Don't merge it, and don't raise the version or publish unless the person asked for a release.

## Report

Keep it short. Start with the result and its link, then what was tested, and what was not tested. Show problems as a numbered list. Never say that something works if nobody ran it.
