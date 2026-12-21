# Notes for AI agents

You are working on MKIt, a small container orchestrator in Ruby. This page only has what an agent gets wrong; the rest is in:

* [CONTRIBUTING.md](CONTRIBUTING.md): how to set it up, where things are, what a change has, commit messages and pull requests.
* [docs/architecture.md](docs/architecture.md): how it works inside. Read it before changing the daemon, the jobs or the runtime layer.
* [README.md](README.md) and [docs/](docs/README.md): what it does and how to use it.

## Rules

* **Verify before you say it is done.** Run `make test`, and say what you did **not** check (a real Docker or Podman, a real HAProxy,
  a browser). The dashboard is plain JS with no build step: its pure functions have tests in `spec/ui` (`node --test`), but a page is
  only seen in a browser.
* **Change the documentation with the code.** `docs/` describes what MKIt does now, one subject per page: a new endpoint goes in
  `docs/api.md`, a key of `mkit_config.yml` in `docs/server-configuration.md`, a command in `docs/client.md`. Do not write "not tested"
  notes in the docs: verify it, or leave it out.
* **Tests first for a fix.** The payloads of the runtime in the specs come from real daemons (`spec/fixtures/`), not from memory.
* **Commits:** `<type>: <summary>` up to 50 characters, a blank line, a body wrapped at 72 that says why. One subject per commit.
* **Do not commit what is local:** `config/mkit_config.yml` (it has the ids of the clients), certificates and keys (`config/mkit.*`),
  built gems, and your own notes or plans.
* **Do not push, open a pull request or publish anything** unless the user asked for that, and do not delete branches on your own.
* **Secrets never go in a log, an error message, the database or a pull request.** A value read from a vault lives in memory only
  while a container is created.
* **Do not touch a daemon that is running** (a `mkitd`, HAProxy, someone's containers) to try something out: use the specs, or make
  what the test needs and remove it when it ends.
* **No workaround for a missing feature:** if the right fix needs a new piece (an endpoint, a method of the runtime contract), build
  that piece, in every runtime that implements the contract (`docker/` and `podman/`).
