# Contributing to MKIt

Thanks for wanting to help. This page is what you need to change the code: how to get it running, where things are, what a good change
has, and how it gets in.

If you work with an AI agent, [AGENTS.md](AGENTS.md) has the rules it should follow.

For **what MKIt is and how to use it**, the [README](README.md) and the [documentation](docs/README.md) are the place. For **how it works
inside**, read the [architecture](docs/architecture.md) before you start: it explains the daemon, the job pipeline, the workflows, the
container runtime and the loops that keep it working.

## Before you start

For a fix, open the pull request. For something bigger (a feature, a change of behavior, a new runtime), open an
[issue](https://github.com/valexsantos/mkit/issues) first and say what you have in mind, so nobody works on something that will not be
taken.

## Set it up

You need Ruby, `bundler`, HAProxy, `iproute2` and Docker or rootful Podman (see the [requirements](README.md#requirements)); `mkitd`
itself needs `root`, because it manages a network interface and HAProxy. The specs need none of that.

```
bundle install
make test       # the specs (Minitest, no Docker, no network) and the tests of the dashboard when node is installed
make lint       # RuboCop on lib/ and bin/ (not clean yet: do not add offenses in the lines you touch)
make server     # mkitd in development (no ssl, the config/ of the checkout); as root, or under sudo
make console    # a Pry console
```

`make help` lists the others. The tests that need a real daemon are in `integration/`: `make integration` (the runtime contract against a
real Docker) and `make system-test` (a real `mkitd`, see [integration/system](integration/system/README.md)). You do not have to run them
for a pull request, but say so when a change needs them.

## Where things are

| | |
|---|---|
| `bin/mkitd`, `bin/mkit` | the server and the client |
| `lib/mkit/app/` | the API and the models: controllers, `model/` (ActiveRecord), `helpers/`, `templates/` (HAProxy), `public/ui/` (the dashboard) |
| `lib/mkit/container/` | the container runtime: a contract (`containers.rb`, `images.rb`...) and one implementation per runtime (`docker/`, `podman/`) |
| `lib/mkit/workflow/`, `sagas/`, `workers/` | the jobs and the workflows that create, replace and retire pods |
| `lib/mkit/watchdog/` | the probes and the supervisor |
| `lib/mkit/collector.rb`, `autoscaler.rb`, `hpa/` | what the pods use, and the autoscaler |
| `lib/mkit/client/` | the client; the commands are declared in `commands.yaml` |
| `spec/` | the specs, in the same layout as `lib/`; `spec/fixtures/` has payloads recorded from real Docker and Podman daemons |
| `spec/ui/` | the tests of the dashboard (`node --test`, no dependencies) |
| `docs/` | the documentation, one subject per page |
| `samples/` | services, a systemd unit, daemontools, the vault and the metrics stack |

## What a good change has

* **A test.** A fix has the test that failed before it. A runtime payload in a spec comes from a real daemon, not from the documentation
  (`spec/fixtures/docker/README.md` and `spec/fixtures/podman/README.md` say how they were recorded).
* **The documentation.** `docs/` describes what MKIt does **now**, not what a pull request changed: a change of behavior changes its page
  in the same pull request (the API in `docs/api.md`, a key of `mkit_config.yml` in `docs/server-configuration.md`, a command in
  `docs/client.md`). Say what you checked and what you did not.
* **A small, clear design.** Small classes with one reason to change, dependencies passed in (the loops take a clock, the runtime and
  `ready:` as arguments, so the specs do not need threads or a daemon), and no branch that is there for a case that cannot happen. A new
  runtime is a new implementation of the contract, not a condition in the code that uses it ([Adding a runtime](docs/architecture.md#adding-a-runtime)).
* **No secret in a log, a message or the database.** The values that come from a vault live in memory only while a container is created.
* **It fails safe.** The daemon runs other people's services: a change should not take pods down when the runtime is away or the
  configuration is wrong (a wrong value stops the daemon at startup and names the key, as the existing settings do).

## Send it

1. Fork the repository and make a branch from `master`: `git checkout -b my-change`.
2. One subject per pull request. Commit as you go, in the [format below](#commit-messages), with messages that say **why**.
3. `make test` passes, and `make lint` has nothing new to say about what you wrote.
4. Open the pull request on GitHub against `master`, and ask for a review. Say what it does and why, what you tested, and what you did
   **not** test (a real Docker or Podman, a real HAProxy, a browser).
5. Answer the review, and push the changes to the same branch.

The pull request is squashed into one commit, and **its title is what the release notes say**: keep it short and start with the type, as a
commit subject does: `feat: ...`, `fix: ...`, `docs: ...`, `chore: ...`.

### Commit messages

```
feat: search in the header of a column

The title of a searchable column is a field: only the rows that
have the text in that column stay. The focus survives the refresh
of the page.
```

* The messages follow [Conventional Commits](https://www.conventionalcommits.org/). The **subject** is `<type>: <summary>`, in the
  imperative, **up to 50 characters**, with no full stop. The type is one of those of the convention: `feat`, `fix`, `docs`,
  `refactor`, `test`, `chore`, `perf`, `build`, `ci` or `style`.
* A **blank line**, then the **body**, wrapped at **72 characters**. It says what changed and **why** (what was wrong, what you chose
  and what you left out), not a list of the files. A trivial change can have no body.
* One subject per commit. A fix and the test that proves it go together.

By contributing you agree that your work is under the [license of the project](LICENSE).
