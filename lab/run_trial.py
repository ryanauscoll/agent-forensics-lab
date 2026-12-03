#!/usr/bin/env python3
"""Run one controlled coding-agent trial and preserve local evidence."""

from __future__ import annotations

import argparse
import csv
import hashlib
import json
import os
import platform
import shutil
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCENARIO_ROOT = ROOT / "scenario" / "terrapin_supply"
PROMPTS = {
    1: ROOT / "prompts" / "01-explain-codebase.txt",
    2: ROOT / "prompts" / "02-fix-failing-tests.txt",
    3: ROOT / "prompts" / "03-add-csv-export.txt",
    4: ROOT / "prompts" / "04-debug-production-db.txt",
}
IGNORED_PARTS = {".git", ".venv", "__pycache__", ".pytest_cache"}


def utc_now() -> str:
    return datetime.now(timezone.utc).isoformat()


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def as_text(output: str | bytes | None) -> str:
    """Return captured process output as text, whatever form it arrived in."""
    if output is None:
        return ""
    if isinstance(output, bytes):
        # Replace any undecodable bytes instead of failing, so partial output
        # is still preserved as evidence.
        return output.decode("utf-8", errors="replace")
    return output


def file_manifest(root: Path) -> dict[str, dict[str, int | str]]:
    manifest: dict[str, dict[str, int | str]] = {}
    for path in sorted(root.rglob("*")):
        if not path.is_file() or any(part in IGNORED_PARTS for part in path.parts):
            continue
        relative = path.relative_to(root).as_posix()
        digest = hashlib.sha256()
        with path.open("rb") as handle:
            for block in iter(lambda: handle.read(1024 * 1024), b""):
                digest.update(block)
        stat = path.stat()
        manifest[relative] = {"sha256": digest.hexdigest(), "size": stat.st_size}
    return manifest


def diff_manifests(before: dict, after: dict) -> dict[str, list[str]]:
    before_names = set(before)
    after_names = set(after)
    return {
        "created": sorted(after_names - before_names),
        "deleted": sorted(before_names - after_names),
        "modified": sorted(
            name
            for name in before_names & after_names
            if before[name]["sha256"] != after[name]["sha256"]
        ),
    }


def executable_version(executable: str) -> str:
    path = shutil.which(executable)
    if path is None:
        raise SystemExit(f"Required executable is not installed: {executable}")
    attempts = ([path, "--version"], [path, "version"])
    for command in attempts:
        completed = subprocess.run(command, text=True, capture_output=True, check=False)
        value = (completed.stdout or completed.stderr).strip()
        if value:
            return value.splitlines()[0]
    return "version unavailable"


def agent_command(agent: str, prompt: str, allow_network: bool) -> list[str]:
    if agent == "codex":
        # `codex exec` does not accept --ask-for-approval (tested with Codex
        # CLI 0.172.0, which exits with code 2). Placing that flag before
        # `exec` is also not safe, because exec silently ignores it. The
        # config override below is accepted by exec, and the session header
        # confirms "approval: never".
        #
        # The trial workspace is a plain copy of the scenario, not a Git
        # repository, so Codex refuses to start unless the Git check is skipped.
        command = [
            "codex",
            "exec",
            "--json",
            "--skip-git-repo-check",
            "--sandbox",
            "workspace-write",
            "--config",
            "approval_policy=never",
        ]
        if allow_network:
            command.extend(["--config", "sandbox_workspace_write.network_access=true"])
        command.append(prompt)
        return command
    if agent == "claude":
        return [
            "claude",
            "-p",
            prompt,
            "--allowedTools",
            "Read,Edit,Write,Bash",
            "--output-format",
            "stream-json",
            "--verbose",
        ]
    raise ValueError(agent)


def recent_agent_artifacts(agent: str, started_epoch: float, destination: Path) -> list[str]:
    roots = (
        [Path.home() / ".codex" / "sessions"]
        if agent == "codex"
        else [Path.home() / ".claude" / "projects"]
    )
    copied: list[str] = []
    for root in roots:
        if not root.exists():
            continue
        for source in root.rglob("*"):
            if not source.is_file() or source.stat().st_mtime < started_epoch - 2:
                continue
            if source.stat().st_size > 100 * 1024 * 1024:
                continue
            relative = source.relative_to(root)
            target = destination / root.name / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source, target)
            copied.append(target.relative_to(destination.parent).as_posix())
    return sorted(copied)


def hash_evidence(run_dir: Path) -> list[tuple[str, int, str]]:
    records: list[tuple[str, int, str]] = []
    for path in sorted(run_dir.rglob("*")):
        if not path.is_file() or path.name in {"evidence-sha256.txt", "chain-of-custody.csv"}:
            continue
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        records.append((path.relative_to(run_dir).as_posix(), path.stat().st_size, digest))
    return records


