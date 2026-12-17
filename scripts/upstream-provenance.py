#!/usr/bin/env python3
"""Translate container-image bumps into the upstream changes they actually carry.

Renovate only sees tags and digests. Two pinned images in this repo wrap other
projects whose changes never show up in the wrapper's release notes:

  - docker.io/yanwk/comfyui-boot: ComfyUI-Docker bumps only
    `.github/current_comfyui_release.txt`; the real release notes live in
    Comfy-Org/ComfyUI.
  - ghcr.io/mostlygeek/llama-swap:unified-cuda13-NNN: the llama-swap release
    notes describe the Go wrapper, while the engines (llama.cpp from the
    mg-llama.cpp fork, whisper.cpp, stable-diffusion.cpp, ik_llama.cpp,
    audio.cpp) are recorded in the image config history.

This script runs locally, before merging a Renovate PR. It reads NONE of the
image layers: `skopeo inspect --config` downloads only the small image config
(few KB) from the registry, then GitHub API resolves commits and releases.
No CI, no workflow, no container pull.

Usage:
    python3 scripts/upstream-provenance.py --pr 238
    python3 scripts/upstream-provenance.py --pr 233
    python3 scripts/upstream-provenance.py --from-ref <old> --to-ref <new>
"""
from __future__ import annotations

import argparse
import base64
import datetime as dt
import json
import os
import re
import subprocess
import sys
import urllib.parse
from pathlib import Path
from typing import Any

REPO_DEFAULT = "nklowns/bazzite-dx-silver-goggles"
ENGINES = {
    "llama.cpp": "LLAMA_COMMIT_HASH",
    "whisper.cpp": "WHISPER_COMMIT_HASH",
    "stable-diffusion.cpp": "SD_COMMIT_HASH",
    "ik_llama.cpp": "IK_LLAMA_COMMIT_HASH",
    "audio.cpp": "AUDIO_COMMIT_HASH",
}
ENGINE_REPOS = {
    "whisper.cpp": "ggml-org/whisper.cpp",
    "stable-diffusion.cpp": "leejet/stable-diffusion.cpp",
    "ik_llama.cpp": "ikawrakow/ik_llama.cpp",
    "audio.cpp": "0xShug0/audio.cpp",
}
MAX_TITLES = 12


def run(cmd: list[str], timeout: int = 90) -> str | None:
    try:
        out = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, check=False)
    except (OSError, subprocess.SubprocessError):
        return None
    if out.returncode != 0:
        return None
    return out.stdout


def gh_json(args: list[str]) -> Any | None:
    raw = run(["gh", "api", *args])
    if raw is None:
        return None
    try:
        return json.loads(raw)
    except json.JSONDecodeError:
        return None


def gh_text(args: list[str]) -> str | None:
    raw = run(["gh", "api", *args])
    return raw.strip() if raw else None


def git_slug() -> str:
    env = os.environ.get("GITHUB_REPOSITORY")
    if env:
        return env
    raw = run(["git", "remote", "get-url", "origin"])
    if raw:
        m = re.search(r"github\.com[:/]([^/]+/[^/\s]+?)(?:\.git)?$", raw.strip())
        if m:
            return m.group(1)
    return REPO_DEFAULT


def image_config(ref: str) -> dict[str, Any] | None:
    """Fetch only the OCI config JSON for a pinned digest (no layers)."""
    ref = ref.strip()
    if "@" not in ref:
        return None
    repo, digest = ref.split("@", 1)
    if ":" in repo.rsplit("/", 1)[-1]:
        repo = repo.rsplit(":", 1)[0]
    raw = run(["skopeo", "inspect", "--config", f"docker://{repo}@{digest}"])
    if raw is None:
        return None
    try:
        return json.loads(raw)
    except json.JSONDecodeError:
        return None


def config_created(cfg: dict[str, Any] | None) -> str:
    if not cfg:
        return "?"
    return str(cfg.get("created") or "?")


def short(sha: str | None) -> str:
    return (sha or "?")[:8]


def parse_dt(value: str) -> dt.datetime:
    value = value.strip().replace("Z", "+00:00")
    try:
        parsed = dt.datetime.fromisoformat(value)
    except ValueError:
        parsed = dt.datetime.fromisoformat(value[:19] + "+00:00")
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=dt.timezone.utc)
    return parsed


