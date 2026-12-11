title: Command Reference

---

## Command Reference

This is a reference for commands available in Heighliner. It is sorted by importance but not necessarily by how one would use them.

### Global Options

These options can be used with any of the commands below.

#### `-v` `--verbose` Verbose mode

Verbose mode. This tells Heighliner to spit out all the output of the commands it runs so it is clear if something went wrong. By default, Heighliner simply writes a period character for each line of output to avoid being noisy.

### How the command line is read

The subcommand is the **first word that is not a flag**. Global options can go before it (`heighliner -v login ...`) or, for most commands, after it (`heighliner db_save mysnap -v`).

`up`, `attach`, `login` and `root` pass a command line on to the container. For these, Heighliner reads its own flags only up to the first word that is not a flag, and everything from there on belongs to the command, flags included. `heighliner up -av rspec --fail-fast` attaches, is verbose and runs `rspec --fail-fast`. `--` ends Heighliner's flags explicitly, if you want the boundary spelled out: `heighliner -v login -- bundle exec rspec -v`.

A word later on the line is never taken as a subcommand, so `heighliner login echo down` runs `echo down` in the container.

An unknown subcommand fails with a short message and exit status 1:

```
heighliner: unknown subcommand 'stats'. Subcommands: init, deinit, up, down, ...
Run `heighliner -h` for help.
```

Errors raised by Heighliner itself also exit with status 1.

`heighliner help` prints the full help, the same as `heighliner -h`, and `heighliner help <subcommand>` prints that subcommand's help, the same as `heighliner <subcommand> -h`.

---

## `heighliner init`

This initializes an environment in Heighliner. In reality this assigns your current directory to a particular environment name. For example

```
heighliner init hats
```

Will assign this directory to the name `hats`.

This is an important first step because this will determine the domain name you can use to access this environment. For example if you start it up the domain will be `hats.lvh.me` if you did not set the suffix. If you did set the suffix the domain will be `hats.<whatever the suffix is>`. More info [on suffixes here](/0140-suffixes).

### Errors

- This command requires you be in a directory that has a Steerfile. If you don't have one, you will get the message

```
Error: No Steerfile in current directory.
Try --help for help.
```

- If you try to run this command without an environment name you will get

```
Error: Needs environment name.
Try --help for help.
```

- If you already initialized the current directory in Heighliner you will get this message:

```
Error: Already initialized as hats.
Try --help for help.
```

---

## `heighliner up`

This command will bring up the app in the current directory, but only if it was initialized using `heighliner init`.

Usually in user testing we noticed that most people prefer to start up their environment using `heighliner up -av`.

### Options

#### `-a` `--attach` Attach

Attaches to the process after starting up. By default Heighliner will start up the app and run in the background. Using this parameter the process will run in the foreground, which can be useful for debugging or if you are in a GUI where switching terminals is very easy.

If you use this option, and bash `exit` or Ctrl+C interrupt out and the process you started ends, it will close the process. Unlike if you ran `heighliner up` without this option, and then ran `heighliner attach`.

Before starting, it lists the Steerfile's `attach_mount`s (only those paths are live in the container) and warns about any that is a single file, since tools that replace a file leave the container seeing the old copy. See `attach_mount` in [the Steerfile](/0120-the-steerfile).

### Parameters

This command takes a command line as parameters, which means you can go `heighliner up -av bash`. This will start the application in the foreground and run `bash`. You can also use it to go `heighliner up -av rails c` or whatever suits your fancy. Put `-a`/`-v` before the command: everything from the command's first word on is passed to it, flags included (see "How the command line is read" at the top of this page).

The command is handed to docker as an argv, with the same rule as `heighliner login`, and nothing on the line is interpreted by a shell outside the container:

- **no command** runs the image's default command;
- **one argument** is run by `sh -c` in the container: `heighliner up -av 'mylongcommand; andmorestuff'`;
- **several arguments** are run as they are, so quoted words stay whole: `heighliner up -av rspec -e "creates a user"`.

### One attached session per environment

