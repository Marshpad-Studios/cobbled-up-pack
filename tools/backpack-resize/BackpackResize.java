import java.io.*;
import java.nio.ByteBuffer;
import java.nio.channels.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.nio.file.attribute.BasicFileAttributes;
import java.time.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;
import java.util.regex.*;
import java.util.zip.*;

/**
 * Cobbled Up: shrinks old, larger Sophisticated Backpacks to the sizes in the server config.
 *
 *   scan  <world> <config.toml> <outDir>   read only; writes the report
 *   apply <world> <config.toml> <outDir>   server must be stopped; keeps every original file it changes in outDir/originals
 *   undo  <world> <outDir>                 server must be stopped; puts those original files back
 *
 * Where the data is: the backpack ITEM carries its slot count (sophisticatedcore:number_of_inventory_slots) and an id;
 * its CONTENTS are in <world>/data/sophisticatedbackpacks.dat under that id. So every file of the world is searched for
 * backpack items, however deeply nested, and the contents are cut in that one file.
 */
public class BackpackResize {
    static final String MOD = "sophisticatedbackpacks:";
    static final String SLOTS = "sophisticatedcore:number_of_inventory_slots";
    static final String UUID_KEY = "sophisticatedcore:storage_uuid";
    static final String COLUMNS = "sophisticatedbackpacks:columns_taken";
    static final byte[] NEEDLE = SLOTS.getBytes(StandardCharsets.UTF_8);
    static final String CONTENTS = "data/sophisticatedbackpacks.dat";

    // ---------------------------------------------------------------- NBT (tag type kept with each value, key order kept)
    record Tag(byte type, Object v) {}
    static final class ListTag { byte elem; final ArrayList<Object> items = new ArrayList<>(); }
    static final class Compound { final LinkedHashMap<String, Tag> m = new LinkedHashMap<>();
        Tag get(String k) { return m.get(k); }
        Compound comp(String k) { Tag t = m.get(k); return t != null && t.v instanceof Compound c ? c : null; }
        ListTag list(String k) { Tag t = m.get(k); return t != null && t.v instanceof ListTag l ? l : null; }
        String str(String k) { Tag t = m.get(k); return t != null && t.v instanceof String s ? s : null; }
        Integer num(String k) { Tag t = m.get(k); return t != null && t.v instanceof Number n ? n.intValue() : null; }
        int[] ints(String k) { Tag t = m.get(k); return t != null && t.v instanceof int[] a ? a : null; }
        void putInt(String k, int v) { m.put(k, new Tag((byte) 3, v)); }
    }
    record Root(String name, Compound c) {}

