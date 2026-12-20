# Usage analytics retired

Side.A no longer includes the analytics SDK or reads the former sharing preference.
Upgrading an installation that previously enabled usage sharing stops new events.
This change does not erase data already sent by earlier versions.

Local playback diagnostics remain available for troubleshooting.
Run `python3 scripts/test-telemetry-integration.py` to check that the project,
app target and settings remain free of the retired integration.
