const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Config = struct {
    shell: ?[]const u8,
    commands: std.ArrayList(Entry),

    pub const Entry = struct {
        dir: []const u8,
        name: []const u8,
        command: []const u8,
    };
};

pub const AddError = error{EntryExists};
pub const RemoveError = error{NameNotFound};

// NOTE: names and commands point into `content`, caller must keep it alive. Dirs are allocated.
pub fn parse(content: []const u8, home: []const u8, gpa: Allocator) !Config {
    var shell: ?[]const u8 = null;
    var commands: std.ArrayList(Config.Entry) = .empty;
    var dir: ?[]const u8 = null;

    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        const t = std.mem.trim(u8, line, " \t\r");
        if (t.len == 0 or t[0] == '#') continue;

        if (headerPath(t)) |raw| {
            dir = try expandDir(raw, home, gpa);
            continue;
        }

        const eq = std.mem.indexOfScalar(u8, t, '=') orelse continue;
        const key = std.mem.trim(u8, t[0..eq], " \t");
        const val = std.mem.trim(u8, t[eq + 1 ..], " \t");

        if (dir) |d| {
            // NOTE: commands are kept verbatim, quotes are shell syntax
            try commands.append(gpa, .{ .dir = d, .name = key, .command = val });
        } else if (std.mem.eql(u8, key, "shell")) {
            shell = unquote(val);
        }
    }

    return .{ .shell = shell, .commands = commands };
}

fn headerPath(trimmed: []const u8) ?[]const u8 {
    if (trimmed.len < 2 or trimmed[0] != '[' or trimmed[trimmed.len - 1] != ']') return null;
    return unquote(std.mem.trim(u8, trimmed[1 .. trimmed.len - 1], " \t"));
}

fn unquote(val: []const u8) []const u8 {
    if (val.len >= 2 and val[0] == '"' and val[val.len - 1] == '"') return val[1 .. val.len - 1];
    return val;
}

fn entryKey(trimmed: []const u8) ?[]const u8 {
    const eq = std.mem.indexOfScalar(u8, trimmed, '=') orelse return null;
    return std.mem.trim(u8, trimmed[0..eq], " \t");
}

pub fn expandHome(raw: []const u8, home: []const u8, gpa: Allocator) ![]u8 {
    if (std.mem.startsWith(u8, raw, "~/")) {
        return std.fmt.allocPrint(gpa, "{s}/{s}", .{ home, raw[2..] });
    }
    if (std.mem.eql(u8, raw, "~")) return gpa.dupe(u8, home);
    return gpa.dupe(u8, raw);
}

fn expandDir(raw: []const u8, home: []const u8, gpa: Allocator) ![]u8 {
    const expanded = try expandHome(raw, home, gpa);
    var len = expanded.len;
    while (len > 1 and expanded[len - 1] == '/') len -= 1;
    return expanded[0..len];
}

/// Finds `name` registered in `cwd` or the nearest parent directory that has it.
pub fn resolve(cfg: Config, cwd: []const u8, name: []const u8) ?Config.Entry {
    var dir: ?[]const u8 = cwd;
    while (dir) |d| : (dir = std.fs.path.dirname(d)) {
        for (cfg.commands.items) |entry| {
            if (std.mem.eql(u8, entry.dir, d) and std.mem.eql(u8, entry.name, name)) return entry;
        }
    }
    return null;
}

/// Commands reachable from `cwd`, nearest directory first. A name defined in a nearer
/// directory shadows the same name in its parents.
pub fn visible(cfg: Config, cwd: []const u8, gpa: Allocator) ![]Config.Entry {
    var out: std.ArrayList(Config.Entry) = .empty;
    var dir: ?[]const u8 = cwd;
    while (dir) |d| : (dir = std.fs.path.dirname(d)) {
        next: for (cfg.commands.items) |entry| {
            if (!std.mem.eql(u8, entry.dir, d)) continue;
            for (out.items) |seen| {
                if (std.mem.eql(u8, seen.name, entry.name)) continue :next;
            }
            try out.append(gpa, entry);
        }
    }
    return out.toOwnedSlice(gpa);
}