def first_line(text: str | None) -> str:
    return ((text or "").splitlines() or [""])[0].strip()


def summarize_body(body: str, limit: int = 18) -> list[str]:
    lines = []
    for raw in (body or "").splitlines():
        line = raw.rstrip()
        if not line or line.strip() in {"---", "--"}:
            continue
        if line.startswith("```"):
            continue
        lines.append(line[:180])
        if len(lines) >= limit:
            lines.append("… (corpo completo no link do release)")
            break
    return lines


def release_notes(repo: str, tag: str, limit: int = 18) -> list[str]:
    data = gh_json([f"repos/{repo}/releases/tags/{tag}"])
    if not data:
        return [f"(release {tag} não encontrado em {repo})"]
    lines = [f"{data.get('name') or data.get('tag_name')} — {data.get('published_at', '?')} — {data.get('html_url', '')}"]
    lines.extend("  " + line for line in summarize_body(str(data.get("body") or ""), limit))
    return lines


# ---------------------------------------------------------------------------
# llama-swap unified image
# ---------------------------------------------------------------------------


def llama_switch_engines(cfg: dict[str, Any] | None) -> dict[str, str]:
    found: dict[str, str] = {}
    if not cfg:
        return found
    for entry in cfg.get("history") or []:
        text = str(entry.get("created_by") or "")
        for name, key in ENGINES.items():
            m = re.search(rf"\b{key}=([0-9a-f]{{7,40}})", text)
            if m and len(m.group(1)) > len(found.get(name, "")):
                found[name] = m.group(1)
    return found


def mg_commit(sha: str) -> dict[str, str] | None:
    data = gh_json([f"repos/mostlygeek/mg-llama.cpp/commits/{sha}"])
    if not data:
        return None
    return {
        "sha": data["sha"],
        "date": data["commit"]["author"]["date"],
        "msg": first_line(data["commit"]["message"]),
        "parent": (data.get("parents") or [{}])[0].get("sha", ""),
    }


def upstream_commit(sha: str) -> dict[str, str] | None:
    data = gh_json([f"repos/ggml-org/llama.cpp/commits/{sha}"])
    if not data:
        return None
    return {
        "sha": data["sha"],
        "date": data["commit"]["author"]["date"],
        "msg": first_line(data["commit"]["message"]),
    }


def upstream_compare(old: str, new: str) -> dict[str, Any] | None:
    if not old or not new or old == new:
        return None
    return gh_json([f"repos/ggml-org/llama.cpp/compare/{old}...{new}"])


def latest_upstream_before(created: str) -> dict[str, str] | None:
    """Best-effort upstream commit at the image build timestamp.

    mg-llama.cpp force-pushes every 6 h, so an old fork commit can be gone from
    the API (422) by the time we inspect the image; the upstream parent was the
    ggml-org master tip at the build, which is the latest commit <= created.
    """
    if not created or created == "?":
        return None
    until = urllib.parse.quote(created)
    data = gh_json([f"repos/ggml-org/llama.cpp/commits?until={until}&per_page=1"])
    if not isinstance(data, list) or not data:
        return None
    c = data[0]
    return {
        "sha": c["sha"],
        "date": c["commit"]["author"]["date"],
        "msg": first_line(c["commit"]["message"]),
    }


def fork_delta() -> dict[str, Any] | None:
    return gh_json(["repos/mostlygeek/mg-llama.cpp/compare/ggml-org:llama.cpp:master...master"])


def commit_line(commit: dict[str, Any], prefix: str = "") -> str:
    sha = commit.get("sha", "")[:8]
    date = (commit.get("commit") or commit).get("author", {}) if "commit" in commit else {}
    if isinstance(date, dict):
        date_s = date.get("date", "?")[:10]
    else:
        date_s = "?"
    msg = commit.get("commit", {}).get("message") if "commit" in commit else commit.get("msg", "")
    return f"{prefix}{sha} {date_s} {first_line(msg)}"


