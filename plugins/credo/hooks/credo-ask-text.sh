#!/usr/bin/env bash
# credo-ask-text.sh - credo plugin: the shared [credo-ask] text (sourced, not a hook).
#
# One definition for the Ask-tool rules that two hooks inject: credo-session-start.sh
# (ASK_TOP, leads every SessionStart context) and session-mode-inject.sh (ASK_RULES, on
# every prompt in the modes that may ask). The text also points at the credo verify skill
# (#292): after a compact the agent often has only this text left, so it names where the
# typed-code, footer and verify rules live and the veto anchors that were copied wrongly
# from the question format. Keep it short: it goes out on every prompt.
#
# Sets CREDO_ASK_TEXT. No absolute path in the text: the session-start context keeps only its
# first ~2 KB visible and the [credo-rules] pointer must still fit there after this text.

CREDO_ASK_TEXT='[credo-ask] Ask tool rules (credo, they win over the question format of any other skill): text that follows a tool call in the same turn reaches the owner only as a one-line summary. So an explanation before an Ask call is the FIRST text of the turn (no tool call before it), then credo-code-next.sh Q (the code goes into the Ask question text as "❓ Qn"), then one separate Bash call whose ENTIRE command is `echo ok`, then the Ask call. If a tool call is needed first, END the turn with the explanation and "### ❓ Qn · <topic>" as text instead, in the block format of the credo verify skill ("---" before it, context inside the block, "**Recommendation:**" on its own line; the owner answers "Qn: ..." in chat); a hook denies an Ask call after other tool calls. End the reply with the open-codes footer (**❓: Qn**).'
CREDO_ASK_TEXT+=' Typed codes (T/Q/V), the open-codes footer and all verify work (visual DoD, test blocks) follow the credo verify skill: if its text is not verbatim in your current context (e.g. after a compact), load it first (Skill credo:verify, or skills/verify/SKILL.md of the credo plugin), never rely on memory.'
CREDO_ASK_TEXT+=' Veto anchors: heading "### ✋✋ Vn · Veto possible: <what was decided or done> ✋✋" (German "Veto möglich"), its own footer part **✋: Vn**; a V code is never a question (never ❓, never in the ❓ footer part).'
