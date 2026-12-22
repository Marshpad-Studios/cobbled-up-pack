# Backpack resize (one time, 11:59 PM ET on Dec 22 2026)

Turns old, larger Sophisticated Backpacks into the sizes in `sophisticatedbackpacks-server.toml`. Items in the slots
that no longer exist are removed and written to a list. Not part of the pack: players never download this.

    java -jar BackpackResize.jar scan  <world> <config.toml> <outDir>    read only, writes report.txt and removed_items.txt
    java -jar BackpackResize.jar apply <world> <config.toml> <outDir>    server stopped; originals of changed files go to outDir/originals
    java -jar BackpackResize.jar undo  <world> <outDir>                  server stopped; puts those originals back

- `apply` refuses to run while the server has the world open, and changes nothing if any file can't be read.
- `undo` puts whole files back, so use it only before players have been on again. After that, give items back with
  the commands in `removed_items.txt`.
- It searches every region, entity and .dat file, so it covers inventories (offline players too), ender chests, the back
  slot, placed backpacks, chests and other containers, graves, dropped items, and backpacks inside backpacks.
