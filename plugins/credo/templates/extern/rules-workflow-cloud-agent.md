## Workflow: cloud agent (credo extern)

This project implements changes through cloud agents that work from issues.

- The local work is preparing an issue so complete that a cloud agent implements it without questions: goal, context, acceptance criteria, test notes and constraints.
- No versioned local development: no commits on project branches and no pushes. Experiments, mocks and scripts live in the item's `draft/build/` folder (items-draft layout) or in a throwaway worktree that is removed afterwards.
- Creating the issue, or handing it to a cloud agent, is a go-live action of the item.