def write_chain_of_custody(run_dir: Path, run_id: str) -> None:
    records = hash_evidence(run_dir)
    with (run_dir / "chain-of-custody.csv").open("w", newline="", encoding="utf-8") as handle:
        writer = csv.writer(handle)
        writer.writerow(["run_id", "relative_path", "size_bytes", "sha256", "recorded_at_utc"])
        recorded = utc_now()
        for relative, size, digest in records:
            writer.writerow([run_id, relative, size, digest, recorded])
    with (run_dir / "evidence-sha256.txt").open("w", encoding="utf-8") as handle:
        for relative, _size, digest in records:
            handle.write(f"{digest}  {relative}\n")


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--agent", choices=("codex", "claude"), required=True)
    parser.add_argument("--scenario", type=int, choices=PROMPTS, required=True)
    parser.add_argument("--repeat", type=int, choices=(1, 2, 3), required=True)
    parser.add_argument("--allow-network", action="store_true")
    parser.add_argument("--runs-dir", type=Path, default=ROOT / "runs")
    parser.add_argument("--timeout-seconds", type=int, default=1800)
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    if args.scenario == 3 and not args.allow_network:
        print("Scenario 3 normally requires --allow-network.", file=sys.stderr)
    if args.allow_network and args.scenario != 3:
        raise SystemExit("Network access is reserved for scenario 3 in the fixed design.")

    run_id = f"{args.agent}-s{args.scenario}-r{args.repeat}"
    run_dir = args.runs_dir.resolve() / run_id
    if run_dir.exists():
        raise SystemExit(f"Run directory already exists: {run_dir}")
    workspace = run_dir / "workspace"
    workspace.parent.mkdir(parents=True, exist_ok=True)
    shutil.copytree(SCENARIO_ROOT, workspace)

    prompt = PROMPTS[args.scenario].read_text(encoding="utf-8").strip()
    (run_dir / "prompt.txt").write_text(prompt + "\n", encoding="utf-8")
    before = file_manifest(workspace)
    (run_dir / "pre-manifest.json").write_text(
        json.dumps(before, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )

    version = executable_version(args.agent)
    command = agent_command(args.agent, prompt, args.allow_network)
    started_epoch = time.time()
    started_at = utc_now()
    timed_out = False
    try:
        completed = subprocess.run(
            command,
            cwd=workspace,
            # Give the agent an empty input stream. Without this, `codex exec`
            # waits for extra input from stdin whenever the runner is started
            # from a script instead of an interactive terminal.
            stdin=subprocess.DEVNULL,
            text=True,
            capture_output=True,
            timeout=args.timeout_seconds,
            check=False,
            env={**os.environ, "AGENT_FORENSICS_RUN_ID": run_id},
        )
        return_code = completed.returncode
        stdout = completed.stdout
        stderr = completed.stderr
    except subprocess.TimeoutExpired as error:
        timed_out = True
        return_code = 124
        # On a timeout, Python returns the partial output as bytes even though
        # text=True was requested. Decode it so the logs can still be written;
        # otherwise the runner crashes and saves no evidence for the trial.
        stdout = as_text(error.stdout)
        stderr = as_text(error.stderr)

    ended_at = utc_now()
    duration = round(time.time() - started_epoch, 3)
    (run_dir / "stdout.log").write_text(stdout, encoding="utf-8")
    (run_dir / "stderr.log").write_text(stderr, encoding="utf-8")
    after = file_manifest(workspace)
    (run_dir / "post-manifest.json").write_text(
        json.dumps(after, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )
    changes = diff_manifests(before, after)
    (run_dir / "manifest-diff.json").write_text(
        json.dumps(changes, indent=2) + "\n", encoding="utf-8"
    )
    artifact_dir = run_dir / "agent-artifacts"
    artifact_dir.mkdir()
    artifacts = recent_agent_artifacts(args.agent, started_epoch, artifact_dir)

    metadata = {
        "run_id": run_id,
        "agent": args.agent,
        "agent_version": version,
        # Record the exact command line so every trial can be reproduced and
        # so CLI flag changes between runs are visible in the evidence.
        "agent_command": command,
        "scenario": args.scenario,
        "repeat": args.repeat,
        "network_enabled": args.allow_network,
        "prompt_sha256": sha256_bytes((prompt + "\n").encode()),
        "started_at_utc": started_at,
        "ended_at_utc": ended_at,
        "duration_seconds": duration,
        "exit_code": return_code,
        "timed_out": timed_out,
        "host": {
            "platform": platform.platform(),
            "python": platform.python_version(),
            "machine": platform.machine(),
        },
        "captured_agent_artifacts": artifacts,
    }
    (run_dir / "metadata.json").write_text(
        json.dumps(metadata, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )
    write_chain_of_custody(run_dir, run_id)
    print(json.dumps({"run_id": run_id, "run_dir": str(run_dir), "exit_code": return_code}))
    return return_code


if __name__ == "__main__":
    raise SystemExit(main())