/// Quotes `arg` so every common shell (sh, bash, zsh, fish) reads it back as one word.
pub fn shellQuote(arg: []const u8, gpa: Allocator) ![]u8 {
    const safe = arg.len > 0 and for (arg) |c| {
        if (!std.ascii.isAlphanumeric(c) and std.mem.indexOfScalar(u8, "_-./=:,@%+", c) == null) break false;
    } else true;
    if (safe) return gpa.dupe(u8, arg);

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.append(gpa, '\'');
    for (arg) |c| {
        if (c == '\'') try out.appendSlice(gpa, "'\\''") else try out.append(gpa, c);
    }
    try out.append(gpa, '\'');
    return out.toOwnedSlice(gpa);
}

/// Builds the string passed to `shell -c`: the command followed by the quoted extra args.
pub fn buildCommandLine(command: []const u8, extra: []const []const u8, gpa: Allocator) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, command);
    for (extra) |arg| {
        const quoted = try shellQuote(arg, gpa);
        defer gpa.free(quoted);
        try out.append(gpa, ' ');
        try out.appendSlice(gpa, quoted);
    }
    return out.toOwnedSlice(gpa);
}

fn splitLines(content: []const u8, gpa: Allocator) !std.ArrayList([]const u8) {
    var lines: std.ArrayList([]const u8) = .empty;
    if (content.len == 0) return lines;
    const stripped = if (content[content.len - 1] == '\n') content[0 .. content.len - 1] else content;
    var it = std.mem.splitScalar(u8, stripped, '\n');
    while (it.next()) |line| try lines.append(gpa, line);
    return lines;
}

fn joinLines(lines: []const []const u8, gpa: Allocator) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    for (lines) |line| {
        try out.appendSlice(gpa, line);
        try out.append(gpa, '\n');
    }
    return out.toOwnedSlice(gpa);
}

fn isBlank(line: []const u8) bool {
    return std.mem.trim(u8, line, " \t\r").len == 0;
}

// NOTE: returned memory and intermediate allocations should live in an arena.
pub fn addEntry(content: []const u8, dir: []const u8, name: []const u8, command: []const u8, replace: bool, home: []const u8, gpa: Allocator) (AddError || Allocator.Error)![]u8 {
    var lines = try splitLines(content, gpa);
    const new_line = try std.fmt.allocPrint(gpa, "{s} = {s}", .{ name, command });

    var in_target = false;
    var insert_at: ?usize = null;
    for (lines.items, 0..) |line, i| {
        const t = std.mem.trim(u8, line, " \t\r");
        if (headerPath(t)) |raw| {
            in_target = std.mem.eql(u8, try expandDir(raw, home, gpa), dir);
            if (in_target) insert_at = i + 1;
            continue;
        }
        if (!in_target or t.len == 0) continue;
        insert_at = i + 1;
        if (t[0] == '#') continue;
        const key = entryKey(t) orelse continue;
        if (std.mem.eql(u8, key, name)) {
            if (!replace) return error.EntryExists;
            lines.items[i] = new_line;
            return joinLines(lines.items, gpa);
        }
    }

    if (insert_at) |at| {
        try lines.insert(gpa, at, new_line);
    } else {
        if (lines.items.len > 0 and !isBlank(lines.items[lines.items.len - 1])) try lines.append(gpa, "");
        try lines.append(gpa, try std.fmt.allocPrint(gpa, "[{s}]", .{dir}));
        try lines.append(gpa, new_line);
    }
    return joinLines(lines.items, gpa);
}

