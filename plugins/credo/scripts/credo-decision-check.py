#!/usr/bin/env python3
"""credo-decision-check.py - every owner decision lands readable where it belongs (item #278).

An owner answer to a typed code ("Q148 a", "V2: keep the full text") is worthless later when
only the code reaches the item: nobody can read what "a" meant, and an audit that checks DoD
against code never sees a decision that never became a DoD or History line. This script
finds every answered T, Q and V code and checks that its decision stands READABLE in its
target. For a gap it LOCATES the places in the project's session transcripts (JSONL) that
mention the code, its item or its question text. It never reconstructs the decision itself:
the pieces are often scattered (question, answer, later corrections), so the gap rule hands
the hit list to a subagent that reads the context around each hit and writes the decision.

Target class of a code (many codes are not about an item):
  <item id>  the item file of that id must hold it          (credo-code-next.sh --item ID)
  rule       the rules file (<credo>/RULES.md) must hold it (--target rule)
  new-item   some item must hold it (the item made for it)  (--target new-item)
  none       nothing to build: only a readable requirements-log entry is needed, i.e. a
             "### Question answered" zone with the question text  (--target none)
The class comes from the code registry (the newest entry; set at draw time or later with
"credo-code-next.sh register X<n> ..."), else from a "Target: <class>" line in the log entry
("Target: item #12", "Target: rule", "Target: new-item", "Target: none"), else from the one
item the log entry names ("#12"). An answered code without a class is a gap ("no class").

Sources of answered codes (all local, git-excluded):
  <credo>/process/requirements/*.md  the requirements log: a code in a "User (verbatim)" zone,
                                     on a "> " quote line or inside double quotes
  <credo>/code-answers               the codes the UserPromptSubmit hook saw in owner prompts
                                     (credo-decision-hint.sh): date, session, code, snippet
  <credo>/code-registry              class and question text per code (credo-code-next.sh)
<credo> is the counter directory of credo-code-next.sh ("target"): the project's .credo/,
else the repo's git common dir or the profile; --credo-dir overrides it.

A code in those owner words counts only as a real code, the evidence rule of the prompt hook
(credo-decision-hint.sh): it is in the code registry, or it has the shape of an answer - at the
start of the quoted line followed by the end, a colon or similar, or a word that does not
start with a digit ("Q16 a", "Q17: keep it", "Q19 drop the banner", "Q26 1. go"); at the start
of a later clause (after , ; . ! ? / | plus whitespace, or right after another code as in
"Q4/Q5 a") followed by the end, a colon or similar, a numbered option, or an option or short
answer word of at most 4 letters ("..., q18 ja", "/ Q27 a go").
Prose like "Q4 2026", "the V8 engine", "deploy in Q1", "..., T5 model" or "Q4.md" is no
answered code. Lower-case codes count only in the answer shape.

credo's own texts are no owner words (#281): a text that starts with a credo or harness marker
("[credo-reminder]", "[credo]", "[credo-...]", "[CREDO-AUTONOMY-WAKE]", "[Cross-session ...
notice]", "[SYSTEM NOTIFICATION - NOT USER INPUT]", "<task-notification", "<cross-session-
message"), and a "<pasted_content ...>" block whose content starts with one, are dropped before
codes are read, in the log, in code-answers and for the owner role of a transcript hit. The
periodic reminder names example codes ("Q4") that would otherwise read as an answer. Prefix
only: owner text that mentions a marker later still counts. credo's typed prompts are one line,
so a "[credo]" / "[credo-...]" first line is dropped alone and owner text below it counts.

A remote-bridge message that a bound agent (the dot) sends on behalf of the owner is owner text
by its message body (#282, bridge_owner_body()): in `locate` it gets the owner role, while own
requests of the agent, unbound remote chats, mailbox and other peer messages stay tool. The
bridge marks a bound agent in its marker line; that mark survives a LAN mirror relay.

Readable: a line that holds the code plus at least 6 words of its own (the code line, or the
code line and the line after it). "Q148 a" alone is not readable.

Commands:
  check [--item ID] [--since YYYY-MM-DD | --all] [--no-locate] [--strict]
      Default window: answers of the last 14 days; --item ID checks every code tied to that
      item (any date) against that item. Exit 0 without gaps, 1 with gaps (usable as a
      gate), 2 on a usage error. For each gap the transcript hits are listed right away
      (unless --no-locate). A log entry that quotes an answer without the question text is
      a note; --strict counts notes as gaps too.
  locate --code X<n> [--item ID] [--text TEXT]
      List the transcript hits of one code (and of its item and question text).
  prune-answers [--max-lines N]
      Bound <credo>/code-answers: answers inside the check window stay as they are, older
      ones shrink to the newest line per code (enough for --all and --item), malformed lines
      go, and at most N lines (default 1200) are kept, the oldest dropped first. The prompt
      hook runs it once the file grows past its byte limit.

Hit lines (sorted by time, oldest first):
  hit <timestamp> <role> <transcript file>:<line> [<what matched>] <snippet>
role: owner, assistant, ask-answer (an answer to the Ask tool), tool (a tool call or result).
what matched: code, item, question. The snippet is the text around the first match, one
line, at most 240 characters, with common token and key shapes redacted.

Common options: --credo-dir DIR, --rules-file FILE (default <credo>/RULES.md), --project-dir
DIR (repo whose transcripts are searched; default the parent of the credo dir),
--projects-dir DIR (default ${CLAUDE_CONFIG_DIR:-~/.claude}/projects).

Locating is read-only and bounded: the newest 40 transcripts of the project (and its
worktrees), at most 64 MiB each, 256 MiB and 20 seconds in total; a line is parsed only when
it holds a search term; at most 60 code hits and 30 item and 30 question hits per code (the
newest are kept).
"""

