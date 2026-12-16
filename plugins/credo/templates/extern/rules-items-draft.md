## Item drafts (credo extern)

Local work of an item lives outside the item status tree, in `.credo/items-draft/<id>-<slug>/` (create it with credo's `scripts/credo-extern.sh items-draft <repo> <id> <slug>`).

- `local/` holds raw, unfiltered material (notes, logs, findings). It is never shared as it is.
- `draft/` holds the distilled version for go-live (issue text, pull request description, summary). Only this is the base for anything that goes out, after the clean-output check.
- `draft/build/` holds local experiments, mocks, scripts and test data.

The folder stays local (it sits under the excluded `.credo/`) and is never promoted anywhere.
