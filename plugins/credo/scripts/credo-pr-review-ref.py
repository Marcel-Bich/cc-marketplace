#!/usr/bin/env python3
"""credo-pr-review-ref.py - local mirror of the public reference repositories for /credo:pr-review.

pr-review judges workflow PRs against two public sources, default branch, latest state:

    marketplace  https://github.com/Marcel-Bich/marcel-bich-claude-marketplace
                 (all plugins, including credo, dogma, hooks and safety mechanisms)
    dogma        https://github.com/Marcel-Bich/marcel-bich-claude-dogma
                 (the rules and the DOGMA-PERMISSIONS template)

This script keeps a shallow clone of each under the global credo cache, never in a project:

    ${CLAUDE_CONFIG_DIR:-~/.claude}/credo/pr-review-ref/
        marketplace/    shallow clone (detached at the remote default-branch HEAD)
        dogma/          shallow clone
        digest/<marketplace-key>-<dogma-key>.md   the principle digest (written by the agent)
        state.json      the last sync result
        .lock           serializes concurrent runs

Before each run only the default-branch HEAD SHA is queried (`git ls-remote <url> HEAD`); a
fetch happens only when it differs from the local clone (first run: clone). The network is
read-only (public repos, no auth, no prompt): every git call has a timeout,
GIT_TERMINAL_PROMPT=0, an empty askpass, no credential helper and git hooks off. A remote that cannot be reached
falls back offline: an existing clone is used as is (status offline-cached); without one the
marketplace falls back to the installed plugins of the newest versions in the plugin cache
(status offline-installed, the report must say so); the dogma rules repo has no installed
copy (status unavailable).

The digest is PR-independent: the agent builds it per the pr-review skill from the
principle-defining docs only (`sources` lists them) and writes it to the printed digest path.
The path is keyed by both source keys (SHA prefix, or `inst-<hash>` for the installed
fallback), so a changed SHA yields a new path and digest_status=rebuild.

Usage:
    credo-pr-review-ref.py sync [--json] [--timeout SEC] [--offline]
        Check both remotes, clone/fetch as needed, print the result (key=value lines or JSON):
        per source: status (cloned | updated | unchanged | offline-cached | offline-installed |
        unavailable), sha, path, fetched (yes|no); plus offline_fallback_used (yes|no),
        digest (path) and digest_status (fresh | rebuild).
    credo-pr-review-ref.py status [--json]
        The last sync result plus the current digest status; no network.
    credo-pr-review-ref.py sources [--json]
        The principle-defining docs of the resolved sources (input for the digest); no network.

ENV: CREDO_PR_REVIEW_REF_DIR       cache dir (default ${CLAUDE_CONFIG_DIR:-~/.claude}/credo/pr-review-ref)
     CREDO_PR_REVIEW_MARKETPLACE_URL / CREDO_PR_REVIEW_DOGMA_URL   remote overrides (tests)
     CREDO_PR_REVIEW_PLUGIN_CACHE  installed plugin cache for the offline fallback
                                   (default ${CLAUDE_CONFIG_DIR:-~/.claude}/plugins/cache)

Exit codes: 0 = done (also with an offline fallback), 1 = bad arguments, 3 = no source at all
(neither remote, clone nor installed plugins). Writes only inside its own cache dir.
"""
import glob
import hashlib
import json
import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import credo_lock  # noqa: E402

DEFAULT_URLS = {
    "marketplace": "https://github.com/Marcel-Bich/marcel-bich-claude-marketplace",
    "dogma": "https://github.com/Marcel-Bich/marcel-bich-claude-dogma",
}
ORDER = ("marketplace", "dogma")
MARKETPLACE_NAME = "marcel-bich-claude-marketplace"
SHA_RE = re.compile(r"^[0-9a-f]{40}$")


def config_dir():
    return os.environ.get("CLAUDE_CONFIG_DIR") or os.path.join(os.path.expanduser("~"), ".claude")


def ref_dir():
    return os.environ.get("CREDO_PR_REVIEW_REF_DIR") or os.path.join(config_dir(), "credo", "pr-review-ref")


def plugin_cache():
    return os.environ.get("CREDO_PR_REVIEW_PLUGIN_CACHE") or os.path.join(config_dir(), "plugins", "cache")


def url_for(name):
    return os.environ.get("CREDO_PR_REVIEW_%s_URL" % name.upper()) or DEFAULT_URLS[name]


