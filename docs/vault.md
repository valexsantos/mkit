[← README](../README.md) · [Documentation](README.md)

# Secrets in a vault

A service can ask for a secret of a vault (HashiCorp Vault or OpenBao, the KV secrets engine) instead of writing it in its
definition. MKIt keeps only the **reference**; it reads the value when it creates the container, and the value is never
saved by MKIt (not in its database, not in the state of a workflow, not in a log or an error).

On this page: [the vault](#the-vault) · [the reference](#the-reference) · [when the value is read](#when-the-value-is-read) ·
[what to know](#what-to-know)

## The vault

The vault is a service MKIt reaches, not a part of it: it runs where you want (it can be a service of MKIt, for
development). Each one has a name, which a reference uses, in `mkit_config.yml`:

```yaml
mkit:
  vault:
    mkit:                          # the name: vault://mkit/...
      address: http://127.0.0.1:8200
      token_file: /etc/mkit/vault.token   # or token: s.xxxxxxxx
      kv_version: 2                # 1 or 2 (default 2)
      ca_file: /etc/mkit/vault-ca.pem     # optional, for https with a certificate of your own
      insecure: false              # true: do not verify the certificate (like curl -k; default false)
      timeout: 5                   # seconds of each request (default 5)
```

`address` and a token are required. A `token_file` is read each time, so the token can be renewed without a restart. A
vault can also be set with variables of the daemon: `MKIT_VAULT_MKIT_ADDRESS`, `MKIT_VAULT_MKIT_TOKEN`,
`MKIT_VAULT_MKIT_TOKEN_FILE`, `MKIT_VAULT_MKIT_KV_VERSION`, `MKIT_VAULT_MKIT_CA_FILE`, `MKIT_VAULT_MKIT_INSECURE`, `MKIT_VAULT_MKIT_TIMEOUT` (the name of
the vault is what comes between `VAULT_` and the field, in lower case). See [environment
variables](server-configuration.md#environment-variables).

Without a `vault` section `mkitd` works as before: a vault is needed only by a service that refers to it. What the token
may do (read, write, list) is decided by its policy in the vault; MKIt does not add rules of its own.

## The reference

A variable of the `environment` of a service whose **whole** value is a reference gets the secret:

```yaml
environment:
  DB_USER: app
  DB_PASS: vault://mkit/secret/db/api#PASS
```

`vault://<vault>/<mount>/<path>#<key>`: the vault (a name of `mkit_config.yml`), the mount of the secrets engine, the
path of the secret in it and the key. It is what `vault kv get -mount=secret db/api` takes, with the name of the vault in
front: `vault://mkit/secret/db/api#PASS` reads the key `PASS` of the secret `db/api` of the engine mounted at `secret`.
The mount, the path and the key are all required. A text that only *contains* `vault://` is not a reference. A reference
also works in [`mkit.pod.environment`](server-configuration.md#variables-of-every-pod), the variables of every pod.

When a service is created or updated MKIt checks the references (they are well written and the vault is in
`mkit_config.yml`) and refuses the definition with a `400` if not. It does **not** read the vault then: the secret may not
exist yet, and the vault may be away.

## When the value is read

When the container of a pod is created: a new service, an update, a rollout, a pod the supervisor creates again. A
container that is running does not need the vault, nor does a reboot of the host (the containers are started, not
created again).

- If the vault cannot be read (it is away, the token cannot read the secret, the secret or the key does not exist) the
  pod is not created: it shows as `FAILED` with the cause, which has the vault and the place and never the value. In a
  [rollout](rollouts.md#mkit-rollout) the old pod stays. `mkit start` tries again.
- A secret that changes in the vault is not noticed by the pods that run. To give them the new value, `mkit rollout`
  replaces them one at a time, without a cut.

## The command line

`mkit vault` reaches the vault through the daemon, with the same reference a service uses:

```
mkit vault set  vault://mkit/secret/db/api#PASS       # the value is asked for without echo, or read from the standard input
echo -n 's3cret' | mkit vault set vault://mkit/secret/db/api#PASS
mkit vault get  vault://mkit/secret/db/api            # the keys of the secret, never the values
mkit vault get  vault://mkit/secret/db/api#PASS --show   # the value (without #PASS: every KEY=value)
mkit vault ls   vault://mkit/secret                   # what is under a mount or a path (a name that ends with / goes on)
mkit vault rm   vault://mkit/secret/db/api#PASS       # a key; without #PASS the whole secret, all its versions
mkit vault test mkit [vault://mkit/secret/db/api]     # the vault answers, the token is valid, what it can do on a path
```

- The value goes in the body of the request, never in the address or the arguments, so it is not in the history of the
  shell nor in a log. `set` keeps the other keys of the secret.
- MKIt does not decide what is allowed: the **policy of the token** does. A refusal is told as it is (`vault 'mkit': the
  token cannot write secret/db/api (403)`). A token that only reads is a good choice for a daemon that does not need to
  write; the secrets are then written by other means.
- The mounts (`bao secrets enable -path=...`) are administration of the vault and are not in this command.
- `mkit vault set` does not change the pods that run: `mkit rollout` gives them the new value.

## OpenBao as a service of mkit

[`samples/vault/openbao.yml`](../samples/vault/openbao.yml) runs OpenBao as a service (its configuration is
[`openbao.hcl`](../samples/vault/openbao.hcl), a file on the host), with its data (integrated
storage, `raft`) in a managed volume: the secrets survive a restart and a new version of the pod. Unlike `-dev` mode,
which keeps everything in memory, a server that starts is **sealed**: initialize it once and unseal it after every
restart (or [unseal it by itself](#unseal-by-itself)).

```
sudo install -D -m 644 samples/vault/openbao.hcl /etc/mkit/openbao/openbao.hcl   # its configuration
mkit create samples/vault/openbao.yml
bao operator init -key-shares=1 -key-threshold=1    # once: keep the unseal key and the root token
bao operator unseal                                 # after every restart
```

The sample listens on plain http inside the mkit network; put TLS in front, or in the listener, before a vault leaves a
trusted network (`ca_file`, or `insecure: true` for a certificate of your own that is not trusted).

### Unseal by itself

A restart leaves the server sealed until someone unseals it, and the services that refer to the vault are `FAILED` meanwhile.
The `static` seal makes OpenBao unseal itself at start, with a key kept in a file (the `seal` block, commented, at the end
of [`openbao.hcl`](../samples/vault/openbao.hcl)):

```hcl
seal "static" {
  current_key_id = "k1"
  current_key    = "file:///openbao/config/unseal.key"
}
```

```
sudo sh -c 'openssl rand -hex 32 | tr -d "\n" > /etc/mkit/openbao/unseal.key'   # no newline at the end
```

- A new vault: `init` with `-recovery-shares=1 -recovery-threshold=1` (there are no unseal keys any more, only recovery keys).
- A vault that is already initialized: add the block, `mkit restart openbao` (it starts sealed, in migration), and unseal it
  once with its old key and the migration flag (`bao operator unseal -migrate`, or `"migrate": true` in `sys/unseal`). The
  old unseal key becomes the recovery key. The secrets are kept.
- Keep a copy of `unseal.key` somewhere else: without it the data cannot be read. The file must be readable by the user of the
  container. The key is on the same host as the data, so it protects a copy of the volume, not an attacker on the host; for
  that use a `transit` or a KMS seal (OpenBao documents them).
- Everything in `/etc/mkit/openbao` is read as configuration: do not leave copies of `openbao.hcl` there (two `seal` blocks
  are refused).

## What to know

- The value is an **environment variable** of the container: whoever can `inspect` the container or run `mkit exec` in the
  pod can read it. A file in a `tmpfs` would not change that for whoever has a shell in the pod.
- `mkit get` and the API show the reference, not the value.
- Any client of MKIt can write a reference to any vault MKIt has a token for. Limit what the token can read with its
  policy in the vault.

## See also

[Service definition](service.md) · [Server configuration](server-configuration.md)