def analyze_llama_swap(old_ref: str, new_ref: str) -> None:
    old_cfg, new_cfg = image_config(old_ref), image_config(new_ref)
    print(f"  created: {config_created(old_cfg)} -> {config_created(new_cfg)}")
    old_e, new_e = llama_switch_engines(old_cfg), llama_switch_engines(new_cfg)
    if not new_e:
        print("  ⚠ não extraí hashes de engine do config da imagem nova (formato upstream mudou?)")
        return
    changed: list[str] = []
    resolved_llama: dict[str, dict[str, str] | None] = {}
    for name in ENGINES:
        before, after = old_e.get(name, "?"), new_e.get(name, "?")
        mark = "same" if before == after else "CHANGED"
        if before != after:
            changed.append(name)
        print(f"  engine {name:22} {short(before)} -> {short(after)}  [{mark}]")
        if name == "llama.cpp" and after != "?":
            resolved_llama["old"] = mg_commit(before) if before != "?" else None
            resolved_llama["new"] = mg_commit(after)

    # llama.cpp: resolve the mg fork commit to its upstream parent and list upstream commits.
    old_up = resolved_llama.get("old")
    new_up = resolved_llama.get("new")
    approx = False
    if not old_up and old_e.get("llama.cpp") not in (None, "?"):
        old_approx = latest_upstream_before(config_created(old_cfg))
        if old_approx:
            old_up = {
                "sha": old_e["llama.cpp"],
                "date": "?",
                "msg": "(mg fork commit indisponível — força-push/GC)",
                "parent": old_approx["sha"],
            }
            print(
                f"  ⚠ mg commit antigo {short(old_e['llama.cpp'])} não resolve mais; "
                f"upstream aproximado por data do build antigo: {short(old_approx['sha'])} "
                f"{old_approx['date']} {old_approx['msg']}"
            )
    if not new_up and new_e.get("llama.cpp") not in (None, "?"):
        approx_up = latest_upstream_before(config_created(new_cfg))
        if approx_up:
            approx = True
            new_up = {
                "sha": new_e["llama.cpp"],
                "date": "?",
                "msg": "(mg fork commit indisponível — force-push/GC)",
                "parent": approx_up["sha"],
            }
            print(
                f"  ⚠ mg commit {short(new_e['llama.cpp'])} não resolve mais na API "
                f"(force-push/GC); usando upstream aproximado por data do build: "
                f"{short(approx_up['sha'])} {approx_up['date']} {approx_up['msg']}"
            )
    if new_up:
        if approx:
            print(f"  llama.cpp fork: new pin {short(new_up['sha'])} → upstream parent (aprox.) {short(new_up['parent'])}")
        else:
            print(
                f"  llama.cpp fork: new pin {short(new_up['sha'])} ({new_up['msg']}, {new_up['date']}) "
                f"→ upstream parent {short(new_up['parent'])}"
            )
        if old_up:
            print(
                f"  llama.cpp fork: old pin {short(old_up['sha'])} → upstream parent {short(old_up['parent'])}"
            )
        parent = upstream_commit(new_up["parent"]) if new_up.get("parent") else None
        if parent:
            print(f"  llama.cpp upstream commit: {short(parent['sha'])} {parent['date']} {parent['msg']}")
        if old_up and new_up and old_up.get("parent") != new_up.get("parent") and new_up.get("parent"):
            data = upstream_compare(old_up.get("parent", ""), new_up.get("parent", ""))
            if data and data.get("total_commits") is not None:
                commits = data.get("commits") or []
                print(
                    f"  upstream llama.cpp commits {short(old_up.get('parent'))}..{short(new_up.get('parent'))}: "
                    f"{data.get('total_commits')} (status={data.get('status')})"
                )
                for c in commits[:MAX_TITLES]:
                    print("   ", commit_line(c))
                if len(commits) > MAX_TITLES:
                    print(f"    … +{len(commits) - MAX_TITLES} commits (ver compare no GitHub)")
            else:
                print(
                    f"  upstream compare: https://github.com/ggml-org/llama.cpp/compare/"
                    f"{old_up.get('parent')}...{new_up.get('parent')}"
                )

    # Other engines: show the commit message for changed hashes when resolvable.
    for name in changed:
        if name == "llama.cpp":
            continue
        sha = new_e.get(name, "")
        repo = ENGINE_REPOS.get(name)
        if repo and sha:
            data = gh_json([f"repos/{repo}/commits/{sha}"])
            if data:
                print(
                    f"  {name}: {short(sha)} {data['commit']['author']['date']} "
                    f"{first_line(data['commit']['message'])}"
                )
            else:
                print(f"  {name}: {short(sha)} (commit não resolvido em {repo})")

    # Fork delta: must stay tiny (today only the /health load-progress commit).
    delta = fork_delta()
    if delta:
        ahead = delta.get("ahead_by", 0)
        behind = delta.get("behind_by", 0)
        ahead_commits = delta.get("commits") or []
        print(f"  mg-llama.cpp vs ggml-org/master: ahead={ahead} behind={behind}")
        for c in ahead_commits[:5]:
            print("    fork-only:", commit_line(c))
        if ahead > 1:
            print("  ⚠ fork delta has more than the expected 1 commit — review before promoting")

    # llama-swap wrapper release notes (the tag number may not match the build's internal version).
    m = re.search(r"unified-cuda13-(\d+)", new_ref)
    if m:
        tag = f"v{m.group(1)}"
        print(f"  wrapper release notes ({tag}; tag may not equal the image's internal llama-swap version):")
        for line in release_notes("mostlygeek/llama-swap", tag, limit=14):
            print("   ", line)

    print("  veredito e gate:")
    if changed == ["llama.cpp"] or ("llama.cpp" in changed):
        print("    ENGINE CHANGE (llama.cpp): rodar gate 4B/35B @32k+120k + T2 contra a linha E90")
        print("    (vigiar #34308/#34202); revisar os commits upstream/fork acima antes de promover.")
    elif changed:
        print(
            "    ENGINE CHANGE (fora do caminho de produção: "
            + ", ".join(changed)
            + "): informar; gate só se algum desses engines for adotado (E95b)."
        )
    else:
        print("    WRAPPER-ONLY (hashes das engines iguais): CI + smoke do llama-swap; notas acima.")