def git_env():
    env = dict(os.environ)
    env.update({"GIT_TERMINAL_PROMPT": "0", "GIT_ASKPASS": "", "SSH_ASKPASS": "",
                "GCM_INTERACTIVE": "never", "LC_ALL": "C"})
    return env


def git(args, cwd=None, timeout=20):
    """Run git without prompts or hooks; return (rc, stdout)."""
    # credential.helper= resets every configured helper, so no stored token is ever sent
    # (the sources are public; an auth challenge must fail, not be answered).
    cmd = ["git", "-c", "core.hooksPath=/dev/null", "-c", "credential.helper=",
           "-c", "credential.interactive=never", "-c", "advice.detachedHead=false"] + args
    try:
        p = subprocess.run(cmd, cwd=cwd, env=git_env(), stdin=subprocess.DEVNULL,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout)
    except (subprocess.TimeoutExpired, OSError):
        return 124, ""
    return p.returncode, p.stdout.decode("utf-8", "replace")


def remote_head(url, timeout):
    rc, out = git(["ls-remote", url, "HEAD"], timeout=timeout)
    if rc != 0:
        return None
    for line in out.splitlines():
        parts = line.split()
        if len(parts) == 2 and parts[1] == "HEAD" and SHA_RE.match(parts[0]):
            return parts[0]
    return None


def local_head(path):
    if not os.path.isdir(os.path.join(path, ".git")):
        return None
    rc, out = git(["rev-parse", "HEAD"], cwd=path, timeout=10)
    sha = out.strip()
    return sha if rc == 0 and SHA_RE.match(sha) else None


def newest_version_dir(base):
    """Newest version subdir of base, version-sorted like `sort -V`."""
    def key(p):
        return [int(t) if t.isdigit() else t for t in re.split(r"(\d+)", os.path.basename(p.rstrip("/")))]
    dirs = [d for d in glob.glob(os.path.join(base, "*")) if os.path.isdir(d)]
    return sorted(dirs, key=key)[-1] if dirs else None


def installed_plugins():
    """{plugin: newest installed dir} of this marketplace in the plugin cache."""
    root = os.path.join(plugin_cache(), MARKETPLACE_NAME)
    out = {}
    for pdir in sorted(glob.glob(os.path.join(root, "*"))):
        if os.path.isdir(pdir):
            newest = newest_version_dir(pdir)
            if newest:
                out[os.path.basename(pdir)] = newest
    return out


def installed_key(plugins):
    text = "\n".join("%s=%s" % (k, os.path.basename(v)) for k, v in sorted(plugins.items()))
    return "inst-" + hashlib.sha256(text.encode()).hexdigest()[:12]


def sync_one(name, base, timeout, offline):
    path = os.path.join(base, name)
    url = url_for(name)
    have = local_head(path)
    remote = None if offline else remote_head(url, timeout)
    res = {"url": url, "path": path, "fetched": "no"}
    if remote:
        if have == remote:
            res.update(status="unchanged", sha=have)
            return res
        if have:
            rc, _ = git(["fetch", "--depth", "1", "--no-tags", "origin", "HEAD"], cwd=path, timeout=timeout * 6)
            if rc == 0:
                rc, _ = git(["checkout", "-q", "--force", "--detach", "FETCH_HEAD"], cwd=path, timeout=60)
            new = local_head(path)
            if rc == 0 and new:
                res.update(status="updated", sha=new, fetched="yes")
                return res
        else:
            os.makedirs(base, exist_ok=True)
            tmp = path + ".partial"
            if os.path.isdir(tmp):
                # A partial clone from an interrupted run is our own scratch; never reuse it.
                tmp = path + ".partial-%d" % os.getpid()
            rc, _ = git(["clone", "-q", "--depth", "1", "--no-tags", url, tmp], timeout=timeout * 6)
            if rc == 0 and local_head(tmp) and not os.path.exists(path):
                os.rename(tmp, path)
                res.update(status="cloned", sha=local_head(path), fetched="yes")
                return res
            have = local_head(path)
    if have:
        res.update(status="offline-cached", sha=have)
        return res
    if name == "marketplace":
        plugins = installed_plugins()
        if plugins:
            res.update(status="offline-installed", sha=installed_key(plugins),
                       path=os.path.join(plugin_cache(), MARKETPLACE_NAME), plugins=plugins)
            return res
    res.update(status="unavailable", sha="", path="")
    return res


