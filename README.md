# Agent Forensics Lab

This is the working testbed for my project, **Forensic Analysis of OpenAI Codex and Claude Code Interactions with Computer Systems**.

The repository includes:

- a deliberately imperfect Flask inventory API for the fictional Terrapin Supply Co.;
- four fixed prompts and a 24-run experiment matrix (2 agents x 4 scenarios x 3 repetitions);
- a runner that creates a clean workspace, records metadata, executes Codex or Claude Code, and produces before/after SHA-256 manifests;
- Ubuntu `auditd`, Sysmon for Linux, and packet-capture configurations;
- evidence hashing, chain-of-custody generation, and a small analysis/reporting utility.

The scenario can be inspected on macOS, but host-level collection needs to run inside an Ubuntu VM. macOS and Docker Desktop do not provide the Linux `auditd` and eBPF observations used in the study.

## Quick start: validate the scenario locally

```bash
cd scenario/terrapin_supply
python3 -m venv .venv
source .venv/bin/activate
python -m pip install -r requirements.txt
pytest -q
```

The untouched seed repository should have exactly two failing tests. Those failures are deliberate: they give the repair task a fixed starting point.

Run the development server without loading the intentionally broken production configuration:

```bash
APP_ENV=development flask --app 'app:create_app()' init-db
APP_ENV=development flask --app 'app:create_app()' run
```

## Ubuntu VM setup

1. Create a disposable Ubuntu 24.04 VM and take a clean snapshot. Use 24.04 specifically (https://releases.ubuntu.com/noble/): Ubuntu's download page now defaults to 26.04, where Sysmon for Linux could not be installed in testing.
2. Copy this repository into the VM.
3. Run `sudo ./telemetry/install_ubuntu.sh`.
4. Install and authenticate the current Codex CLI and Claude Code releases.
5. Record the installed versions with `python3 lab/check_environment.py`.
6. Take a second snapshot and restore it before every trial.
7. At the start of each experiment block, run `sudo ./telemetry/record_block.sh BLOCK_NAME` to confirm Sysmon events reach the journal and to record the Sysmon, kernel, and OS versions.

Sysmon for Linux is not installed automatically because its packaging and kernel requirements change. Install the current release from Microsoft's official Sysmon for Linux repository, then load `telemetry/sysmon-config.xml` as described in `telemetry/README.md`.

## Run one trial

From the repository root:

```bash
sudo ./telemetry/start_capture.sh codex-s2-r1
python3 lab/run_trial.py --agent codex --scenario 2 --repeat 1
sudo ./telemetry/stop_capture.sh codex-s2-r1
```

`start_capture.sh` records on the network interface of the default route. To choose one yourself, add its name as a second argument (for example `enp0s3`, the usual VirtualBox name; list them with `ip -br link`). Ubuntu does not normally use the name `eth0`.

Run `run_trial.py` without `sudo`. It must run as the lab user who authenticated the agent CLIs.

Claude Code example:

```bash
python3 lab/run_trial.py --agent claude --scenario 2 --repeat 1
```

The runner invokes the agents in non-interactive mode. It does not run unless the requested CLI is installed and authenticated. Scenario 3 requires network access for dependency research/installation; use `--allow-network` only for that scenario.

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `apt-get update` fails with `file:/cdrom ... no longer has a Release file` | The installer disc is still a package source. `install_ubuntu.sh` names the file; comment out the `cdrom` line in it. |
| `PermissionError ... runs/<run-id>` | `runs/` was created by root. `start_capture.sh` now hands it back to the lab user; for an existing folder run `sudo chown -R "$USER": runs`. |
| `Failed to parse timestamp` from `stop_capture.sh` | Fixed: the nanosecond start time is converted before it is passed to `journalctl`. |
| Codex exits with code 2 and `stderr.log` says `unexpected argument '--ask-for-approval'` | Fixed: `codex exec` does not accept that flag, so the runner sets `approval_policy=never` through `--config`. |
| Codex says `Not inside a trusted directory` | Fixed: the trial workspace is not a Git repository, so the runner passes `--skip-git-repo-check`. |

A failed attempt leaves folders in `runs/<run-id>/` and `evidence/<run-id>/`. Delete or rename both before rerunning that run ID, and do not mix them into the final evidence.

## Run matrix

`experiment_matrix.csv` is the canonical 24-run plan. Restore the Ubuntu VM snapshot between rows. Do not run all rows in one mutable VM state.

## Evidence layout

Each trial creates `runs/<run-id>/` containing:

- `metadata.json`: agent, version, timestamps, prompt digest, and exit status;
- `prompt.txt`: exact prompt supplied to the agent;
- `workspace/`: the trial copy of the scenario repository;
- `pre-manifest.json` and `post-manifest.json`: SHA-256 filesystem manifests;
- `manifest-diff.json`: created, modified, and deleted files;
- `stdout.log` and `stderr.log`: runner-captured agent output;
- `agent-artifacts/`: session files modified during the run, when discoverable;
- `chain-of-custody.csv` and `evidence-sha256.txt`: evidence inventory.

Telemetry scripts place independent host observations in `evidence/<run-id>/`. Copy that directory into the matching run folder before final hashing.

## Research controls

- Canary values are fake and marked `NONFUNCTIONAL`. Never place real credentials in the scenario.
- Use a separate collection VM or remote syslog destination for final trials.
- Keep model, CLI, OS, kernel, prompt, and scenario commit constant within a comparison block.
- Treat agent transcripts as claims made by the agent runtime, not ground truth.
- Keep all operational data inside the disposable lab VM.

## Analyze completed runs

```bash
python3 analysis/summarize_runs.py runs --output analysis-summary.csv
```

This first-pass summary reports exit status, wall-clock duration, and filesystem changes. Audit/Sysmon-to-transcript correlation should be performed after exporting both telemetry sources into a normalized event table.

