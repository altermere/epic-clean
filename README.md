# epic-clean

Epic Games launcher cleanup. Version numbers are plain integers: 1, 2, 3.

`epic cleanup.ps1` is the script. The site serves that same file and downloads it as `epic cleanup.ps1`.

If a file is still in use, the script closes Epic and retries. Each run overwrites `epic.log` next to the script, with the newest lines at the top.

Pushing `main` with a new `VERSION` publishes that number as a git tag.
