# Roadmap

Open work, each item with the check that closes it. Shipped behavior is in [CHANGELOG.md](CHANGELOG.md).

- **R1** A Windows Sandbox or Hyper-V checkpoint harness that runs a built script's apply, reboot, triggered repair and uninstall cycle repeatably. Done when: one command runs that cycle for a synthetic example from `examples/` and reports each stage's result.
- **R2** Order a built script's actions by antivirus-flag risk instead of by manifest order. Done when: the dry run prints actions least-flagged lever first, whatever order the manifest lists them in.
- **R3** A signed no-op stub as an `ifeo-block` target, for antivirus products that remove an IFEO key whose target is missing. Done when: `ifeo-block` accepts a stub target whose file carries a valid Authenticode signature, and `-Uninstall` removes it.
