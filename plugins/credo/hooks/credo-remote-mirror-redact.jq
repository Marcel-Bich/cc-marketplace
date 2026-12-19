# credo-remote-mirror-redact.jq - masks secret-looking text in a mirror event (credo item #146).
#
# Input: one {key, window, event} line from credo-remote-mirror.sh. Output: the event
# alone, with every string value masked (summaries, questions, headings, blocker texts,
# replies, identifiers). Run as: jq -c -f credo-remote-mirror-redact.jq
#
# Fail-closed: a jq error prints nothing, and the hook then sends nothing.
#
# Rules, applied in this order:
#   1. PEM private key bodies. The lines between a "-----BEGIN ... PRIVATE KEY-----" line and
#      its END line become "***"; the BEGIN and END lines stay. Without an END line the body
#      is masked to the end of the text.
#   2. auth headers and cookies: Authorization / X-API-Key / Cookie ... value
#   3. Bearer tokens: "Bearer <token>"
#   4. NAME=value, NAME = value or "password: value" where NAME holds token, secret, password,
#      passwd, pwd, api key, credential, private key
#   5. --password / --passwd / --pass / --token / --secret / --api-key with a space value
#   6. -p password of a database or ssh client (mysql, psql, sshpass, mongo, redis-cli ...)
#   7. user:password@host in URLs
#   8. provider token prefixes (ghp_, github_pat_, xox*-, sk-)
#   9. runs of 32 or more letters, digits and + _ = - that hold both a letter and a digit
#      (hex hashes, base64 secrets; plain words, paths and short hashes are left alone)
# Masked parts become "***"; the surrounding text stays readable.
#
# Known names (optional): a caller that knows the exact peer names in play (the remote bridge:
# its registered remote conversations and exposed sessions) passes them as
# --argjson known '["`ChatGPT`--`chat`--`Desk`+3f2a", ...]'. Exactly those strings, with or
# without backticks, are kept where they stand alone (not glued to a longer run), also when
# rule 9 would mask them: an exact registered name cannot leak an unknown secret, and the
# bridge refuses display names that rules 1-8 would mask. An entry not shaped like a peer
# name (12+ characters with "--" and "+") is never kept; nothing else is exempt. Without
# --argjson (the mirror hook) nothing is exempt.
#
# Known display names (optional): --argjson known_display '["acme-very-long-name-alpha1"]',
# the exact display names of registered remote conversations (the bridge checked each one at
# rename: rules 1-8 would not mask it). Unlike known names they are exempt from rule 9 only:
# they are hidden after rules 1-8 ran, so a display name can never shield a secret from the
# other rules. Only entries of 1-40 characters that rule 9 would mask are used, with the same
# stand-alone boundary check. The bridge passes both lists to its own `post`; the Stop hook
# capture reads them from the bridge's known-names.json cache.
#
# Public key material (#287): an SSH public key is not a secret, so it is exempt from rule 9
# (only from rule 9: it is hidden after rules 1-8 ran, like a display name). The filter finds
# two shapes itself, each matched by its exact structure so that no other text fits them:
#   - "ssh-ed25519 <blob>" where the blob is exactly the 68-character base64 of the OpenSSH
#     wire format (the key type string, then a 32-byte key), as in a public key line or an
#     allowed_signers line; a private key or a token with a fake ssh-ed25519 prefix does not
#     have this shape and stays masked;
#   - "SHA256:<43 characters>", an OpenSSH key fingerprint (the base64 of 32 bytes, unpadded).
# --argjson known_public '["ssh-rsa AAAA...", ...]' adds exact ssh-rsa / ecdsa-sha2-nistp* /
# ssh-ed25519 key lines (type and blob, no comment) that a caller has parsed and checked as
# well-formed public keys (the remote bridge does, credo-remote-bridge.py public_key_strings);
# entries of another shape are ignored.
#
# --argjson skip_runs true leaves rule 9 out (the bridge checks a display name with it: a
# name that rules 1-8 would mask is refused).

# pem runs on a whole string first (see scrub), so a key cut by a block boundary is still masked.
def pem:
  gsub("(?i)(?<b>-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----)[\\s\\S]*?(?:(?<e>-----END [A-Z0-9 ]*PRIVATE KEY-----)|\\z)"; "\(.b)\n***\(if .e == null then "" else "\n" + .e end)");

def run9: "(?=[A-Za-z0-9+_=-]*[0-9])(?=[A-Za-z0-9+_=-]*[A-Za-z])[A-Za-z0-9+_=-]{32,}";

