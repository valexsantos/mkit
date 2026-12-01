# Pod environment, and `mkit rollout`

## Intent
The operator wants variables in every pod without writing them in every service: the first use is OpenTelemetry
(`OTEL_EXPORTER_OTLP_ENDPOINT`, `OTEL_RESOURCE_ATTRIBUTES` with the name of the service and of the pod).
When the values change, the operator wants the pods to pick them up without editing every service: `mkit rollout`.

## Decisions (agreed with the user)
* **Where:** `mkit.pod.environment` in `mkit_config.yml`, next to `drain_seconds` and `termination_grace_seconds`
  (the other global values of a pod). No new file, and no `mkit:` section for the daemon itself (it has its own config).
* **Read when a container is created**, like `clients` is read on each request: no mkitd restart.
* **The service wins:** a key in the `environment` of the service replaces the global one, silently (the k8s `env` over
  `envFrom` rule, and what the OpenTelemetry operator does).
* **Expansion** in the values of the global section only: `${service.name}`, `${service.version}`, `${pod.name}`.
  An unknown name is an error. The `environment` of a service is never expanded (its values may have a `$`).
* **Values are text:** a number or boolean of the yaml becomes its string.
* **Container env is fixed when the container is created**: a restart does not change it, and no image rebuild is needed.
  Changed values reach a pod when it is recreated, which is what a rollout does.
* **`mkit rollout <service>`:** replaces every pod with a new one, one at a time and without a cut (the rollout of an
  update, drain included), without changing the definition. The service gets a new version; its pods are then older.
  It is a job (`rollout_service`), so it runs in turn with the other operations of the service. No automatic rollout when
  the file changes: one line would restart every service.

## Not goals
Per-service expansion, `$${` escape, a variable that a service cannot override, an API/dashboard button (the REST
endpoint is there; the dashboard can come later).

## Approaches considered
1. A new `global_values.yml` file (the user's first idea): needs a loader, a copy at install and its own validation, for
   the same effect. Only worth it if it is managed apart; not the case.
2. **`mkit.pod.environment` (chosen):** the section already holds the global values of a pod and its rule.
3. Rollout by editing every service: what the operator wants to avoid.