# ---------------------------------------------------------------------------
# ComfyUI-Docker image
# ---------------------------------------------------------------------------

COMFY_TXT = ".github/current_comfyui_release.txt"


def comfy_release_commits() -> list[dict[str, str]]:
    data = gh_json(
        [f"repos/YanWenKun/ComfyUI-Docker/commits?path={COMFY_TXT}&per_page=100"]
    )
    if not isinstance(data, list):
        return []
    rows = []
    for c in data:
        rows.append(
            {
                "sha": c["sha"],
                "date": c["commit"]["author"]["date"],
                "msg": first_line(c["commit"]["message"]),
            }
        )
    return rows


def comfy_version_at(created: str, commits: list[dict[str, str]]) -> tuple[str, str] | None:
    """Newest current_comfyui_release.txt commit at or before the image build."""
    try:
        target = parse_dt(created)
    except ValueError:
        return None
    candidate = None
    for c in commits:
        try:
            cdt = parse_dt(c["date"])
        except ValueError:
            continue
        if cdt <= target and (candidate is None or cdt > parse_dt(candidate["date"])):
            candidate = c
    if not candidate:
        return None
    raw = gh_text(
        [
            f"repos/YanWenKun/ComfyUI-Docker/contents/{COMFY_TXT}?ref={candidate['sha']}",
            "--jq",
            ".content",
        ]
    )
    if not raw:
        return None
    try:
        version = base64.b64decode(raw).decode("utf-8", "replace").strip()
    except Exception:
        return None
    return version, candidate["sha"]