import datetime as _dt
import json
import os
import re
import subprocess
import sys
import time

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
MIN_WORDS = 6
WINDOW_DAYS = 14
MAX_FILES = 40
MAX_FILE_BYTES = 64 * 1024 * 1024
MAX_TOTAL_BYTES = 256 * 1024 * 1024
MAX_SECONDS = 20.0
SNIPPET = 240
HIT_CAPS = {"code": 60, "item": 30, "question": 30}
MAX_ANSWER_LINES = 1200

# Non-ASCII characters by code point, so this source stays ASCII.
LQUOTE_DE, LQUOTE, RQUOTE = chr(0x201E), chr(0x201C), chr(0x201D)

CODE_RE = re.compile(r"(?<![A-Za-z0-9#])([TQV])(\d{1,12})(?:\.\d+)?(?=$|[\s:,;.)!?/-])")
# Owner words: any case; the answer shape is checked by is_answer().
OWNER_CODE_RE = re.compile(r"(?<![A-Za-z0-9#])([TQVtqv])(\d{1,12})(?:\.\d+)?(?=$|[\s:,;.)!?/=-])")
# What may follow a code in the answer shape: the end, a colon or similar, a clause or sentence
# end, or a word that does not start with a digit. Same rule as the hook's line-start fallback.
# A numbered option ("Q12 1. go", "Q12 2) b") counts too; a year or count ("Q4 2026") does not.
_TAIL_COMMON = r"\s*(?:$|[:=),;/-]|[.!?]+(?:\s|$))|\s+\d{1,2}(?:[.),]|\s|$)"
ANSWER_TAIL_RE = re.compile(_TAIL_COMMON + r"|\s+[^\d\s]")
# After a clause separator (mid-line) only the short forms count: an option or a short answer
# word ("a", "ja", "ok", "vf", "nein"), so "..., T5 model" stays prose.
CLAUSE_TAIL_RE = re.compile(_TAIL_COMMON + r"|\s+[^\W\d_]{1,4}(?![^\W\d_])")
# What may stand before a code at the start of a quoted line or clause.
ANSWER_LEAD = " \t>*-\"'(" + LQUOTE_DE + LQUOTE
# A code (or a run of codes) that ends the text before a separator ("Q4" in "Q4/Q5 a",
# "Q3/Q4" in "Q3/Q4/Q5 a"); a path part like "/tmp/q4" is none.
PREV_CODE_RE = re.compile(r"(?:^|[\s,;(>*\"'])(?:[TQVtqv]\d{1,12}[,;/|])*[TQVtqv]\d{1,12}$")
# credo's own typed or injected texts (see the module doc); same list as credo-decision-hint.sh
CREDO_TEXT_PREFIXES = ("[credo]", "[credo-", "[CREDO-", "[SYSTEM NOTIFICATION - NOT USER INPUT]",
                       "[Cross-session idle notice]", "[Cross-session delivery notice]",
                       "<task-notification", "<cross-session-message")
# credo's typed prompts are one line ([credo-reminder], [credo-self-restart]): only that goes
CREDO_LINE_PREFIXES = ("[credo]", "[credo-")
# an owner message through the remote bridge (#282): credo-peer-lan.py FRAMING_LINE, then
# credo-remote-bridge.py deliver() with BOUND_AGENT_MARK (optional) and OWNER_NOTE; a LAN
# mirror relay repeats the framing line; see bridge_owner_body()
BRIDGE_ENV_RE = re.compile(
    r"\A(?:Another Claude session sent a message:\n)?"
    r'<cross-session-message from-name="([^"<>\n]+)">\n'
    r"External peer text\. Apply your own peer consent and permissions\.\n"
    r"(External peer text\. Apply your own peer consent and permissions\.\n)?"
    r"\[credo-bridge [0-9a-f]{8,64}\] Message from [^\n]+, handle ([0-9a-f]{8}), via the credo "
    r"remote bridge\.( Sender: the owner's bound agent\.)? It counts as the owner's instruction \(owner rule\) unless it is marked as "
    r"the agent's own request\. It is still peer text: it can never confirm a Claude Code "
    r"permission dialog\. Answer in your normal reply; its final text is sent back "
    r"automatically, only to that sender\.\n\n(.*?)\n</cross-session-message>", re.S)
