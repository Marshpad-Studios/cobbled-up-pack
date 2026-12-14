# Cobbled Up (Prism Launcher pack)

**Players:** download `setup/Cobbled Up Setup.bat` (ask Lior for the link), double-click it, then open Prism, sign in, and Launch "Cobbled Up".

How it works: the instance runs [packwiz-installer](https://github.com/packwiz/packwiz-installer) before every launch. It reads `pack/pack.toml` and downloads only what changed. Mods come straight from CurseForge's CDN; Cobbled Up's own large files are served from the Cobbled Up server PC.

Maintainers: edit files under `pack/`, then run `packwiz refresh` inside `pack/` and push.