An attached `up` (or `attach`) starts the environment's services, runs the app in the foreground and, when it ends, takes the services down again. Each `up` replaces the environment's running app container, so a second `up` replaces the first one's app.

Heighliner records which session started the environment's current app, in `~/.heighliner/<ENV_NAME>.session`. When an attached session's app goes away:

- If the session still owns the environment, it removes the app container and stops the services, then prints `Cleaning up...`. This also happens when the session is killed (`TERM`, or `HUP` from a closed terminal), so a killed session does not leave its app running.
- If a later `up` has taken the environment over, it prints `Another session has taken over this environment; leaving its services alone.` and stops nothing, because the new session is using those services.

### The database on a new branch

The default database snapshot is kept per git branch (see `heighliner db_save` below). When you `up` on a branch that has no default snapshot yet:

- if the database volume already exists, its current contents are kept and saved as this branch's default;
- if the volume does not exist yet (the first `up`, or after `heighliner down`), the database is provisioned from scratch with the Steerfile's `db_reset_command`.

To get a freshly provisioned database on a branch, use `heighliner db_reset_hard`.

### Errors

- If you try running this command in a directory that has not been initialized, you will get the error:

```
No environment? Please use heighliner init <name>
```

- Environments are registered by the directory's absolute path, so a project that was moved or cloned again elsewhere looks uninitialized. If an environment is registered for a directory of the same name, the error says so:

```
No environment for /new/path/hats.
An environment "hats" is registered for /old/path/hats.
If this is the same project, move it back, or edit ~/.heighliner/config.yml to point "hats" at the new path. Otherwise: heighliner init <name>
```

  Running `init` again would give the project new ports and an empty database.

- If Heighliner cannot tell which git branch the directory is on, it stops before touching the image or the database:

```
Cannot determine the git branch of /path/to/project:
fatal: detected dubious ownership in repository at '/path/to/project'
```

  Fix git's complaint (here: `git config --global --add safe.directory /path/to/project` for the user running Heighliner) and run it again.

- If the database container is not running once it has started (and its `waitscript`, if any, has finished), `up` stops and shows why:

```
Database container hats-db is not running. Its last log lines:
<the last 50 lines of docker logs hats-db>
```

- The same check is made for each service from the Steerfile that `up` had to start:

```
Service container hats-redis is not running. Its last log lines:
<the last 50 lines of docker logs hats-redis>
```

  Fix the container (often an image upgrade that no longer accepts the old data directory) rather than pointing the app at a different database or service.

---

## `heighliner login <cmd>`

If there already exists a running process that was started by `heighliner up`, you can simply login from the side using the default user as defined in its Dockerfile this way. With no command you get a shell (`sh`). It is interactive, and gets a TTY when your standard input is one.

### Parameters

The command runs **inside the container**; nothing on the line is interpreted by a shell outside it.

- **One argument** is run by `sh -c` in the container, so `&&`, `;`, pipes, redirects, `$VAR` and `VAR=x` all work there:

  ```
  heighliner login 'cd spec && RAILS_ENV=test bundle exec rspec; echo "exit=$?"'
  ```

- **Several arguments** are run as they are through `env`, with no shell in between, so a leading `VAR=x` still works and arguments with spaces stay whole:

  ```
  heighliner login bundle exec rspec -fd spec/models
  heighliner login RAILS_ENV=test psql -c 'select version()'
  ```

Everything from the first word that is not a flag belongs to the command (see "How the command line is read" at the top of this page).

### Errors

- If the app is not running you will get:

```
App container hats-app is not running. Start it with 'heighliner -av up'.
```

---

## `heighliner root <cmd>`

This command is essentially the same as `heighliner login` except it forces the login to use the `root` user. This can sometimes be useful if the container was built with very tight perms on the user, or does not have `sudo` installed in it. Its arguments are handled exactly as for `heighliner login`.

---

## `heighliner show <thing>`

This shows special globals that were set using `heighliner set`. Valid parameters right now are

- `ports`
- `cert-source`
- `http-suffix`

### Parameters

#### `ports` Ports reserved for app

This tells you what ports are reserved for the app. While most traffic should go to the thing through the environment name, sometimes you want the actual port number if you want to connect to it to check stuff. Example output is:

