const std = @import("std");
const config = @import("config.zig");
const picker = @import("picker.zig");

const reserved = [_][]const u8{ "add", "rm", "list", "completions" };

fn isReserved(name: []const u8) bool {
    for (reserved) |r| {
        if (std.mem.eql(u8, name, r)) return true;
    }
    return false;
}

fn validName(name: []const u8) bool {
    if (name.len == 0 or name[0] == '-' or name[0] == '[' or name[0] == '#') return false;
    for (name) |c| {
        if (c == '=' or std.ascii.isWhitespace(c)) return false;
    }
    return true;
}

fn resolveShell(config_shell: ?[]const u8, env_shell: ?[]const u8) []const u8 {
    return config_shell orelse env_shell orelse "/bin/sh";
}

fn runEntry(io: std.Io, entry: config.Config.Entry, extra: []const []const u8, shell: []const u8, allocator: std.mem.Allocator) !noreturn {
    const command_line = try config.buildCommandLine(entry.command, extra, allocator);
    std.process.setCurrentPath(io, entry.dir) catch |err|
        std.process.fatal("chdir '{s}': {s}", .{ entry.dir, @errorName(err) });
    const err = std.process.replace(io, .{ .argv = &.{ shell, "-c", command_line } });
    std.process.fatal("exec {s}: {s}", .{ shell, @errorName(err) });
}

fn readConfig(io: std.Io, path: []const u8, allocator: std.mem.Allocator) ![]const u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .unlimited) catch |err| switch (err) {
        error.FileNotFound => "",
        else => std.process.fatal("Cannot read '{s}': {s}", .{ path, @errorName(err) }),
    };
}

fn writeConfig(io: std.Io, path: []const u8, content: []const u8) !void {
    const config_dir = std.fs.path.dirname(path) orelse ".";
    std.Io.Dir.cwd().createDirPath(io, config_dir) catch |err| switch (err) {
        error.PathAlreadyExists => {},
        else => |e| return e,
    };
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = content });
}