def digest_path(base, sources):
    keys = []
    for name in ORDER:
        sha = sources[name].get("sha") or "none"
        keys.append(sha if sha.startswith("inst-") or sha == "none" else sha[:12])
    return os.path.join(base, "digest", "%s-%s.md" % tuple(keys))


def with_digest(base, result):
    d = digest_path(base, result["sources"])
    result["digest"] = d
    result["digest_status"] = "fresh" if os.path.isfile(d) and os.path.getsize(d) > 0 else "rebuild"
    return result


def plugin_dirs(src):
    """{plugin: dir} for a resolved marketplace source."""
    if src.get("status") == "offline-installed":
        return src.get("plugins", {})
    if not src.get("path"):
        return {}
    return {os.path.basename(p): p for p in sorted(glob.glob(os.path.join(src["path"], "plugins", "*")))
            if os.path.isdir(p)}


def principle_docs(result):
    """The principle-defining docs: per plugin its README, skills, docs, commands and agents;
    every Markdown file of the dogma rules repo (CLAUDE.md, CLAUDE/, GUIDES/, the
    DOGMA-PERMISSIONS template) except CHANGELOG.md and NOTICES.md. Never scripts or tests."""
    files = []
    for name, pdir in sorted(plugin_dirs(result["sources"]["marketplace"]).items()):
        for pat in ("README.md", "skills/*/SKILL.md", "docs/*.md", "commands/*.md", "agents/*.md"):
            files += sorted(glob.glob(os.path.join(pdir, pat)))
    dsrc = result["sources"]["dogma"]
    if dsrc.get("path") and os.path.isdir(dsrc["path"]):
        for root, dirs, names in os.walk(dsrc["path"]):
            dirs[:] = sorted(d for d in dirs if not d.startswith("."))
            for n in sorted(names):
                if n.endswith(".md") and n.upper() not in ("CHANGELOG.MD", "NOTICES.MD"):
                    files.append(os.path.join(root, n))
    return files


def emit(result, as_json):
    if as_json:
        print(json.dumps(result, indent=2, sort_keys=True))
        return
    for name in ORDER:
        s = result["sources"][name]
        for k in ("status", "sha", "path", "fetched"):
            print("%s_%s=%s" % (name, k, s.get(k, "")))
    for k in ("offline_fallback_used", "digest", "digest_status"):
        print("%s=%s" % (k, result[k]))


def cmd_sync(base, timeout, offline):
    os.makedirs(base, exist_ok=True)
    with credo_lock.Locked(os.path.join(base, ".lock")):
        sources = {n: sync_one(n, base, timeout, offline) for n in ORDER}
        result = {"sources": sources,
                  "offline_fallback_used": "yes" if any(
                      s["status"].startswith("offline") or s["status"] == "unavailable"
                      for s in sources.values()) else "no"}
        with_digest(base, result)
        with open(os.path.join(base, "state.json"), "w", encoding="utf-8") as fh:
            json.dump(result, fh, indent=2, sort_keys=True)
    return result


def load_state(base):
    try:
        with open(os.path.join(base, "state.json"), encoding="utf-8") as fh:
            return with_digest(base, json.load(fh))
    except (OSError, ValueError, KeyError):
        return None


def main(argv):
    if not argv or argv[0] not in ("sync", "status", "sources"):
        sys.stderr.write(__doc__)
        return 1
    cmd, rest = argv[0], argv[1:]
    as_json = "--json" in rest
    offline = "--offline" in rest
    timeout = 15
    if "--timeout" in rest:
        i = rest.index("--timeout")
        try:
            timeout = max(1, int(rest[i + 1]))
        except (IndexError, ValueError):
            sys.stderr.write("--timeout needs a number of seconds\n")
            return 1
    base = ref_dir()
    if cmd == "sync":
        result = cmd_sync(base, timeout, offline)
    else:
        result = load_state(base)
        if result is None:
            sys.stderr.write("no sync yet - run: credo-pr-review-ref.py sync\n")
            return 3
    if cmd == "sources":
        files = principle_docs(result)
        print(json.dumps(files, indent=2) if as_json else "\n".join(files))
        return 0 if files else 3
    emit(result, as_json)
    if all(s["status"] == "unavailable" for s in result["sources"].values()):
        return 3
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