    static Root read(byte[] raw) throws IOException {
        ByteArrayInputStream b = new ByteArrayInputStream(raw);
        DataInputStream in = new DataInputStream(b);
        byte t = in.readByte();
        if (t != 10) throw new IOException("root tag is " + t);
        Root r = new Root(in.readUTF(), (Compound) readValue(in, (byte) 10));
        if (b.available() != 0) throw new IOException(b.available() + " bytes after the end");
        return r;
    }
    static Object readValue(DataInputStream in, byte t) throws IOException {
        switch (t) {
            case 1: return in.readByte();
            case 2: return in.readShort();
            case 3: return in.readInt();
            case 4: return in.readLong();
            case 5: return in.readFloat();
            case 6: return in.readDouble();
            case 7: { byte[] a = new byte[in.readInt()]; in.readFully(a); return a; }
            case 8: return in.readUTF();
            case 9: { ListTag l = new ListTag(); l.elem = in.readByte(); int n = in.readInt();
                for (int i = 0; i < n; i++) l.items.add(readValue(in, l.elem)); return l; }
            case 10: { Compound c = new Compound(); byte k;
                while ((k = in.readByte()) != 0) { String name = in.readUTF(); c.m.put(name, new Tag(k, readValue(in, k))); } return c; }
            case 11: { int[] a = new int[in.readInt()]; for (int i = 0; i < a.length; i++) a[i] = in.readInt(); return a; }
            case 12: { long[] a = new long[in.readInt()]; for (int i = 0; i < a.length; i++) a[i] = in.readLong(); return a; }
            default: throw new IOException("tag type " + t);
        }
    }
    static byte[] write(Root r) throws IOException {
        ByteArrayOutputStream b = new ByteArrayOutputStream(1 << 16);
        DataOutputStream o = new DataOutputStream(b);
        o.writeByte(10); o.writeUTF(r.name); writeValue(o, (byte) 10, r.c); o.flush();
        return b.toByteArray();
    }
    static void writeValue(DataOutputStream o, byte t, Object v) throws IOException {
        switch (t) {
            case 1 -> o.writeByte((Byte) v);
            case 2 -> o.writeShort((Short) v);
            case 3 -> o.writeInt((Integer) v);
            case 4 -> o.writeLong((Long) v);
            case 5 -> o.writeInt(Float.floatToRawIntBits((Float) v));
            case 6 -> o.writeLong(Double.doubleToRawLongBits((Double) v));
            case 7 -> { o.writeInt(((byte[]) v).length); o.write((byte[]) v); }
            case 8 -> o.writeUTF((String) v);
            case 9 -> { ListTag l = (ListTag) v; o.writeByte(l.elem); o.writeInt(l.items.size()); for (Object x : l.items) writeValue(o, l.elem, x); }
            case 10 -> { for (var e : ((Compound) v).m.entrySet()) { o.writeByte(e.getValue().type); o.writeUTF(e.getKey()); writeValue(o, e.getValue().type, e.getValue().v); } o.writeByte(0); }
            case 11 -> { o.writeInt(((int[]) v).length); for (int x : (int[]) v) o.writeInt(x); }
            case 12 -> { o.writeInt(((long[]) v).length); for (long x : (long[]) v) o.writeLong(x); }
            default -> throw new IOException("tag type " + t);
        }
    }
    static String snbt(Object v) {
        if (v instanceof Byte b) return b + "b";
        if (v instanceof Short s) return s + "s";
        if (v instanceof Integer i) return i.toString();
        if (v instanceof Long l) return l + "L";
        if (v instanceof Float f) return f + "f";
        if (v instanceof Double d) return d + "d";
        if (v instanceof String s) return "\"" + s.replace("\\", "\\\\").replace("\"", "\\\"") + "\"";
        StringJoiner j;
        if (v instanceof byte[] a) { j = new StringJoiner(",", "[B;", "]"); for (byte x : a) j.add(x + "b"); return j.toString(); }
        if (v instanceof int[] a) { j = new StringJoiner(",", "[I;", "]"); for (int x : a) j.add("" + x); return j.toString(); }
        if (v instanceof long[] a) { j = new StringJoiner(",", "[L;", "]"); for (long x : a) j.add(x + "L"); return j.toString(); }
        if (v instanceof ListTag l) { j = new StringJoiner(",", "[", "]"); for (Object x : l.items) j.add(snbt(x)); return j.toString(); }
        j = new StringJoiner(",", "{", "}");
        for (var e : ((Compound) v).m.entrySet()) j.add(snbt(e.getKey()) + ":" + snbt(e.getValue().v));
        return j.toString();
    }

    // ---------------------------------------------------------------- finding backpack items
    static final Map<String, Integer> SIZES = new LinkedHashMap<>();
    static final Map<String, String> NAMES = new HashMap<>();

    static final class Bag { String item, where; UUID id; int slots, columns, target; UUID parent; }

    static int rows(int slots) { return slots <= 81 ? (slots + 8) / 9 : (slots + 11) / 12; }           // same as BackpackWrapper
    static int usable(int slots, int columns) { return slots - rows(slots) * columns; }

    static UUID uuid(int[] a) { return a == null || a.length != 4 ? null
            : new UUID(((long) a[0] << 32) | (a[1] & 0xffffffffL), ((long) a[2] << 32) | (a[3] & 0xffffffffL)); }