fn noCommandsFatal(cwd: []const u8) noreturn {
    std.process.fatal("No commands registered for '{s}' or its parents, add one with: dcr add <name> <command>", .{cwd});
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);

    var config_path_override: ?[]const u8 = null;
    var i: usize = 1;
    while (i < args.len) {
        if (std.mem.eql(u8, args[i], "--config")) {
            i += 1;
            if (i >= args.len) std.process.fatal("--config requires a path argument", .{});
            config_path_override = args[i];
            i += 1;
        } else break;
    }
    const cmd_args = args[i..];

    if (cmd_args.len > 0 and std.mem.eql(u8, cmd_args[0], "completions")) {
        if (cmd_args.len != 2 or !std.mem.eql(u8, cmd_args[1], "bash"))
            std.process.fatal("Usage: dcr completions bash", .{});
        // NOTE: registered for the name dcr was invoked as, so the `dr` alias gets its own completion
        const register = try std.fmt.allocPrint(allocator, "\ncomplete -F _dcr {s}\n", .{std.fs.path.basename(args[0])});
        const stdout = std.Io.File.stdout();
        try stdout.writeStreamingAll(init.io, @embedFile("completions/dcr.bash"));
        try stdout.writeStreamingAll(init.io, register);
        return;
    }

    const home = init.environ_map.get("HOME") orelse
        std.process.fatal("HOME not set", .{});
    const config_path = config_path_override orelse blk: {
        const config_base = init.environ_map.get("XDG_CONFIG_HOME") orelse
            try std.fmt.allocPrint(allocator, "{s}/.config", .{home});
        break :blk try std.fmt.allocPrint(allocator, "{s}/dcr/config.toml", .{config_base});
    };

    var cwd_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const cwd_len = std.process.currentPath(init.io, &cwd_buf) catch |err|
        std.process.fatal("Cannot get working directory: {s}", .{@errorName(err)});
    const cwd = cwd_buf[0..cwd_len];

    const content = try readConfig(init.io, config_path, allocator);
    const cfg = try config.parse(content, home, allocator);
    const shell = resolveShell(cfg.shell, init.environ_map.get("SHELL"));

    if (cmd_args.len == 0) {
        const entries = try config.visible(cfg, cwd, allocator);
        if (entries.len == 0) noCommandsFatal(cwd);

        // NOTE: visible() lists directories nearest first, so each directory becomes one group
        const picker_entries = try allocator.alloc(picker.Entry, entries.len);
        var group: usize = 0;
        for (entries, 0..) |entry, j| {
            if (j > 0 and !std.mem.eql(u8, entry.dir, entries[j - 1].dir)) group += 1;
            const detail = if (std.mem.eql(u8, entry.dir, cwd))
                entry.command
            else
                try std.fmt.allocPrint(allocator, "{s}  ({s})", .{ entry.command, entry.dir });
            picker_entries[j] = .{ .name = entry.name, .detail = detail, .group = group };
        }

        const header = try std.fmt.allocPrint(allocator, "dir: {s}  shell: {s}", .{ cwd, shell });
        const selection = try picker.run(picker_entries, init.io, allocator, header);
        const idx = selection orelse return;
        try runEntry(init.io, entries[idx], &.{}, shell, allocator);
    }

    const subcmd = cmd_args[0];

    if (std.mem.eql(u8, subcmd, "add")) {
        // NOTE: -r is only a flag before the name, after it everything belongs to the command
        var rest = cmd_args[1..];
        var replace = false;
        if (rest.len > 0 and std.mem.eql(u8, rest[0], "-r")) {
            replace = true;
            rest = rest[1..];
        }
        if (rest.len < 2) std.process.fatal("Usage: dcr add [-r] <name> <command...>", .{});
        const name = rest[0];
        if (!validName(name))
            std.process.fatal("Invalid name '{s}': it cannot be empty, contain spaces or '=', or start with '-', '[' or '#'", .{name});
        if (isReserved(name))
            std.process.fatal("'{s}' is a dcr subcommand and cannot be used as a name", .{name});
        const command = try std.mem.join(allocator, " ", rest[1..]);
        if (std.mem.indexOfScalar(u8, command, '\n') != null)
            std.process.fatal("The command cannot contain newlines", .{});

        const new_content = config.addEntry(content, cwd, name, command, replace, home, allocator) catch |err| switch (err) {
            error.EntryExists => std.process.fatal("'{s}' already exists in '{s}', use -r to replace", .{ name, cwd }),
            else => |e| return e,
        };
        try writeConfig(init.io, config_path, new_content);
        return;
    }

    if (std.mem.eql(u8, subcmd, "rm")) {
        if (cmd_args.len != 2) std.process.fatal("Usage: dcr rm <name>", .{});
        const name = cmd_args[1];
        const entry = config.resolve(cfg, cwd, name) orelse
            std.process.fatal("Unknown name '{s}' in '{s}' or its parents", .{ name, cwd });
        const new_content = try config.removeEntry(content, entry.dir, name, home, allocator);
        try writeConfig(init.io, config_path, new_content);
        const msg = try std.fmt.allocPrint(allocator, "Removed '{s}' ({s}) from '{s}'\n", .{ name, entry.command, entry.dir });
        try std.Io.File.stdout().writeStreamingAll(init.io, msg);
        return;
    }

    if (std.mem.eql(u8, subcmd, "list")) {
        const all = cmd_args.len == 2 and std.mem.eql(u8, cmd_args[1], "-a");
        if (cmd_args.len > 2 or (cmd_args.len == 2 and !all)) std.process.fatal("Usage: dcr list [-a]", .{});

        var out: std.ArrayList(u8) = .empty;
        if (all) {
            for (cfg.commands.items) |entry| {
                try out.print(allocator, "{s}\t{s}\t{s}\n", .{ entry.dir, entry.name, entry.command });
            }
        } else {
            for (try config.visible(cfg, cwd, allocator)) |entry| {
                try out.print(allocator, "{s}\t{s}\n", .{ entry.name, entry.command });
            }
        }
        try std.Io.File.stdout().writeStreamingAll(init.io, out.items);
        return;
    }

    const entry = config.resolve(cfg, cwd, subcmd) orelse {
        const entries = try config.visible(cfg, cwd, allocator);
        if (entries.len == 0) noCommandsFatal(cwd);
        var names: std.ArrayList([]const u8) = .empty;
        for (entries) |e| try names.append(allocator, e.name);
        const joined = try std.mem.join(allocator, ", ", names.items);
        std.process.fatal("Unknown name '{s}', available: {s}", .{ subcmd, joined });
    };
    try runEntry(init.io, entry, cmd_args[1..], shell, allocator);
}