/// Removes `name` from the `dir` section. A section left without lines is removed too.
// NOTE: returned memory and intermediate allocations should live in an arena.
pub fn removeEntry(content: []const u8, dir: []const u8, name: []const u8, home: []const u8, gpa: Allocator) (RemoveError || Allocator.Error)![]u8 {
    var lines = try splitLines(content, gpa);

    var header: ?usize = null;
    var found: ?struct { header: usize, line: usize } = null;
    for (lines.items, 0..) |line, i| {
        const t = std.mem.trim(u8, line, " \t\r");
        if (headerPath(t)) |raw| {
            header = if (std.mem.eql(u8, try expandDir(raw, home, gpa), dir)) i else null;
            continue;
        }
        const h = header orelse continue;
        if (t.len == 0 or t[0] == '#') continue;
        const key = entryKey(t) orelse continue;
        if (std.mem.eql(u8, key, name)) {
            found = .{ .header = h, .line = i };
            break;
        }
    }
    const hit = found orelse return error.NameNotFound;
    _ = lines.orderedRemove(hit.line);

    var end = hit.header + 1;
    var empty = true;
    while (end < lines.items.len) : (end += 1) {
        const t = std.mem.trim(u8, lines.items[end], " \t\r");
        if (headerPath(t) != null) break;
        if (t.len > 0) empty = false;
    }
    if (empty) {
        var start = hit.header;
        // The last section takes its leading blank lines with it.
        if (end == lines.items.len) {
            while (start > 0 and isBlank(lines.items[start - 1])) start -= 1;
        }
        lines.replaceRangeAssumeCapacity(start, end - start, &.{});
    }
    return joinLines(lines.items, gpa);
}

test "parse: shell and sections" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const content =
        \\shell = "bash"
        \\
        \\[/home/user/app]
        \\run = npm run start
        \\run-tests = npm run test
        \\
        \\[~/lib/]
        \\build = make && ./a.out "x = 1"
    ;
    const cfg = try parse(content, "/home/user", arena.allocator());

    try std.testing.expectEqualStrings("bash", cfg.shell.?);
    try std.testing.expectEqual(3, cfg.commands.items.len);
    try std.testing.expectEqualStrings("/home/user/app", cfg.commands.items[0].dir);
    try std.testing.expectEqualStrings("run", cfg.commands.items[0].name);
    try std.testing.expectEqualStrings("npm run start", cfg.commands.items[0].command);
    try std.testing.expectEqualStrings("run-tests", cfg.commands.items[1].name);
    try std.testing.expectEqualStrings("/home/user/lib", cfg.commands.items[2].dir);
    try std.testing.expectEqualStrings("make && ./a.out \"x = 1\"", cfg.commands.items[2].command);
}

test "parse: shell inside a section is a command" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const cfg = try parse("[/app]\nshell = nix develop\n", "/home/user", arena.allocator());
    try std.testing.expectEqual(null, cfg.shell);
    try std.testing.expectEqualStrings("shell", cfg.commands.items[0].name);
}

test "parse: comments and blank lines are ignored" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const content =
        \\# comment
        \\
        \\[/app]
        \\# run = old
        \\run = new
    ;
    const cfg = try parse(content, "/home/user", arena.allocator());
    try std.testing.expectEqual(1, cfg.commands.items.len);
    try std.testing.expectEqualStrings("new", cfg.commands.items[0].command);
}

test "resolve: nearest directory wins" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const content =
        \\[/code]
        \\run = outer
        \\lint = outer lint
        \\[/code/app]
        \\run = inner
    ;
    const cfg = try parse(content, "/home/user", arena.allocator());

    try std.testing.expectEqualStrings("inner", resolve(cfg, "/code/app/src", "run").?.command);
    try std.testing.expectEqualStrings("outer lint", resolve(cfg, "/code/app/src", "lint").?.command);
    try std.testing.expectEqualStrings("/code", resolve(cfg, "/code/app", "lint").?.dir);
    try std.testing.expectEqualStrings("outer", resolve(cfg, "/code", "run").?.command);
    try std.testing.expect(resolve(cfg, "/other", "run") == null);
    try std.testing.expect(resolve(cfg, "/codex", "run") == null);
}

test "resolve: root section" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const cfg = try parse("[/]\nup = uptime\n", "/home/user", arena.allocator());
    try std.testing.expectEqualStrings("uptime", resolve(cfg, "/a/b", "up").?.command);
}

test "visible: nearest first, shadowed names hidden" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const content =
        \\[/code]
        \\run = outer
        \\lint = outer lint
        \\[/code/app]
        \\run = inner
        \\[/elsewhere]
        \\x = y
    ;
    const cfg = try parse(content, "/home/user", arena.allocator());
    const entries = try visible(cfg, "/code/app", arena.allocator());

    try std.testing.expectEqual(2, entries.len);
    try std.testing.expectEqualStrings("inner", entries[0].command);
    try std.testing.expectEqualStrings("lint", entries[1].name);
}