    /** An item stack compound of a backpack that already has a slot count on it. */
    static Bag asBag(Compound c, String where) {
        String id = c.str("id");
        if (id == null || !SIZES.containsKey(id)) return null;
        Compound comps = c.comp("components");
        if (comps == null || comps.num(SLOTS) == null) return null;
        Bag b = new Bag(); b.item = id; b.where = where; b.id = uuid(comps.ints(UUID_KEY)); b.slots = comps.num(SLOTS);
        Integer col = comps.num(COLUMNS); b.columns = col == null ? 0 : col;
        b.target = Math.min(b.slots, SIZES.get(id));
        return b;
    }
    /** Visits every backpack item in the tree. With change=true also writes the new slot count. Returns the number to shrink. */
    static int walk(Object v, String where, UUID parent, List<Bag> out, boolean change) {
        int n = 0;
        if (v instanceof Compound c) {
            Bag b = asBag(c, where);
            if (b != null) {
                b.parent = parent;
                out.add(b);
                if (b.slots > b.target) { n++; if (change) c.comp("components").putInt(SLOTS, b.target); }
            }
            String here = where;
            Integer x = c.num("x"), y = c.num("y"), z = c.num("z");
            if (x != null && y != null && z != null && c.str("id") != null) here = where + " block " + c.str("id") + " at " + x + " " + y + " " + z;
            else if (c.list("Pos") != null && c.str("id") != null && c.list("Pos").items.size() == 3)
                here = where + " entity " + c.str("id") + " at " + c.list("Pos").items.stream().map(p -> "" + (int) Math.floor(((Number) p).doubleValue())).reduce((p, q) -> p + " " + q).get();
            for (var e : c.m.entrySet()) if (e.getValue().type >= 9 && e.getValue().type <= 10) {
                String k = e.getKey();
                boolean label = k.equals("EnderItems") || k.equals("Inventory") || k.startsWith("accessories") || k.startsWith("trinkets") || k.equals("graves");
                n += walk(e.getValue().v, label ? here + " / " + k : here, parent, out, change);
            }
        } else if (v instanceof ListTag l && (l.elem == 9 || l.elem == 10)) for (Object o : l.items) n += walk(o, where, parent, out, change);
        return n;
    }
    static boolean contains(byte[] h, byte[] n) {
        outer: for (int i = 0, end = h.length - n.length; i <= end; i++) {
            if (h[i] != n[0]) continue;
            for (int j = 1; j < n.length; j++) if (h[i + j] != n[j]) continue outer;
            return true;
        }
        return false;
    }

    // ---------------------------------------------------------------- files
    static byte[] all(InputStream in) throws IOException { try (in) { return in.readAllBytes(); } }
    static byte[] inflate(int type, byte[] d, int off, int len) throws IOException {
        InputStream s = new ByteArrayInputStream(d, off, len);
        return switch (type) {
            case 1 -> all(new GZIPInputStream(s));
            case 2 -> all(new InflaterInputStream(s));
            case 3 -> all(s);
            default -> throw new IOException("chunk compression " + type + " is not supported");
        };
    }
    static byte[] deflate(int type, byte[] d) throws IOException {
        ByteArrayOutputStream b = new ByteArrayOutputStream();
        if (type == 1) try (var g = new GZIPOutputStream(b)) { g.write(d); }
        else if (type == 2) try (var g = new DeflaterOutputStream(b)) { g.write(d); }
        else b.write(d);
        return b.toByteArray();
    }
    static boolean gz(byte[] d) { return d.length > 2 && d[0] == 0x1f && d[1] == (byte) 0x8b; }

    static final AtomicLong chunks = new AtomicLong(), files = new AtomicLong();
    static final Queue<String> problems = new ConcurrentLinkedQueue<>();