```
app: 9015
db: 9016
```

#### `cert-source` Certificate source

This tells you the URL or folder from which SSL/HTTPS certificates are read. You can use this to check if you have it set to the right place.

> Only `cert-url` and `cert-folder` sources are printed. If your source is a 1Password item this prints a blank line — check `~/.heighliner/config.yml` to see it.

#### `http-suffix` HTTP Suffix

This tells you what the HTTP suffix is. See [suffixes](/0140-suffixes). Usually you use this with conjunction with the cert source above so you can request wildcard certificates from domains you own and then tell nginx to serve those suffixes so you can have an SSL setup on your local.

### Errors

- If you do not specify what thing, `heighliner` will try to be helpful and tell you:

```
Error: Available things to show: ports cert-source http-suffix.
Try --help for help.
```

---

## `heighliner logs [app|db|<service>]`

Shows a container's logs and, by default, keeps following them.

```
heighliner logs                            # the app container, followed
heighliner logs db --tail 50 --no-follow   # the last 50 lines of the database, then exit
heighliner logs redis                      # a service from the Steerfile, by its name
```

### Parameters

- `app` (or nothing): the application container, `<ENV_NAME>-app`.
- `db`: the database container, `<ENV_NAME>-db`. Fails with `This Steerfile has no database.` if there is none.
- a service name from the Steerfile: that service's container, `<ENV_NAME>-<service>`.

Anything else fails and lists the valid names:

```
Unknown container 'postgres'. Valid names: app, db, redis
```

### Options

#### `--tail N`

Show only the last `N` lines.

#### `--no-follow`

Print the log and exit instead of following it. Use this from scripts and tools with a timeout.

---

## `heighliner status`

Shows what is running for this environment and whether it is healthy. It is read-only: it starts, stops and creates nothing (it does not bring up the shared nginx, DNS or Chrome containers either). The only thing it runs is a throwaway `alpine` container on the Heighliner network to ask the app for an HTTP response, and only when the app is running and the Steerfile says `type :http`.

```
$ heighliner status
env:       hats (branch main)
work dir:  /home/me/hats
url:       http://hats.lvh.me
session:   present
app:       hats-app running, HTTP 200
db:        hats-db not running (exit code 1)
redis:     hats-redis running
shared:    nginx running, dns running, chrome running
snapshots: default
attach mounts: app -> /srv/app
```

### Options

#### `--json`

The same as JSON, for scripts and agents:

```json
{
  "env": "hats",
  "branch": "main",
  "work_dir": "/home/me/hats",
  "url": "http://hats.lvh.me",
  "session": { "present": true },
  "app": { "container": "hats-app", "exists": true, "running": true, "http": 200 },
  "db": { "container": "hats-db", "exists": true, "running": false, "exit_code": 1, "finished_at": "..." },
  "services": [ { "name": "redis", "container": "hats-redis", "exists": true, "running": true } ],
  "shared": { "nginx": true, "dns": true, "chrome": true },
  "snapshots": ["default"],
  "attach_mounts": [["app", "/srv/app"]]
}
```

- `db` is `null` when the Steerfile has no database.
- `http` is present only for a running `type :http` app. It is the status code the app answered with (any code counts), or `null` when it does not answer.
- `exit_code` and `finished_at` are present for a container that exists but is not running.
- `snapshots` are the saved databases of the current branch (see `heighliner db_save`).

#### `--wait-ready` and `--timeout N`

Waits, polling every 2 seconds, and prints the final status (in the format chosen) when it is done:

| Outcome | Exit status |
|---|---|
| the app is running and answers HTTP (or is running, for an app that is not `type :http`) | 0 |
| the app, database or a service has a container that exists but is not running; its last 50 log lines go to stderr | 1 |
| no app container is up when the timeout passes | 2 |

`--timeout` is in seconds and defaults to 600. A container that had already stopped more than 30 seconds before the wait began (left over from an earlier run, say after a Docker restart) is not counted as a failure straight away, since `up` replaces it; if it is still stopped when the timeout passes, the exit status is 1.