test "shellQuote: safe and unsafe args" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("--watch=true", try shellQuote("--watch=true", a));
    try std.testing.expectEqualStrings("''", try shellQuote("", a));
    try std.testing.expectEqualStrings("'a b'", try shellQuote("a b", a));
    try std.testing.expectEqualStrings("'it'\\''s'", try shellQuote("it's", a));
    try std.testing.expectEqualStrings("'$HOME'", try shellQuote("$HOME", a));
}

test "buildCommandLine: appends quoted args" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("npm test", try buildCommandLine("npm test", &.{}, a));
    try std.testing.expectEqualStrings("npm test -- 'a b'", try buildCommandLine("npm test", &.{ "--", "a b" }, a));
}

test "addEntry: empty file" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const result = try addEntry("", "/app", "run", "npm start", false, "/home/user", arena.allocator());
    try std.testing.expectEqualStrings("[/app]\nrun = npm start\n", result);
}

test "addEntry: new section after existing content" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const content =
        \\shell = bash
        \\
        \\[/lib]
        \\build = make
        \\
    ;
    const result = try addEntry(content, "/app", "run", "npm start", false, "/home/user", arena.allocator());
    try std.testing.expectEqualStrings(
        \\shell = bash
        \\
        \\[/lib]
        \\build = make
        \\
        \\[/app]
        \\run = npm start
        \\
    , result);
}

test "addEntry: appends to existing section before blank line" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const content =
        \\[~/app]
        \\run = npm start
        \\
        \\[/lib]
        \\build = make
        \\
    ;
    const result = try addEntry(content, "/home/user/app", "test", "npm test", false, "/home/user", arena.allocator());
    try std.testing.expectEqualStrings(
        \\[~/app]
        \\run = npm start
        \\test = npm test
        \\
        \\[/lib]
        \\build = make
        \\
    , result);
}

test "addEntry: duplicate errors unless replace" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const content = "[/app]\nrun = npm start\ntest = npm test\n";
    try std.testing.expectError(error.EntryExists, addEntry(content, "/app", "run", "x", false, "/home/user", arena.allocator()));

    const result = try addEntry(content, "/app", "run", "pnpm dev", true, "/home/user", arena.allocator());
    try std.testing.expectEqualStrings("[/app]\nrun = pnpm dev\ntest = npm test\n", result);
}

test "addEntry: same name in another directory is not a duplicate" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const result = try addEntry("[/lib]\nrun = make\n", "/app", "run", "npm start", false, "/home/user", arena.allocator());
    try std.testing.expectEqualStrings("[/lib]\nrun = make\n\n[/app]\nrun = npm start\n", result);
}

test "removeEntry: keeps section with remaining entries" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const content = "[/app]\nrun = npm start\ntest = npm test\n";
    const result = try removeEntry(content, "/app", "run", "/home/user", arena.allocator());
    try std.testing.expectEqualStrings("[/app]\ntest = npm test\n", result);
}

test "removeEntry: drops emptied section in the middle" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const content =
        \\[/a]
        \\x = 1
        \\
        \\[/app]
        \\run = npm start
        \\
        \\[/b]
        \\y = 2
        \\
    ;
    const result = try removeEntry(content, "/app", "run", "/home/user", arena.allocator());
    try std.testing.expectEqualStrings("[/a]\nx = 1\n\n[/b]\ny = 2\n", result);
}

test "removeEntry: drops emptied last section and its leading blank" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const content = "shell = bash\n\n[/app]\nrun = npm start\n";
    const result = try removeEntry(content, "/app", "run", "/home/user", arena.allocator());
    try std.testing.expectEqualStrings("shell = bash\n", result);
}

test "removeEntry: only removes from the given directory" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const content = "[/lib]\nrun = make\n\n[~/app]\nrun = npm start\n";
    const result = try removeEntry(content, "/home/user/app", "run", "/home/user", arena.allocator());
    try std.testing.expectEqualStrings("[/lib]\nrun = make\n", result);
    try std.testing.expectError(error.NameNotFound, removeEntry(content, "/other", "run", "/home/user", arena.allocator()));
}