    /** The files to write for one source file: relative path -> new bytes. Empty when nothing changes. */
    static Map<String, byte[]> region(Path world, Path f, List<Bag> out, boolean change) throws IOException {
        byte[] d = Files.readAllBytes(f);
        if (d.length == 0) return Map.of();
        String rel = rel(world, f);
        if (d.length < 8192) throw new IOException("region file shorter than its header");
        ByteBuffer h = ByteBuffer.wrap(d);
        Map<String, byte[]> res = new LinkedHashMap<>();
        Matcher m = Pattern.compile("r\\.(-?\\d+)\\.(-?\\d+)\\.mca").matcher(f.getFileName().toString());
        if (!m.matches()) throw new IOException("unexpected region file name");
        int rx = Integer.parseInt(m.group(1)), rz = Integer.parseInt(m.group(2));
        byte[][] payload = new byte[1024][];
        boolean changed = false;
        for (int i = 0; i < 1024; i++) {
            int loc = h.getInt(i * 4), sec = loc >>> 8, cnt = loc & 255;
            if (loc == 0) continue;
            int at = sec * 4096;
            if (sec < 2 || at + 5 > d.length) { problems.add(rel + " chunk " + i + ": points outside the file"); if (change) throw new IOException("damaged header"); continue; }
            int len = h.getInt(at), type = d[at + 4] & 255;
            if (len < 1 || at + 4 + len > d.length) { problems.add(rel + " chunk " + i + ": bad length"); if (change) throw new IOException("damaged chunk"); continue; }
            payload[i] = Arrays.copyOfRange(d, at + 4, at + 4 + len);
            chunks.incrementAndGet();
            int cx = rx * 32 + (i & 31), cz = rz * 32 + (i >> 5);
            Path ext = f.resolveSibling("c." + cx + "." + cz + ".mcc");
            boolean external = (type & 128) != 0;
            byte[] raw;
            try {
                if (external) { byte[] e = Files.readAllBytes(ext); raw = inflate(type & 127, e, 0, e.length); }
                else raw = inflate(type, d, at + 5, len - 1);
            } catch (IOException e) { problems.add(rel + " chunk " + cx + "," + cz + ": " + e); if (e.getMessage() != null && e.getMessage().contains("not supported")) throw e; continue; }
            if (!contains(raw, NEEDLE)) continue;
            Root r = read(raw);
            if (walk(r.c, dim(rel) + (rel.contains("entities/") ? " (entities)" : ""), null, out, change) > 0 && change) {
                byte[] packed = deflate(type & 127, write(r));
                changed = true;
                if ((packed.length + 5 + 4095) / 4096 > 255) { res.put(rel(world, ext), packed); payload[i] = new byte[]{(byte) ((type & 127) | 128)}; }
                else { payload[i] = new byte[packed.length + 1]; payload[i][0] = (byte) (type & 127); System.arraycopy(packed, 0, payload[i], 1, packed.length); }
            }
        }
        if (!changed) return Map.of();
        ByteArrayOutputStream body = new ByteArrayOutputStream(d.length);
        ByteBuffer head = ByteBuffer.allocate(8192);
        int sector = 2;
        for (int i = 0; i < 1024; i++) {
            head.putInt(4096 + i * 4, h.getInt(4096 + i * 4));
            if (payload[i] == null) continue;
            int total = payload[i].length + 4, n = (total + 4095) / 4096;
            head.putInt(i * 4, (sector << 8) | n);
            body.write(ByteBuffer.allocate(4).putInt(payload[i].length).array()); body.write(payload[i]); body.write(new byte[n * 4096 - total]);
            sector += n;
        }
        byte[] fin = new byte[8192 + body.size()];
        System.arraycopy(head.array(), 0, fin, 0, 8192); System.arraycopy(body.toByteArray(), 0, fin, 8192, body.size());
        res.put(rel, fin);
        return res;
    }
    static String rel(Path world, Path f) { return world.relativize(f).toString().replace('\\', '/'); }
    static String dim(String rel) {
        if (rel.startsWith("DIM-1/")) return "Nether"; if (rel.startsWith("DIM1/")) return "End";
        if (rel.startsWith("dimensions/")) { String[] p = rel.split("/"); return p[1] + ":" + String.join("/", Arrays.copyOfRange(p, 2, p.length - 2)); }
        return "Overworld";
    }
    static Map<String, byte[]> dat(Path world, Path f, List<Bag> out, boolean change) throws IOException {
        byte[] d = Files.readAllBytes(f);
        boolean z = gz(d);
        byte[] raw = z ? inflate(1, d, 0, d.length) : d;
        if (!contains(raw, NEEDLE)) return Map.of();
        String rel = rel(world, f), where = rel;
        Matcher m = Pattern.compile("([0-9a-f]{8}-[0-9a-f-]{27})").matcher(rel);
        if (m.find()) where = "player " + NAMES.getOrDefault(m.group(1), m.group(1)) + (rel.startsWith("playerdata/") ? "" : " " + rel) + (rel.endsWith(".dat_old") ? " (old copy)" : "");
        Root r = read(raw);
        int n = walk(r.c, where, null, out, change);
        if (n == 0 || !change) return Map.of();
        byte[] w = write(r);
        return Map.of(rel, z ? deflate(1, w) : w);
    }