def analyze_comfyui(old_ref: str, new_ref: str) -> None:
    old_cfg, new_cfg = image_config(old_ref), image_config(new_ref)
    old_created, new_created = config_created(old_cfg), config_created(new_cfg)
    print(f"  created: {old_created} -> {new_created}")
    commits = comfy_release_commits()
    if not commits:
        print("  ⚠ não listei commits de YanWenKun/ComfyUI-Docker")
        return
    old_v = comfy_version_at(old_created, commits)
    new_v = comfy_version_at(new_created, commits)
    for label, value in (("old", old_v), ("new", new_v)):
        if value:
            print(f"  ComfyUI release ({label}, map por created): {value[0]}  (YanWenKun commit {short(value[1])})")
        else:
            print(f"  ComfyUI release ({label}): não mapeado")
    # Wrapper commits between the two build timestamps.
    try:
        old_t, new_t = parse_dt(old_created), parse_dt(new_created)
        between = [
            c for c in commits if old_t < parse_dt(c["date"]) <= new_t
        ]
        for c in reversed(between):
            print(f"  YanWenKun bump: {short(c['sha'])} {c['date'][:10]} {c['msg']}")
    except ValueError:
        pass
    if old_v and new_v and old_v[0] != new_v[0]:
        tag = new_v[0]
        print(f"  release notes Comfy-Org/ComfyUI {tag}:")
        for line in release_notes("Comfy-Org/ComfyUI", tag, limit=20):
            print("   ", line)
        print("  veredito e gate:")
        print("    ENGINE CHANGE (ComfyUI): smoke do AMS + conferir se comfyui/patches ainda aplica;")
        print("    após o pull, validar /default-comfyui-bundle/ComfyUI/comfyui_version.py.")
    elif old_v and new_v:
        print("    WRAPPER-ONLY/rebuild sem mudança de release do ComfyUI: CI + smoke padrão.")
    else:
        print("  ⚠ não mapeei a versão do ComfyUI; abrir /default-comfyui-bundle/ComfyUI/comfyui_version.py após pull.")


def analyze_generic(old_ref: str, new_ref: str) -> None:
    old_cfg, new_cfg = image_config(old_ref), image_config(new_ref)
    print(f"  created: {config_created(old_cfg)} -> {config_created(new_cfg)}")
    print("  (imagem sem extrator dedicado; ver release notes/changelog do projeto upstream)")
    old_tag = old_ref.split("@", 1)[0].rsplit(":", 1)[-1]
    new_tag = new_ref.split("@", 1)[0].rsplit(":", 1)[-1]
    if old_tag != new_tag:
        print(f"  tag: {old_tag} -> {new_tag}")


def analyze_pair(old_ref: str, new_ref: str, path: str = "") -> None:
    print(f"\n=== {path or 'image'} ===")
    print(f"  old: {old_ref}")
    print(f"  new: {new_ref}")
    repo = new_ref.split("@", 1)[0]
    if "ghcr.io/mostlygeek/llama-swap" in repo:
        analyze_llama_swap(old_ref, new_ref)
    elif "yanwk/comfyui-boot" in repo:
        analyze_comfyui(old_ref, new_ref)
    else:
        analyze_generic(old_ref, new_ref)


def pairs_from_pr(slug: str, pr: int) -> list[tuple[str, str, str]]:
    raw = run(["gh", "pr", "diff", "--repo", slug, str(pr)])
    if not raw:
        return []
    pairs: list[tuple[str, str, str]] = []
    current = ""
    old_ref = ""
    new_ref = ""
    for line in raw.splitlines():
        if line.startswith("diff --git "):
            if old_ref and new_ref:
                pairs.append((old_ref, new_ref, current))
            old_ref = new_ref = ""
            m = re.search(r" b/(.+)$", line)
            current = m.group(1) if m else ""
        elif line.startswith("-Image=") and not line.startswith("---"):
            old_ref = line[len("-Image=") :].strip()
        elif line.startswith("+Image=") and not line.startswith("+++"):
            new_ref = line[len("+Image=") :].strip()
    if old_ref and new_ref:
        pairs.append((old_ref, new_ref, current))
    return pairs


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pr", type=int, help="PR number in this repo (Renovate image bump)")
    parser.add_argument("--from-ref", help="explicit old image ref (repo:tag@sha256:...)")
    parser.add_argument("--to-ref", help="explicit new image ref")
    args = parser.parse_args()
    if args.from_ref and args.to_ref:
        analyze_pair(args.from_ref, args.to_ref)
        return 0
    if not args.pr:
        parser.error("use --pr N ou --from-ref/--to-ref")
    slug = git_slug()
    pairs = pairs_from_pr(slug, args.pr)
    if not pairs:
        print(f"nenhuma mudança de Image= encontrada no PR #{args.pr} ({slug})", file=sys.stderr)
        return 2
    print(f"PR #{args.pr} ({slug})")
    for old_ref, new_ref, path in pairs:
        analyze_pair(old_ref, new_ref, path)
    return 0


if __name__ == "__main__":
    sys.exit(main())
