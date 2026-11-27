# dcr - A Dynamic Command Run

`dcr` is a command-line tool to register commands per directory under a short alias and run them from anywhere inside that directory.

```
~/code/webapp $ dcr add run npm run start
~/code/webapp $ dcr add run-tests npm run test
~/code/webapp/src/components $ dcr run-tests -- --watch
```

## How it works

Commands are registered for the directory you are in when you add them. Running `dcr <name>` looks for `<name>` in the current directory, then in each parent directory, and uses the nearest one. That way every project can have its own `run` and `run-tests`, and a nested project can override a name from the project around it.

The command runs in the directory it was registered in, not the current one, through `shell -c "<command>"`. That means pipes, `&&`, globs and environment variables work. `dcr` replaces itself with the shell, so signals and the exit code are passed through unchanged.

## How to use

- `dcr`: Opens an interactive picker with the commands reachable from the current directory. Commands of the current directory are always listed first, then those of each parent directory. You can type the name and it will fuzzy match by name (with more weight within each directory) and command. Pressing `Return` runs the selected command;
- `dcr <name> [args...]`: Runs the command named `<name>`. Extra arguments are quoted and appended to the command;

### Commands

- `list [-a]`: Lists the commands reachable from the current directory. With `-a`, lists every command in your config with its directory;
- `add [-r] <name> <command...>`: Adds a command named `<name>` to the current directory. If `<name>` already exists in the current directory, `-r` will replace it. `-r` must come before the name, everything after the name is the command;
- `rm <name>`: Removes the command `dcr <name>` would run. A directory left without commands is removed from the config;
- `completions bash`: Prints the bash completion script;

The words of `<command...>` are joined with spaces, so your shell removes quotes and expands variables before `dcr` sees them. To keep shell syntax, quote the whole command:

```bash
dcr add serve 'npm run build && npm run preview -- --port "$PORT"'
```

### Shell completion

Pressing `TAB` completes command names, subcommands and flags. When several candidates match, each one is listed with its command:

```
$ dcr <TAB><TAB>
add        -- add a command
list       -- list commands
rm         -- remove a command
run        -- npm run start
run-tests  -- npm run test
```

Only bash is supported. Add this to your `~/.bashrc`, after the point where `dcr` is put on your `PATH`:

```bash
eval "$(dcr completions bash)"
```

The script registers the completion only for the name it was invoked as. If you use both `dcr` and `dr`, add one line for each:

```bash
eval "$(dcr completions bash)"
eval "$(dr completions bash)"
```

If your `.bashrc` is shared with machines where `dcr` may not be installed, guard the line:

```bash
command -v dcr >/dev/null && eval "$(dcr completions bash)"
```

The flake packages also install the script under `share/bash-completion/completions`, where [bash-completion](https://github.com/scop/bash-completion) loads it on demand if it searches your Nix profile. The `eval` line does not depend on that and works on any system.

## Configuration

The config lives in `$XDG_CONFIG_HOME/dcr/config.toml` (`~/.config/dcr/config.toml` by default) and is created by `dcr add`. Each section is a directory, `~` is expanded. See [config.example.toml](config.example.toml):

```toml
# shell = bash   # defaults to $SHELL, then /bin/sh

[~/code/webapp]
run = npm run start
run-tests = npm run test
```

Directories are compared as written, after expanding `~`. `dcr add` writes the current directory with symlinks resolved, so a hand-written section that goes through a symlink will not match.

### Override configuration

- `--config <config-path>`: Uses the config in `<config-path>`. It must appear before the subcommand or name;

## Compatibility

The program was tested only on Linux [NixOS](https://nixos.org/).

## Flakes

Binaries available through [Nix flakes](https://nixos.wiki/wiki/Flakes): `dcr` and `dr`.