    // ---------------------------------------------------------------- contents
    record Lost(UUID bag, int slot, Compound item) {}
    static int count(Compound i) { Integer c = i.num("count"); return c == null ? 1 : c; }

    static void trimSettings(Compound contents, int keep) {
        Compound s = contents.comp("settings");
        if (s == null) return;
        Compound ns = s.comp("no_sort"), mem = s.comp("memory"), disp = s.comp("item_display");
        if (ns != null && ns.ints("selectedSlots") != null)
            ns.m.put("selectedSlots", new Tag((byte) 11, Arrays.stream(ns.ints("selectedSlots")).filter(i -> i < keep).toArray()));
        if (mem != null) for (String k : new String[]{"slotFilterItems", "slotFilterStacks"}) if (mem.comp(k) != null) mem.comp(k).m.keySet().removeIf(i -> Integer.parseInt(i) >= keep);
        if (disp != null) {
            if (disp.ints("slots") != null) disp.m.put("slots", new Tag((byte) 11, Arrays.stream(disp.ints("slots")).filter(i -> i < keep).toArray()));
            if (disp.comp("rotations") != null) disp.comp("rotations").m.keySet().removeIf(i -> Integer.parseInt(i) >= keep);
        }
    }

    public static void main(String[] a) throws Exception {
        if (a.length == 3 && a[0].equals("undo")) { undo(Path.of(a[1]), Path.of(a[2])); return; }
        if (a.length != 4 || !(a[0].equals("scan") || a[0].equals("apply"))) { System.err.println("scan|apply <world> <config.toml> <outDir>   or   undo <world> <outDir>"); System.exit(2); }
        boolean apply = a[0].equals("apply");
        Path world = Path.of(a[1]).toAbsolutePath().normalize(), out = Path.of(a[3]).toAbsolutePath().normalize();
        if (out.startsWith(world)) throw new IOException("the output folder must be outside the world");
        if (!Files.exists(world.resolve("level.dat"))) throw new IOException("no level.dat in " + world);
        Path orig = out.resolve("originals"), staged = out.resolve("staged");
        if (Files.exists(orig) || Files.exists(out.resolve("report.txt"))) throw new IOException(out + " already holds a run; use a new folder");
        Files.createDirectories(out);
        config(Path.of(a[2]));
        names(world);
        FileLock lock = apply ? lock(world) : null;
        long t0 = System.currentTimeMillis();

        // 1. every file except the contents file
        List<Path> todo = new ArrayList<>(), text = new ArrayList<>();
        Files.walkFileTree(world, new SimpleFileVisitor<>() {
            @Override public FileVisitResult visitFile(Path f, BasicFileAttributes at) {
                String n = f.getFileName().toString();
                if (n.endsWith(".mca") || n.endsWith(".dat") || n.endsWith(".dat_old") || n.endsWith(".nbt")) todo.add(f);
                else if (!n.endsWith(".mcc") && !n.equals("session.lock")) text.add(f);
                return FileVisitResult.CONTINUE;
            }
        });
        Path contentsFile = world.resolve(CONTENTS);
        List<Bag> bags = Collections.synchronizedList(new ArrayList<>());
        Map<String, String> changedFiles = new ConcurrentSkipListMap<>();
        Queue<Exception> fatal = new ConcurrentLinkedQueue<>();
        ExecutorService ex = Executors.newFixedThreadPool(Math.max(1, Math.min(4, Runtime.getRuntime().availableProcessors() - 1)));
        for (Path f : todo) {
            if (f.equals(contentsFile)) continue;
            ex.execute(() -> {
                try {
                    List<Bag> local = new ArrayList<>();
                    Map<String, byte[]> w = f.toString().endsWith(".mca") ? region(world, f, local, apply) : dat(world, f, local, apply);
                    bags.addAll(local);
                    for (var e : w.entrySet()) stage(staged, e.getKey(), e.getValue(), changedFiles);
                    files.incrementAndGet();
                } catch (Exception | OutOfMemoryError e) {
                    problems.add(rel(world, f) + ": " + e);
                    if (!f.toString().endsWith(".nbt")) fatal.add(new IOException(rel(world, f) + ": " + e));
                }
            });
        }
        ex.shutdown(); ex.awaitTermination(6, TimeUnit.HOURS);
        for (Path f : text) { byte[] d = Files.readAllBytes(f); if (contains(gz(d) ? inflate(1, d, 0, d.length) : d, NEEDLE)) problems.add(rel(world, f) + ": mentions a backpack but is a file type this tool does not change"); }

        // 2. the contents file: backpacks inside backpacks, then the cut
        Root cr = null;
        Map<UUID, Compound> contents = new LinkedHashMap<>();
        Map<UUID, Compound> log = new HashMap<>();
        if (Files.exists(contentsFile)) {
            cr = read(inflate(1, Files.readAllBytes(contentsFile), 0, (int) Files.size(contentsFile)));
            Compound data = cr.c.comp("data");
            for (Object o : data.list("backpackContents").items) contents.put(uuid(((Compound) o).ints("uuid")), ((Compound) o).comp("contents"));
            if (data.list("accessLogRecords") != null) for (Object o : data.list("accessLogRecords").items) log.put(uuid(((Compound) o).ints("backpackUuid")), (Compound) o);
            for (var e : contents.entrySet()) { List<Bag> local = new ArrayList<>(); walk(e.getValue(), "inside backpack " + e.getKey(), e.getKey(), local, apply); bags.addAll(local); }
        }
        Map<UUID, List<Bag>> byId = new LinkedHashMap<>();
        for (Bag b : bags) if (b.id != null) byId.computeIfAbsent(b.id, k -> new ArrayList<>()).add(b);
        Map<UUID, List<Lost>> lost = new LinkedHashMap<>();
        for (var e : byId.entrySet()) {
            Compound c = contents.get(e.getKey());
            // the same id can be on several copies (grave history keeps one): cut only what no copy can still show
            int keep = e.getValue().stream().mapToInt(b -> usable(b.target, b.columns)).max().getAsInt();
            boolean shrinks = e.getValue().stream().anyMatch(b -> b.slots > b.target);
            if (c == null || !shrinks || c.comp("inventory") == null) continue;
            Compound inv = c.comp("inventory");
            List<Lost> gone = new ArrayList<>();
            ListTag items = inv.list("Items");
            if (items != null) for (Object o : items.items) { Compound it = (Compound) o; if (it.num("Slot") >= keep) gone.add(new Lost(e.getKey(), it.num("Slot"), it)); }
            if (!gone.isEmpty()) lost.put(e.getKey(), gone);
            if (apply) {
                if (items != null) { items.items.removeIf(o -> ((Compound) o).num("Slot") >= keep); }
                inv.putInt("Size", keep);
                trimSettings(c, keep);
            }
        }
        if (apply && cr != null) stage(staged, CONTENTS, deflate(1, write(cr)), changedFiles);

        report(out, apply, bags, byId, contents, log, lost, changedFiles.keySet(), System.currentTimeMillis() - t0);
        if (!fatal.isEmpty()) { System.err.println("STOPPED, the world was NOT changed: " + fatal.size() + " file(s) could not be read. See problems.txt"); System.exit(1); }

        // 3. swap: keep the original, then move the new file in
        if (apply) {
            for (String r : changedFiles.keySet()) {
                Path live = world.resolve(r), keep = orig.resolve(r);
                Files.createDirectories(keep.getParent());
                if (Files.exists(live)) Files.copy(live, keep, StandardCopyOption.COPY_ATTRIBUTES);
                else Files.writeString(orig.resolve("NEW_FILES.txt"), r + "\n", StandardOpenOption.CREATE, StandardOpenOption.APPEND);
            }
            int done = 0;
            try { for (String r : changedFiles.keySet()) { Files.move(staged.resolve(r), world.resolve(r), StandardCopyOption.REPLACE_EXISTING); done++; } }
            catch (IOException e) { System.err.println("Swap failed after " + done + " files (" + e + "); putting the originals back"); restore(world, orig); System.exit(1); }
            lock.release();
        }
        System.out.println((apply ? "APPLIED" : "SCAN ONLY") + ": see " + out.resolve("report.txt"));
        System.out.print(Files.readString(out.resolve("summary.txt")));
    }
    static void stage(Path staged, String rel, byte[] d, Map<String, String> changed) throws IOException {
        Path p = staged.resolve(rel); Files.createDirectories(p.getParent()); Files.write(p, d); changed.put(rel, "");
    }
    static FileLock lock(Path world) throws IOException {
        FileChannel c = FileChannel.open(world.resolve("session.lock"), StandardOpenOption.CREATE, StandardOpenOption.WRITE);
        FileLock l; try { l = c.tryLock(); } catch (IOException e) { l = null; }
        if (l == null) throw new IOException("the world is in use: stop the server first");
        return l;
    }
    static void restore(Path world, Path orig) throws IOException {
        try (var s = Files.walk(orig)) { for (Path p : (Iterable<Path>) s.filter(Files::isRegularFile)::iterator) {
            String r = rel(orig, p); if (r.equals("NEW_FILES.txt")) continue;
            Files.copy(p, world.resolve(r), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.COPY_ATTRIBUTES); } }
        Path nf = orig.resolve("NEW_FILES.txt");
        if (Files.exists(nf)) for (String r : Files.readAllLines(nf)) Files.deleteIfExists(world.resolve(r));
    }
    static void undo(Path world, Path out) throws IOException {
        world = world.toAbsolutePath().normalize();
        FileLock l = lock(world); restore(world, out.toAbsolutePath().resolve("originals")); l.release();
        System.out.println("UNDONE: original files are back");
    }
    static void config(Path toml) throws IOException {
        String cur = null;
        for (String line : Files.readAllLines(toml)) {
            Matcher s = Pattern.compile("^\\s*\\[server\\.(\\w+)Backpack]").matcher(line), n = Pattern.compile("^\\s*inventorySlotCount\\s*=\\s*(\\d+)").matcher(line);
            if (s.find()) cur = s.group(1).equals("leather") ? "backpack" : s.group(1) + "_backpack";
            else if (line.trim().startsWith("[")) cur = null;
            else if (n.find() && cur != null) SIZES.put(MOD + cur, Integer.parseInt(n.group(1)));
        }
        if (SIZES.size() != 6) throw new IOException("expected 6 backpack sizes in " + toml + ", found " + SIZES);
    }
    static void names(Path world) {
        for (Path p : new Path[]{world.resolveSibling("usercache.json"), world.resolve("usercache.json")}) try {
            Matcher m = Pattern.compile("\\{[^}]*}").matcher(Files.readString(p));
            while (m.find()) { Matcher n = Pattern.compile("\"name\"\\s*:\\s*\"([^\"]+)\"").matcher(m.group()), u = Pattern.compile("\"uuid\"\\s*:\\s*\"([^\"]+)\"").matcher(m.group()); if (n.find() && u.find()) NAMES.put(u.group(1), n.group(1)); }
        } catch (IOException ignored) {}
    }