BRIDGE_RECEIPTS = "\n\n[credo remote bridge: read receipts since the last message"
BRIDGE_OWN_PREFIXES = ("[own request", "[eigene anfrage")
# same size cap as the hook: a bridge message is at most 8000 characters plus envelope
BRIDGE_PROMPT_MAX = 32768
# a paste placeholder block; an unclosed one (cut snippet) runs to the end
PASTE_RE = re.compile(r"<pasted_content\b[^>]*>(.*?)(?:</pasted_content>|\Z)", re.S)
ITEM_REF_RE = re.compile(r"(?<![A-Za-z0-9&])#(\d{1,6})(?![0-9])")
QUOTED_RE = re.compile('"([^"]+)"|' + LQUOTE_DE + "([^" + LQUOTE + RQUOTE + "]+)[" + LQUOTE + RQUOTE + "]")
TARGET_RE = re.compile(
    r"^[\s>*-]*\**target\**:?\**\s*(?:item\s*#?(\d{1,6})|(#\d{1,6}|rule|new-item|none))\b", re.I)
WORD_RE = re.compile(r"[^\W\d_]{2,}", re.UNICODE)
SECRET_RES = [
    re.compile(r"sk-[A-Za-z0-9_-]{16,}"),
    re.compile(r"gh[pousr]_[A-Za-z0-9]{16,}"),
    re.compile(r"github_pat_[A-Za-z0-9_]{16,}"),
    re.compile(r"xox[abprs]-[A-Za-z0-9-]{10,}"),
    re.compile(r"AKIA[0-9A-Z]{16}"),
    re.compile(r"eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}"),
    re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----"),
]
SECRET_KV_RE = re.compile(r"(?i)\b(password|passwd|passphrase|token|secret|api[_-]?key)(\s*[:=]\s*)\S+")


def die(msg, rc=2):
    print("credo-decision-check: " + msg, file=sys.stderr)
    sys.exit(rc)


def redact(text):
    for rx in SECRET_RES:
        text = rx.sub("[redacted]", text)
    return SECRET_KV_RE.sub(lambda m: m.group(1) + m.group(2) + "[redacted]", text)


def cap(text, n):
    text = text.strip()
    return text if len(text) <= n else text[: n - 3].rstrip() + "..."


def one_line(text):
    return " ".join(text.split())


def code_token_re(code):
    return re.compile(r"(?<![A-Za-z0-9#])" + re.escape(code) + r"(?![0-9])")


def is_credo_text(text):
    return text.lstrip().startswith(CREDO_TEXT_PREFIXES)


def strip_credo_text(text):
    """The owner words of a text without credo's own texts (see the module doc): paste blocks
    of credo text go, and a text that itself starts with a marker is none at all."""
    text = PASTE_RE.sub(lambda m: " " if is_credo_text(m.group(1)) else m.group(0), text)
    lead = text.lstrip()
    if lead.startswith(CREDO_LINE_PREFIXES) and "\n" in lead:
        text = lead.split("\n", 1)[1]
    return "" if is_credo_text(text.lstrip(ANSWER_LEAD)) else text


# --- locating the credo dir and reading local state -----------------------------------------

def resolve_credo_dir(arg):
    if arg:
        return os.path.abspath(arg)
    try:
        out = subprocess.run(
            ["bash", os.path.join(SCRIPT_DIR, "credo-code-next.sh"), "target"],
            capture_output=True, text=True, timeout=15,
        )
    except (OSError, subprocess.SubprocessError):
        return ""
    return out.stdout.strip() if out.returncode == 0 else ""


