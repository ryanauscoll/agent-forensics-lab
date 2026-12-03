# Ubuntu telemetry

These files are for a disposable Ubuntu VM.

## Install base collectors

```bash
sudo ./install_ubuntu.sh
```

## Install Sysmon for Linux

Install the current release from Microsoft's official `Sysinternals/SysmonForLinux` repository. Then load this project's configuration:

```bash
sudo sysmon -accepteula -i telemetry/sysmon-config.xml
```

If Sysmon is already installed:

```bash
sudo sysmon -c telemetry/sysmon-config.xml
```

Verify that events arrive in `/var/log/syslog` or the journal before beginning data collection. Record the Sysmon version and kernel version for every experiment block. `record_block.sh` does both:

```bash
sudo ./telemetry/record_block.sh codex-block-1
```

It writes a test event, confirms Sysmon logged it, and appends the versions to `evidence/experiment-blocks.csv`. It exits with an error if the event does not appear.

## Capture lifecycle

```bash
sudo ./telemetry/start_capture.sh codex-s2-r1
# run the agent trial (without sudo)
sudo ./telemetry/stop_capture.sh codex-s2-r1
```

Without an interface argument, `start_capture.sh` uses the interface of the default route. Pass a name such as `enp0s3` to override it. The script stops with an error if the interface does not exist or tcpdump fails to start.

The scripts write to `evidence/<run-id>/`. For stronger evidence integrity, configure `rsyslog` or another forwarder to send audit and Sysmon events to a collection VM that the agent cannot access.

`audit.rules` watches `/opt/agent-forensics/workspace` and the standard agent configuration paths. Change the workspace path in a copied rules file if your VM uses a different location.

