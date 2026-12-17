---
name: stemma-review
description: Review a change to stemma against docs/guidelines.md with the stemma-reviewer agent, without editing anything. Reviews the uncommitted working tree by default, or a branch against master.
argument-hint: "[branch or base ref; empty for the working tree]"
disable-model-invocation: true
context: fork
agent: stemma-reviewer
---

Review this change to stemma.

What to review: $ARGUMENTS

If that is empty, review the uncommitted working tree against `HEAD`.
If it names a branch, review `master...<branch>`. If it names a ref
range, review that. Work out what the change is meant to do from the
commit messages, the branch name and the diff itself, and say in your
verdict what you took it to be.

Follow your instructions and report in your usual format.