    // ---------------------------------------------------------------- report
    static List<String> give(Compound it) {
        StringBuilder s = new StringBuilder(it.str("id"));
        Compound c = it.comp("components");
        if (c != null && !c.m.isEmpty()) { StringJoiner j = new StringJoiner(",", "[", "]"); for (var e : c.m.entrySet()) j.add(e.getKey().startsWith("!") ? e.getKey() : e.getKey() + "=" + snbt(e.getValue().v)); s.append(j); }
        List<String> r = new ArrayList<>();
        for (int n = count(it); n > 0; n -= 64) r.add("give <player> " + s + " " + Math.min(64, n));
        return r;
    }
    static void report(Path out, boolean apply, List<Bag> bags, Map<UUID, List<Bag>> byId, Map<UUID, Compound> contents, Map<UUID, Compound> log, Map<UUID, List<Lost>> lost, Set<String> changed, long ms) throws IOException {
        long old = bags.stream().filter(b -> b.slots > b.target).count(), stacks = lost.values().stream().mapToLong(List::size).sum(), items = lost.values().stream().flatMap(List::stream).mapToLong(l -> count(l.item)).sum();
        long oldIds = byId.values().stream().filter(l -> l.stream().anyMatch(b -> b.slots > b.target)).count();
        List<UUID> unseen = contents.keySet().stream().filter(u -> !byId.containsKey(u)).toList();
        long unseenItems = unseen.stream().filter(u -> !itemsOf(contents.get(u)).isEmpty()).count();
        StringBuilder s = new StringBuilder();
        s.append("sizes: ").append(SIZES).append("\nfiles read: ").append(files).append(", chunks: ").append(chunks).append(", seconds: ").append(ms / 1000)
         .append("\nbackpack items found: ").append(bags.size()).append(", old size: ").append(old).append(" (").append(oldIds).append(" different backpacks)")
         .append("\nbackpacks with items in the extra slots: ").append(lost.size()).append(" (").append(stacks).append(" stacks, ").append(items).append(" items)")
         .append("\nstored contents with no backpack item anywhere: ").append(unseen.size()).append(", of those with items: ").append(unseenItems)
         .append("\nworld files ").append(apply ? "changed: " : "that would change: not counted in a scan ").append(apply ? changed.size() : "").append("\nproblems: ").append(problems.size()).append("\n");
        Files.writeString(out.resolve("summary.txt"), s);
        Files.write(out.resolve("problems.txt"), problems);

        StringBuilder r = new StringBuilder(s).append("\n=== OLD BACKPACKS ===\n");
        List<Bag> sorted = new ArrayList<>(bags); sorted.sort(Comparator.comparing((Bag b) -> b.where));
        for (Bag b : sorted) if (b.slots > b.target) {
            List<Lost> l = b.id == null ? List.of() : lost.getOrDefault(b.id, List.of());
            r.append(b.item).append("  ").append(b.slots).append(" -> ").append(b.target).append(b.columns > 0 ? " (" + b.columns + " columns used by upgrades: " + usable(b.slots, b.columns) + " -> " + usable(b.target, b.columns) + ")" : "")
             .append("  | ").append(b.where).append("  | last opened by ").append(who(log, b.id)).append("  | extra-slot stacks: ").append(l.size()).append("  | id ").append(b.id).append('\n');
        }
        r.append("\n=== CONTENTS WITH NO BACKPACK ITEM (left alone) ===\n");
        for (UUID u : unseen) if (!itemsOf(contents.get(u)).isEmpty()) r.append(u).append("  last opened by ").append(who(log, u)).append(", ").append(log.containsKey(u) ? log.get(u).str("backpackItemRegistryName") : "?").append(", stacks ").append(itemsOf(contents.get(u)).size()).append('\n');
        Files.writeString(out.resolve("report.txt"), r);

        StringBuilder g = new StringBuilder("# Items in the extra slots, by backpack. Each line can be given back with the command (put the player's name in).\n");
        for (var e : lost.entrySet()) {
            g.append("\n## ").append(who(log, e.getKey())).append(" | ").append(byId.get(e.getKey()).get(0).item).append(" | ").append(byId.get(e.getKey()).get(0).where).append(" | id ").append(e.getKey()).append('\n');
            for (Lost l : e.getValue()) lostLines(g, l.item, "slot " + (l.slot + 1), contents, 0);
        }
        Files.writeString(out.resolve("removed_items.txt"), g);
    }
    static void lostLines(StringBuilder g, Compound it, String slot, Map<UUID, Compound> contents, int depth) {
        g.append("  ".repeat(depth)).append(slot).append(": ").append(count(it)).append(" x ").append(it.str("id")).append('\n');
        for (String c : give(it)) g.append("  ".repeat(depth)).append("    ").append(c).append('\n');
        Compound comps = it.comp("components");
        UUID in = comps == null ? null : uuid(comps.ints(UUID_KEY));
        if (in != null && contents.containsKey(in) && depth < 8) for (Compound x : itemsOf(contents.get(in))) lostLines(g, x, "inside it, slot " + (x.num("Slot") + 1), contents, depth + 1);
    }
    static List<Compound> itemsOf(Compound contents) {
        Compound inv = contents.comp("inventory"); ListTag l = inv == null ? null : inv.list("Items");
        return l == null ? List.of() : l.items.stream().map(o -> (Compound) o).toList();
    }
    static String who(Map<UUID, Compound> log, UUID id) { Compound c = id == null ? null : log.get(id); return c == null ? "(unknown)" : c.str("playerName"); }
}
