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
      timeout: 5                   # seconds of each request (default 5)
```

`address` and a token are required. A `token_file` is read each time, so the token can be renewed without a restart. A
vault can also be set with variables of the daemon: `MKIT_VAULT_MKIT_ADDRESS`, `MKIT_VAULT_MKIT_TOKEN`,
`MKIT_VAULT_MKIT_TOKEN_FILE`, `MKIT_VAULT_MKIT_KV_VERSION`, `MKIT_VAULT_MKIT_CA_FILE`, `MKIT_VAULT_MKIT_TIMEOUT` (the name of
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

## What to know

- The value is an **environment variable** of the container: whoever can `inspect` the container or run `mkit exec` in the
  pod can read it. A file in a `tmpfs` would not change that for whoever has a shell in the pod.
- `mkit get` and the API show the reference, not the value.
- Any client of MKIt can write a reference to any vault MKIt has a token for. Limit what the token can read with its
  policy in the vault.

## See also

[Service definition](service.md) · [Server configuration](server-configuration.md)