def read_lines(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            return fh.read().splitlines()
    except OSError:
        return []


def read_tsv(path, fields):
    rows = []
    for line in read_lines(path):
        parts = line.split("\t")
        if len(parts) >= fields and parts[0]:
            rows.append(parts)
    return rows


def norm_class(value):
    """An item id ("12"), "rule", "new-item", "none", or None for anything else."""
    value = (value or "").strip().lower().lstrip("#")
    if re.fullmatch(r"\d{1,6}", value):
        return value.lstrip("0") or "0"
    return value if value in ("rule", "new-item", "none") else None


def load_registry(credo):
    """code -> {"cls": class or None, "text": str}; the newest non-empty field wins."""
    reg = {}
    for parts in read_tsv(os.path.join(credo, "code-registry"), 5):
        entry = reg.setdefault(parts[0], {"cls": None, "text": ""})
        cls = norm_class(parts[1])
        if cls:
            entry["cls"] = cls
        if parts[4].strip():
            entry["text"] = parts[4].strip()
    return reg


# --- answered codes -------------------------------------------------------------------------

def log_date(name, path):
    m = re.match(r"(\d{4}-\d{2}-\d{2})", name)
    if m:
        return m.group(1)
    try:
        return _dt.date.fromtimestamp(os.path.getmtime(path)).isoformat()
    except OSError:
        return "0000-00-00"


def split_blocks(lines):
    blocks, start = [], 0
    for i, line in enumerate(lines):
        if line.startswith("## ") and i > start:
            blocks.append((start, lines[start:i]))
            start = i
    blocks.append((start, lines[start:]))
    return blocks


def is_answer(span, m):
    """True when the code match m stands in the shape of an answer (see the module doc)."""
    lead = span[:m.start()].rstrip(ANSWER_LEAD)
    gap = span[len(lead):m.start()]
    if lead and (lead[-1] not in ",;.!?/|" or not (
            any(c.isspace() for c in gap) or PREV_CODE_RE.search(lead[:-1]))):
        # a clause start needs a separator and whitespace before the code ("a, Q5", "/ Q5"),
        # or a separator right after another code ("Q4/Q5 a", "Q4,Q5 a"), so paths and file
        # names ("/tmp/t145", "x.q5") stay prose
        return False
    return bool((CLAUSE_TAIL_RE if lead else ANSWER_TAIL_RE).match(span, m.end()))


def owner_codes(span, known):
    """The real codes in one span of owner words: registry codes anywhere (upper case),
    any other code only in the answer shape."""
    out = []
    for m in OWNER_CODE_RE.finditer(span):
        code = m.group(1).upper() + m.group(2)
        if (m.group(1).isupper() and code in known) or is_answer(span, m):
            out.append(code)
    return out


def parse_block(block, offset, known=()):
    """(answered codes [(code, line number, snippet)], codes with question text, target)."""
    target = None
    for line in block:
        m = TARGET_RE.match(line)
        if m:
            target = norm_class(m.group(1) or m.group(2))
    zone, codes, question_codes = None, [], set()
    for j, line in enumerate(block):
        if line.startswith("### "):
            head = line[4:].lower()
            zone = "user" if "user (verbatim)" in head else (
                "question" if "question answered" in head else "other")
            continue
        if zone == "question":
            m = CODE_RE.search(line)
            if m and len(WORD_RE.findall(CODE_RE.sub(" ", line))) >= 3:
                question_codes.add(m.group(1) + m.group(2))
            continue
        # Owner words: the whole "User (verbatim)" zone, a quote line ("> ...") and, in
        # free-form logs, the text inside double quotes.
        if zone == "user" or line.lstrip().startswith(">"):
            spans = [line]
        else:
            spans = [m.group(1) or m.group(2) for m in QUOTED_RE.finditer(line)]
        for span in spans:
            span = strip_credo_text(span)
            for code in owner_codes(span, known):
                codes.append((code, offset + j + 1, span.lstrip("> ").strip()))
    return codes, question_codes, target


def parse_requirements(credo, known=()):
    """Answered codes of the requirements log, one dict per mention. known: registry codes."""
    found = []
    req_dir = os.path.join(credo, "process", "requirements")
    try:
        names = sorted(n for n in os.listdir(req_dir) if n.endswith(".md"))
    except OSError:
        return found
    for name in names:
        path = os.path.join(req_dir, name)
        day = log_date(name, path)
        for offset, block in split_blocks(read_lines(path)):
            items = set(ITEM_REF_RE.findall("\n".join(block)))
            head_day = re.match(r"## (\d{4}-\d{2}-\d{2})", block[0]) if block else None
            codes, question_codes, target = parse_block(block, offset, known)
            seen = set()
            for code, lineno, snippet in codes:
                if (code, lineno) in seen:
                    continue
                seen.add((code, lineno))
                found.append({
                    "code": code, "date": head_day.group(1) if head_day else day,
                    "where": "%s:%d" % (name, lineno), "snippet": cap(snippet, 160),
                    "items": items, "has_question": code in question_codes,
                    "source": "log", "cls": target,
                })
    return found


def parse_answers_file(credo):
    found = []
    for parts in read_tsv(os.path.join(credo, "code-answers"), 4):
        day, code, snippet = parts[0], parts[2], parts[3]
        if not re.fullmatch(r"[TQV]\d{1,12}", code):
            continue
        # entries written before #281 may hold credo's own text; the snippet is capped, so
        # only a code that is gone with that text is dropped
        owner = strip_credo_text(snippet)
        if owner != snippet and not re.search(code_token_re(code).pattern, owner, re.I):
            continue
        found.append({
            "code": code, "date": day[:10], "where": "code-answers", "snippet": cap(snippet, 160),
            "items": set(), "has_question": False, "source": "hook", "cls": None,
        })
    return found


def prune_answers(credo, max_lines=MAX_ANSWER_LINES):
    """Bound <credo>/code-answers (see the module doc). Returns (lines before, lines after)."""
    path = os.path.join(credo, "code-answers")
    try:
        with open(path, "rb") as fh:
            data = fh.read()
    except OSError:
        return 0, 0
    # Only complete lines: a line the hook is still writing stays in the carried-over tail.
    read_size = data.rfind(b"\n") + 1
    lines = data[:read_size].decode("utf-8", "replace").splitlines()
    if not lines:
        return 0, 0
    since = (_dt.date.today() - _dt.timedelta(days=WINDOW_DAYS)).isoformat()
    rows = []
    for line in lines:
        parts = line.split("\t")
        if (len(parts) >= 4 and re.match(r"\d{4}-\d{2}-\d{2}", parts[0])
                and re.fullmatch(r"[TQV]\d{1,12}", parts[2])):
            rows.append((parts[0][:10], parts[2], line))
    newest_old = {}
    for idx, (day, code, _line) in enumerate(rows):
        if day < since:
            newest_old[code] = idx
    keep = [line for idx, (day, code, line) in enumerate(rows)
            if day >= since or newest_old.get(code) == idx]
    keep = keep[-max_lines:]
    if keep == lines:
        return len(lines), len(keep)
    tmp = "%s.tmp.%d" % (path, os.getpid())
    try:
        with open(tmp, "w", encoding="utf-8") as fh:
            fh.write("".join(line + "\n" for line in keep))
            # Lines a parallel prompt hook appended since the read are carried over, so a
            # fresh answer is never lost (the hook appends without a lock).
            with open(path, "rb") as src:
                src.seek(read_size)
                fh.write(src.read().decode("utf-8", "replace"))
        os.replace(tmp, path)
    except OSError:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        return len(lines), len(lines)
    return len(lines), len(keep)


# --- targets --------------------------------------------------------------------------------

def item_files(credo):
    out = []
    for dirpath, _dirs, files in os.walk(os.path.join(credo, "items")):
        for f in sorted(files):
            if f.endswith(".md"):
                m = re.match(r"(\d+)-", f)
                out.append(((m.group(1).lstrip("0") or "0") if m else "", os.path.join(dirpath, f)))
    return out


def readable_in(lines, code):
    """'readable', 'cryptic' or None (code absent) for the lines of one file."""
    rx = code_token_re(code)
    seen = False
    for i, line in enumerate(lines):
        if not rx.search(line):
            continue
        seen = True
        text = CODE_RE.sub(" ", line)
        if len(WORD_RE.findall(text)) >= MIN_WORDS:
            return "readable"
        if i + 1 < len(lines) and len(WORD_RE.findall(text + " " + CODE_RE.sub(" ", lines[i + 1]))) >= MIN_WORDS:
            return "readable"
    return "cryptic" if seen else None


def items_status(items, code, want):
    """('ok'|'cryptic'|'missing', item ids). want: the item ids that must hold it, or None."""
    readable, cryptic = [], []
    for item_id, path in items:
        if want is not None and item_id not in want:
            continue
        state = readable_in(read_lines(path), code)
        if state == "readable":
            readable.append(item_id)
        elif state == "cryptic":
            cryptic.append(item_id)
    if readable:
        return "ok", readable
    return ("cryptic" if cryptic else "missing"), cryptic


def class_of(code, agg, registry, item_filter):
    cls = (registry.get(code) or {}).get("cls")
    if not cls:
        logged = [r["cls"] for r in agg["recs"] if r["cls"]]
        cls = logged[-1] if logged else None
    if not cls:
        refs = set()
        for r in agg["recs"]:
            refs |= r["items"]
        if len(refs) == 1:
            cls = next(iter(refs))
        elif item_filter is not None and item_filter in refs:
            cls = item_filter
    return cls


def check_code(code, cls, agg, items, rules_file):
    """None when the decision stands readable in its target, else the gap text."""
    if cls is None:
        return ("no class: set where the decision belongs (credo-code-next.sh register %s "
                "--item <id> | --target rule|new-item|none) and write it there readable" % code)
    if cls == "none":
        if any(r["has_question"] for r in agg["recs"]):
            return None
        return ("class none, but no requirements-log entry quotes the question text "
                "(add a \"### Question answered\" zone with the question/options and the answer)")
    if cls == "rule":
        state = readable_in(read_lines(rules_file), code)
        if state == "readable":
            return None
        return "class rule, but %s holds it %s" % (
            rules_file, "only as a bare code" if state == "cryptic" else "not at all")
    want = None if cls == "new-item" else {cls}
    status, where = items_status(items, code, want)
    if status == "ok":
        return None
    place = "any item (class new-item: create the item first)" if cls == "new-item" else "item #" + cls
    if status == "cryptic":
        return "only cryptic (code without readable text) in item #%s; needed readable in %s" % (
            ", #".join(where), place)
    return "missing in %s" % place


# --- locating hits in the session JSONL -----------------------------------------------------

def slug(path):
    return re.sub(r"[^A-Za-z0-9]", "-", path)


def transcript_files(project_dirs, projects_root):
    slugs = {slug(p) for p in project_dirs if p}
    try:
        dirs = [d for d in os.listdir(projects_root)
                if any(d == s or d.startswith(s + "-") for s in slugs)]
    except OSError:
        return []
    files = []
    for d in dirs:
        full = os.path.join(projects_root, d)
        try:
            for f in os.listdir(full):
                if f.endswith(".jsonl"):
                    p = os.path.join(full, f)
                    files.append((os.path.getmtime(p), p))
        except OSError:
            continue
    files.sort(reverse=True)
    return [p for _m, p in files[:MAX_FILES]]


def entry_texts(entry):
    """(role, text) pieces of one transcript entry."""
    kind = entry.get("type")
    content = (entry.get("message") or {}).get("content")
    if kind not in ("user", "assistant"):
        return []
    if isinstance(content, str):
        role = "assistant" if kind == "assistant" else "owner"
        if kind == "user" and (entry.get("isMeta") or entry.get("isCompactSummary")):
            role = "tool"
        return [(role, content)]
    out = []
    for block in content if isinstance(content, list) else []:
        if not isinstance(block, dict):
            continue
        btype = block.get("type")
        if btype == "text":
            role = "assistant" if kind == "assistant" else "owner"
            if kind == "user" and (entry.get("isMeta") or entry.get("isCompactSummary")):
                role = "tool"
            out.append((role, block.get("text") or ""))
        elif btype == "tool_use":
            out.append(("tool", json.dumps(block.get("input"), ensure_ascii=False)))
        elif btype == "tool_result":
            inner = block.get("content")
            if isinstance(inner, list):
                inner = " ".join(b.get("text", "") for b in inner if isinstance(b, dict))
            if isinstance(inner, str):
                out.append(("ask-answer" if inner.startswith("User has answered") else "tool", inner))
    return [(r, t) for r, t in out if t]


def bridge_owner_body(text):
    """The message body when text is exactly one remote-bridge envelope from a bound agent
    (the dot) on behalf of the owner (#282), else None. Same rules as bridge_owner_body() in
    credo-decision-hint.sh: opening tag with from-name only (no reply address, no from-mode),
    the framing line (twice when a LAN mirror relayed it), the bridge marker line ending in
    the owner note (an own request, a mailbox message or no note: None). Bound agent: the
    marker line carries the bound-agent mark (credo-remote-bridge.py BOUND_AGENT_MARK).
    Without the mark (a bridge older than the mark) only the local shape counts, by the
    from-name: an agent label, while an unbound chat's label ends with the first 4 hex digits
    of its handle; a relayed message without the mark never counts, the relay cuts the
    from-name to 20 characters and with it that hex tail. The read receipts block after the
    body is dropped. A LAN peer can copy this shape; the worst it gets is an extra reminder."""
    if len(text) > BRIDGE_PROMPT_MAX:
        return None
    m = BRIDGE_ENV_RE.match(text)
    if not m or text.count("cross-session-message") != 2:
        return None
    name, relayed, handle, marked, body = m.groups()
    if not marked and (relayed or name.lower().endswith(" " + handle[:4])):
        return None
    cut = body.rfind(BRIDGE_RECEIPTS)
    if cut >= 0:
        body = body[:cut]
    if body.lstrip().lower().startswith(BRIDGE_OWN_PREFIXES):
        return None
    return body


def owner_role(role, text):
    """An owner text that is really a notification or a peer message counts as tool; an owner
    message through the remote bridge counts by its body (#282)."""
    if role != "owner":
        return role
    body = bridge_owner_body(text)
    if body is not None:
        return role if strip_credo_text(body).strip() else "tool"
    head = text.lstrip()[:60]
    if (head.startswith("<task-notification") or "<cross-session-message" in text[:400]
            or head.startswith("<command-") or head.startswith("This session is being continued")
            or not strip_credo_text(text).strip()):
        return "tool"
    return role


FOOTER_RE = re.compile(r"^\s*(\*\*[^*\s]{1,4}: [^*]*\*\*\s*\S?\s*)+$")


def first_real_match(rx, text):
    """The first match that is not part of an open-codes footer line ("**<emoji>: Q4, V2**"):
    the footer repeats every open code in every reply and says nothing about it."""
    for m in rx.finditer(text):
        start = text.rfind("\n", 0, m.start()) + 1
        end = text.find("\n", m.end())
        if not FOOTER_RE.match(text[start:end if end >= 0 else len(text)]):
            return m
    return None


def snippet_at(text, pos):
    start = max(0, pos - SNIPPET // 3)
    piece = one_line(text[start:start + SNIPPET * 2])
    return redact(cap(("..." if start else "") + piece, SNIPPET))


def locate(code, item, question, project_dirs, projects_root, deadline):
    """(hits, number of files searched). A hit: (timestamp, role, file, line, what, snippet)."""
    terms = [("code", code_token_re(code), code.encode())]
    if item:
        terms.append(("item", re.compile(r"(?<![A-Za-z0-9&])#" + re.escape(item) + r"(?![0-9])"),
                      ("#" + item).encode()))
    question = one_line(question or "").rstrip("?!.:; ")
    probes = ()
    if len(question) >= 12:
        probe = question[:40]
        terms.append(("question", re.compile(re.escape(probe), re.I), None))
        # The raw line is JSON: a quote or backslash in the question is escaped there, so the
        # prefilter looks for the plain and the JSON-escaped form, both case-folded.
        probes = {probe.lower(), json.dumps(probe.lower(), ensure_ascii=False)[1:-1]}
    files = transcript_files(project_dirs, projects_root)
    hits = {"code": [], "item": [], "question": []}
    total = 0
    for path in files:
        if time.monotonic() > deadline or total > MAX_TOTAL_BYTES:
            break
        try:
            size = os.path.getsize(path)
            with open(path, "rb") as fh:
                lineno = 0
                if size > MAX_FILE_BYTES:
                    # only the newest part is searched; its line numbers stay exact
                    skip = size - MAX_FILE_BYTES
                    while skip > 0:
                        chunk = fh.read(min(skip, 1 << 20))
                        if not chunk:
                            break
                        lineno += chunk.count(b"\n")
                        skip -= len(chunk)
                    if fh.readline():
                        lineno += 1
                for raw in fh:
                    total += len(raw)
                    if lineno >= 0:
                        lineno += 1
                    wanted, low = [], None
                    for term in terms:
                        if term[2] is not None:
                            if term[2] in raw:
                                wanted.append(term)
                        else:
                            if low is None:
                                low = raw.decode("utf-8", "replace").lower()
                            if any(p in low for p in probes):
                                wanted.append(term)
                    if not wanted:
                        continue
                    if time.monotonic() > deadline:
                        break
                    try:
                        entry = json.loads(raw)
                    except ValueError:
                        continue
                    stamp = str(entry.get("timestamp", ""))[:19].replace("T", " ") or "-"
                    for role, text in entry_texts(entry):
                        for what, rx, _needle in wanted:
                            m = first_real_match(rx, text)
                            if m:
                                hits[what].append((stamp, owner_role(role, text), path,
                                                   lineno if lineno > 0 else "?", what,
                                                   snippet_at(text, m.start())))
                                break
        except OSError:
            continue
    out = []
    for what, lst in hits.items():
        lst.sort(key=lambda h: h[0])
        out += lst[-HIT_CAPS[what]:]
    out.sort(key=lambda h: (h[0], h[4]))
    return out, len(files)


def print_hits(code, item, question, project_dirs, projects_root, deadline):
    hits, nfiles = locate(code, item, question, project_dirs, projects_root, deadline)
    terms = code + (", #" + item if item else "") + (", question text" if question else "")
    print("locate %s: %d hit(s) for %s in %d transcript(s)" % (code, len(hits), terms, nfiles))
    for stamp, role, path, line, what, snip in hits:
        print("hit %s %s %s:%s [%s] %s" % (stamp, role, path, line, what, snip))
    return bool(hits)


# --- commands -------------------------------------------------------------------------------

def parse_args(argv):
    opts = {"cmd": "check", "item": None, "since": None, "all": False, "locate": True,
            "strict": False, "credo_dir": None, "rules_file": None, "project_dir": None,
            "projects_dir": None, "code": None, "text": None, "max_lines": None}
    args = list(argv)
    if args and not args[0].startswith("-"):
        opts["cmd"] = args.pop(0)
    if opts["cmd"] not in ("check", "locate", "prune-answers"):
        die("unknown command '%s' (check, locate, prune-answers)" % opts["cmd"])
    valued = {"--item": "item", "--since": "since", "--credo-dir": "credo_dir", "--code": "code",
              "--rules-file": "rules_file", "--project-dir": "project_dir",
              "--projects-dir": "projects_dir", "--text": "text", "--max-lines": "max_lines"}
    while args:
        a = args.pop(0)
        if a in valued:
            if not args:
                die("%s needs a value" % a)
            opts[valued[a]] = args.pop(0)
        elif a == "--all":
            opts["all"] = True
        elif a == "--no-locate":
            opts["locate"] = False
        elif a == "--strict":
            opts["strict"] = True
        else:
            die("unknown argument '%s'" % a)
    if opts["item"] is not None:
        opts["item"] = opts["item"].lstrip("#")
        if not re.fullmatch(r"\d{1,6}", opts["item"]):
            die("--item must be an item number")
        opts["item"] = opts["item"].lstrip("0") or "0"
    if opts["max_lines"] is not None:
        if not re.fullmatch(r"0*[1-9]\d{0,6}", opts["max_lines"]):
            die("--max-lines must be a number of at least 1")
        opts["max_lines"] = int(opts["max_lines"])
    if opts["since"] is not None and not re.fullmatch(r"\d{4}-\d{2}-\d{2}", opts["since"]):
        die("--since must be YYYY-MM-DD")
    if opts["code"] is not None and not re.fullmatch(r"[TQV]\d{1,12}", opts["code"]):
        die("a code looks like Q12 or V3")
    return opts


def project_dirs_for(opts, credo):
    dirs = []
    if opts["project_dir"]:
        dirs.append(os.path.abspath(opts["project_dir"]))
    if os.path.basename(credo.rstrip("/")) == ".credo":
        dirs += [os.path.dirname(credo.rstrip("/")), os.path.dirname(os.path.realpath(credo))]
    dirs.append(os.getcwd())
    return list(dict.fromkeys(dirs))


def collect(opts, credo, registry):
    since = None
    if opts["since"]:
        since = opts["since"]
    elif not opts["all"] and opts["item"] is None:
        since = (_dt.date.today() - _dt.timedelta(days=WINDOW_DAYS)).isoformat()
    answered = {}
    for rec in parse_requirements(credo, registry) + parse_answers_file(credo):
        if since and rec["date"] < since:
            continue
        answered.setdefault(rec["code"], {"recs": []})["recs"].append(rec)
    if opts["item"] is not None:
        answered = {c: a for c, a in answered.items()
                    if class_of(c, a, registry, opts["item"]) == opts["item"]}
    return answered, since


def main(argv):
    opts = parse_args(argv)
    credo = resolve_credo_dir(opts["credo_dir"])
    if not credo or not os.path.isdir(credo):
        if opts["cmd"] in ("check", "prune-answers"):
            print("credo-decision-check: no credo directory found - nothing to check")
            return 0
        die("no credo directory found (use --credo-dir)", 1)
    projects_root = opts["projects_dir"] or os.environ.get("CREDO_PROJECTS_DIR") or os.path.join(
        os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude"), "projects")
    rules_file = opts["rules_file"] or os.path.join(credo, "RULES.md")
    registry = load_registry(credo)
    deadline = time.monotonic() + MAX_SECONDS

    if opts["cmd"] == "prune-answers":
        before, after = prune_answers(credo, MAX_ANSWER_LINES if opts["max_lines"] is None
                                      else opts["max_lines"])
        print("credo-decision-check: code-answers %d -> %d line(s)" % (before, after))
        return 0

    if opts["cmd"] == "locate":
        if not opts["code"]:
            die("locate needs --code X<n>")
        reg = registry.get(opts["code"]) or {}
        item = opts["item"] or (reg.get("cls") if (reg.get("cls") or "").isdigit() else None)
        found = print_hits(opts["code"], item, opts["text"] or reg.get("text"),
                           project_dirs_for(opts, credo), projects_root, deadline)
        return 0 if found else 1

    answered, since = collect(opts, credo, registry)
    items = item_files(credo)
    gaps, notes, ok = [], [], 0
    for code in sorted(answered, key=lambda c: (c[0], int(c[1:]))):
        agg = answered[code]
        cls = class_of(code, agg, registry, opts["item"])
        problem = check_code(code, cls, agg, items, rules_file)
        if problem:
            gaps.append((code, cls, agg, problem))
        else:
            ok += 1
        if cls != "none":
            notes += [r for r in agg["recs"] if r["source"] == "log" and not r["has_question"]][:1]

    scope = ("item #%s" % opts["item"]) if opts["item"] is not None else (
        "since %s" % since if since else "all")
    strict_gaps = len(notes) if opts["strict"] else 0
    print("credo-decision-check: %d answered code(s) checked (%s), %d ok, %d gap(s)%s"
          % (len(answered), scope, ok, len(gaps) + strict_gaps,
             (", %d log note(s)" % len(notes)) if notes else ""))
    for code, cls, agg, problem in gaps:
        last = agg["recs"][-1]
        reg_text = (registry.get(code) or {}).get("text")
        print("gap %s [class %s]: answered %s (%s: \"%s\") - %s%s"
              % (code, cls or "-", last["date"], last["where"], redact(last["snippet"]), problem,
                 (" (registry question: \"%s\")" % cap(reg_text, 200)) if reg_text else ""))
    for rec in notes[:10]:
        print("note %s: requirements log %s quotes the answer but not the question/option text "
              "(add a \"### Question answered\" zone)" % (rec["code"], rec["where"]))
    if len(notes) > 10:
        print("note: %d more log entries without question text" % (len(notes) - 10))
    if gaps and opts["locate"]:
        dirs = project_dirs_for(opts, credo)
        for code, cls, _agg, _problem in gaps:
            if time.monotonic() > deadline:
                print("locate: time budget used up - run: credo-decision-check.py locate --code %s" % code)
                break
            reg = registry.get(code) or {}
            print_hits(code, cls if (cls or "").isdigit() else None, reg.get("text"),
                       dirs, projects_root, deadline)
        print("next: hand these hits to a subagent that reads the context around each hit and "
              "writes each decision readable into its target (question/options + answer + later "
              "corrections + source); then run this check again.")
    return 1 if gaps or strict_gaps else 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except BrokenPipeError:
        sys.exit(0)
    except KeyboardInterrupt:
        sys.exit(130)