# the known names to keep: strings of 12-200 characters that hold "--" and "+" (the shape of
# a peer name) and no \u0001 (the placeholder marker), each also without backticks; longest
# first, so a name inside a longer one never splits it
def known_names:
  [($ARGS.named.known // []) | if type == "array" then .[] else empty end
   | strings
   | select(length >= 12 and length <= 200 and contains("--") and contains("+")
            and (contains("\u0001") | not))
   | ., (split("`") | join(""))]
  | unique
  | map(select(length >= 12 and contains("--") and contains("+")))
  | sort_by(-length);

# known names are swapped for a placeholder (control characters around an index: no rule
# matches it) before the rules run and put back afterwards. A name is hidden only where it
# stands alone: the characters right before and after it are not run characters of rule 9
# (start and end of the text count as a boundary), so a name inside a longer run never splits
# a secret into short pieces. Plain literal split/join, no regex built from a name.
def runch: test("^[A-Za-z0-9+_=-]$");
def hide1($n; $ph):
  split($n) as $p
  | ($p | length) as $c
  | reduce range(1; $c) as $j ($p[0] // "";   # "" splits to [] in jq 1.6
      (if $p[$j - 1] == "" and $j > 1 then $n[-1:] else $p[$j - 1][-1:] end) as $before
      | (if $p[$j] == "" and $j < $c - 1 then $n[:1] else $p[$j][:1] end) as $after
      | . + (if ($before | runch) or ($after | runch) then $n else $ph end) + $p[$j]);
def hide($k; $o): reduce range(0; $k | length) as $i (.; hide1($k[$i]; "\u0001\($i + $o)\u0001"));
def unhide($k): reduce range(0; $k | length) as $i (.; split("\u0001\($i)\u0001") | join($k[$i]));

# the known display names to keep from rule 9: 1-40 characters (a display name's limit), no
# \u0001, and only those rule 9 would mask (any other needs no exemption); longest first
def display_names:
  [($ARGS.named.known_display // []) | if type == "array" then .[] else empty end
   | strings
   | select(length >= 1 and length <= 40 and (contains("\u0001") | not) and test(run9))]
  | unique
  | sort_by(-length);

# public key material (see the header): the exact ed25519 key and fingerprint shapes found in
# the text, and the caller's checked key lines (known_public)
def pubkeys_in:
  [match("(?<![A-Za-z0-9+/=_-])(?:ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI[A-P][A-Za-z0-9+/]{42}|SHA256:[A-Za-z0-9+/]{42}[AEIMQUYcgkosw048])(?![A-Za-z0-9+/=])"; "g").string];
def known_public:
  [($ARGS.named.known_public // []) | if type == "array" then .[] else empty end
   | strings
   | select(length >= 20 and length <= 3000
            and test("^(?:ssh-rsa|ssh-ed25519|ecdsa-sha2-nistp(?:256|384|521)) AAAA[A-Za-z0-9+/]+={0,2}$"))];

def redact($k; $d):
  ((known_public + pubkeys_in) | unique | sort_by(-length)) as $p
  # a text that already holds the marker could forge a placeholder: drop it first (only when
  # known names or public keys are in play, so the plain filter stays unchanged)
  | (if ($k | length) + ($d | length) + ($p | length) > 0
     then (split("\u0001") | join("")) | hide($k; 0) else . end)
  | pem
  | gsub("(?i)(?<p>authorization|x-api-key|api[-_]?key|cookie)(?<s>\\s*[:=]\\s*(?:bearer\\s+|basic\\s+|token\\s+)?)[^\\s\"']+"; "\(.p)\(.s)***")
  | gsub("(?i)(?<p>\\bbearer\\s+)[A-Za-z0-9._~+/=-]+"; "\(.p)***")
  | gsub("(?i)(?<p>[a-z0-9_.-]*(token|secret|passw(or)?d|passwd|pwd|apikey|api[_-]key|credential|private[_-]?key)[a-z0-9_.-]*\\s*=\\s*)[^\\s\"']+"; "\(.p)***")
  | gsub("(?i)(?<p>\\b(token|secret|passw(or)?d|passwd|api[_-]key)\\s*:\\s*)(?!\\*)[^\\s\"']+"; "\(.p)***")
  | gsub("(?i)(?<p>--?(password|passwd|pass|token|secret|api-?key)\\s+)(?!-)[^\\s\"']+"; "\(.p)***")
  | gsub("(?i)(?<p>\\b(mysql|mariadb|mysqldump|psql|sshpass|mongosh?|redis-cli)\\b[^|;&\\n]*?\\s-p\\s?)(?!-)[^\\s\"']+"; "\(.p)***")
  | gsub("(?<p>://[^/\\s:@]+:)[^/\\s@]+(?=@)"; "\(.p)***")
  | gsub("\\b(?:ghp|gho|ghu|ghs|ghr|github_pat|xox[abprs]|sk)[-_][A-Za-z0-9_-]{12,}"; "***")
  # display names are hidden only now: rules 1-8 have seen them, rule 9 does not
  | (if ($d | length) > 0 then hide($d; $k | length) else . end)
  # public key material likewise (it never shields text from rules 1-8)
  | (if ($p | length) > 0 then hide($p; ($k | length) + ($d | length)) else . end)
  | (if $ARGS.named.skip_runs == true then . else gsub(run9; "***") end)
  | unhide($k + $d + $p);

# a long string (a remote chat reply of up to 1 MiB) is masked in blocks of 200 lines: jq 1.6
# gsub slows down with the number of matches times the string length, so a whole-string pass
# over a long text with many matches would take minutes, and one pass per line costs too many
# calls. Short strings keep the whole-string pass (a key and its value split over two lines
# are masked there, in a long one only inside the same block).
def blocks: split("\n") as $l | [range(0; $l | length; 200) as $i | $l[$i:($i + 200)] | join("\n")];
def scrub($k; $d): walk(if type == "string"
                    then (if length > 20000 then (pem | blocks | map(redact($k; $d)) | join("\n"))
                          else redact($k; $d) end)
                    else . end);

# Identifier fields the sink needs to route an event are never masked (a session id is a
# UUID and would otherwise hit rule 8). They are set by the hook, not by free text. sha256 is
# the hook's digest of the full command of a cut permission summary: 64 hex characters, which
# rule 8 would mask.
def ids: ["type", "session_id", "ts", "tool_use_id", "chat_id", "agent_type", "agent_id", "sha256"];

known_names as $known
| display_names as $disp
| .event // empty
| . as $ev
| ((with_entries(select(.key as $k | ids | index($k) | not)) | scrub($known; $disp))
   + ($ev | with_entries(select(.key as $k | ids | index($k)))))
# a permission summary changed by the masking is flagged, so a sink knows the shown text is
# not the exact command (it binds the exact command by sha256 instead)
| if ($ev.type == "permission" and has("summary") and .summary != $ev.summary)
  then . + {masked: true} else . end