Use it after starting `up` in the background, instead of sleeping:

```
heighliner -av up > up.log 2>&1 &
heighliner status --wait-ready --json
```

---

## `heighliner shutdown`

This command shuts down the shared infrastructure containers (nginx reverse proxy, DNS resolver, Selenium Chrome). It does **not** stop your app or database containers — use `heighliner down` for that.

> **Note:** This command is destructive — it removes the shared Docker network and certs volume, which will affect all Heighliner environments on this machine.

---

## `heighliner deinit`

This command removes the current environment from `~/.heighliner/config.yml`. This also runs `heighliner down` to stop and delete your app containers and database volume. It does **not** delete the `~/.heighliner/databases/<ENV_NAME>` directory.

---

## `heighliner db_save`

This command saves the current state of the database of the application. By default it saves it in a file in the `$HOME/.heighliner` directory. But you can also specify a file for it to write to by going `heighliner db_save ./mydb.mysql`.

### Notes

The default save file is actually **git branch aware**. What this means is that heighliner checks what git branch it is in right now and keys the file on that branch name.

This means that if you

1. checked out the `main` branch
2. ran `heighliner db_save` and then
3. checked out `mybranch` branch and then
4. ran `heighliner db_save`

it will save the state to a different file and not overwrite the db state saved when you were in the `main` branch. How it saves this file is actually an implementation detail and we don't make any guarantees about how it really works or if it will not change.

The database container is stopped while the snapshot is written and is always started again afterwards, also when writing the snapshot fails. The snapshot is written to a temporary file and only then put in place, so a failed save leaves any earlier snapshot of the same name untouched.

---

## `heighliner db_load`

This command loads the saved state of the database of an application (if one exists), and destroys the previous state. By default it loads the file for the branch you are on. You can provide a parameter to load a file instead, like `heighliner db_load ./mydb.mysql`

---

## `heighliner db_reset`

This command shuts down the database docker container, *replaces* the database with the default database image stored at `~/.heighliner/<ENV_NAME>/<current_github_branch_name>/default.tar.bz` and brings the container up again.

This is the same as running `heighliner db_load` with no arguments.

---

## `heighliner db_reset_hard`

Sometimes a db state can become somewhat inconsistent or the command defined by `db_reset_command` in the [Steerfile](/0120-the-steerfile) does not handle all cases of db consistency. This command actually deletes the current state and re-initializes the database from scratch, and then runs the command defined by `db_reset_command`. This can be used to work around a messed up database state. It is also how to get a freshly provisioned database on a new branch, since `up` keeps the existing data there (see "The database on a new branch" under `heighliner up`).

---

## `heighliner set <key> <value>`

Sets the machine-wide settings stored in `~/.heighliner/config.yml`. These are not per-environment: every Heighliner environment on this machine sees them.

This command does not need a [Steerfile](/0120-the-steerfile) and does not need `heighliner init` to have been run, so you can run it from anywhere.

### Parameters

Valid `<key>` parameters are:

- `http-suffix`           - Sets the domain suffix for the reverse proxy to use (defaults to lvh.me)
- `cert-url`              - Sets up a URL from which HTTPS certificates can be downloaded.
- `cert-folder`           - Sets up a folder from which HTTPS certificates can be copied.
- `cert-1password`        - Sets up a 1Password item from which HTTPS certificates are read.
- `cert-1password-field`  - Overrides one 1Password field name.
- `cert-1password-fields` - Overrides all the 1Password field names at once, as JSON.
- `help-https`            - Shows the HTTPS notes.

For example you can go

`heighliner set http-suffix local.aweso.me` and nginx will serve everything on that suffix, i.e. `hats.local.aweso.me`.

#### `http-suffix` HTTP suffix

```sh
heighliner set http-suffix local.aweso.me
```

The suffix every environment is served under. With the above, the `hats` environment is served at `hats.local.aweso.me`. Defaults to `lvh.me`. See [suffixes](/0140-suffixes).

The suffix also decides the *names* of the certificate files Heighliner looks for. For a suffix of `local.aweso.me` it always wants these three:

```
local.aweso.me.crt
local.aweso.me.key
local.aweso.me.chain.pem
```

#### `cert-url` Certificates from a URL

```sh
heighliner set cert-url https://internal-site.com/dev-certificates
```

The three files above are downloaded from that root, e.g. `https://internal-site.com/dev-certificates/local.aweso.me.crt`.

#### `cert-folder` Certificates from a folder

```sh
heighliner set cert-folder /home/me/my-certificate-folder
```

The three files above are copied out of that folder, e.g. `/home/me/my-certificate-folder/local.aweso.me.crt`.

#### `cert-1password` Certificates from a 1Password item

```sh
heighliner set cert-1password Vault/Dev-Certs
```

The value is a `Vault/Item` reference. Heighliner shells out to the [1Password CLI](https://developer.1password.com/docs/cli/) (`op`), so `op` must be installed and authenticated. In the Docker image, authentication is done with a service account token passed as `OP_SERVICE_ACCOUNT_TOKEN`; Heighliner fails with `OP_SERVICE_ACCOUNT_TOKEN is not set` if it is missing.

By default the field read for each file is the file name with the suffix stripped off — so `key`, `crt` and `chain.pem`:

```
op read "op://Vault/Dev-Certs/key"       → local.aweso.me.key
op read "op://Vault/Dev-Certs/crt"       → local.aweso.me.crt
op read "op://Vault/Dev-Certs/chain.pem" → local.aweso.me.chain.pem
```

Running `heighliner set cert-1password` with no value prints these notes instead of setting anything.

#### `cert-1password-field` Custom 1Password field name

If your 1Password item does not name its fields `key`, `crt` and `chain.pem`, override them one at a time:

```sh
heighliner set cert-1password-field key privkey
heighliner set cert-1password-field crt fullchain
heighliner set cert-1password-field chain.pem ca-bundle
```

which makes Heighliner read:

```
op read "op://Vault/Dev-Certs/privkey"   → local.aweso.me.key
op read "op://Vault/Dev-Certs/fullchain" → local.aweso.me.crt
op read "op://Vault/Dev-Certs/ca-bundle" → local.aweso.me.chain.pem
```

The first argument is the certificate file, so it is one of `key`, `crt`, `chain.pem` — note the third is `chain.pem`, not `chain`. Anything else is rejected rather than silently ignored:

```
Error: Unknown certificate field: 'chain'. Valid fields are: chain.pem, crt, key.
```

Fields you do not override keep their default name. Both arguments are plain words, so there is no quoting to get wrong.

#### `cert-1password-fields` All the field names at once

The plural form takes every field as a single JSON object, merging into whatever is already set:

```sh
heighliner set cert-1password-fields '{"key":"privkey","crt":"fullchain","chain.pem":"ca-bundle"}'
```

Prefer the singular `cert-1password-field`. The JSON here has to survive your shell intact, and on Heighliner 0.10.0 and older the Docker image's entrypoint re-parsed its arguments and stripped the quotes, producing `JSON::ParserError: expected object key`. Unparseable JSON now says so and points at the singular form.

#### `help-https` HTTPS notes

```sh
heighliner set help-https
```

Prints the notes on how the suffix and the certificate sources fit together. Sets nothing.

### Notes

- `cert-url`, `cert-folder` and `cert-1password` are **mutually exclusive**. Setting one erases the other two.
- Certificates are only fetched when the shared nginx container is brought up, so after changing any of these run `heighliner down`, `heighliner shutdown` and then `heighliner up` again.

### Errors

- If you do not provide a key and value it will fail like this:

```
Error: Unknown subcommand: ''.
Try --help for help.
```

---

## `heighliner attach`

If you started heighliner using just `heighliner up` without the `--attach` option, you can use this command to "takeover" the process and bring it up to the foreground. This is useful if you intend to apply a breakpoint and interrupt the process, which means you want to be able to make it interactive so you can gracefully unbreakpoint it without having to kill it.

You can also Ctrl+C to interrupt out of this without closing the process, unlike if you used the `--attach` option, which if you used that would close the process.
