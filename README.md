# MKIt - Micro Kubernetes on Ruby

This is micro kubernetes(tm) on Ruby(tm), a simple tool to deploy containers to mimic a (very) minimalistic k8 cluster with a nice REST API.

MKIt removes the port conflicts of running containers locally: every service gets its own IP and DNS name, so you can run any services on their default ports without remapping anything by hand.

It contains an internal DNS and uses HAProxy as ingress for Pod access.
The database is a simple sqlite3 db and the server is a Sinatra based application.

A client is also included to access the API, e.g. `mkit ps`.

The daemon is responsible for HAProxy pods routing configuration. It also provides the cluster DNS and manages the internal host interface and the pod instances. 

## Requirements

* Ruby
* HAProxy
* Docker
* Linux (iproute2 package)

**Note:** in order to have **ssl support**, you must install `openssl-dev` package (e.g. `libssl-dev` on Ubuntu) prior to install MKIt gem, due to `eventmachine` gem native extensions.

## Install

This is a simple ruby gem, so to install execute:
```
# gem install mkit
```

## Configuration

### Server configuration

On startup, [the server configuration](config) will be created on `/etc/mkit`.

The server will available by default on `https://localhost:4567` but you can configure server startup parameters on `/etc/mkit/mkitd_config.sh`

Please check [systemd](samples/systemd) or [daemontools](samples/daemontools) directories for more details.

```
# /etc/mkit/mkitd_config.sh
#
# mkitd server options (for systemd unit | daemontools)
#
OPTIONS=""
# e.g. OPTIONS="-b 0.0.0.0"
```
HAProxy config directory and control commands are defined on [mkit_config.yml](config/mkit_config.yml)

```
# /etc/mkit/mkit_config.yml - mkit server configuration file. 
mkit:
  my_network:
    ip: 10.210.198.1
  haproxy:
    config_dir: /etc/haproxy/haproxy.d
    ctrl:
      start:   systemctl start   haproxy
      stop:    systemctl stop    haproxy
      reload:  systemctl reload  haproxy
      restart: systemctl restart haproxy
      status:  systemctl status  haproxy
  container:
    runtime: docker # container runtime - default: docker
    socket: /var/run/docker.sock # runtime API unix socket (default: the runtime's default socket)
  database:
    env: development
  clients:
    - id: client_1_id
    - id: client_2_id
    - ...
```

You must configure `haproxy` to use config directory. for example on Ubuntu:

```
# /etc/default/haproxy

# Defaults file for HAProxy
#
# This is sourced by both, the initscript and the systemd unit file, so do not
# treat it as a shell script fragment.

# Change the config file location if needed
CONFIG="/etc/haproxy/haproxy.d"

# Add extra flags here, see haproxy(1) for a few options
#EXTRAOPTS="-de -m 16"
```

#### Authorization

To access MKIt server API, you must add each client `id` to server configuration:

```
# /etc/mkit/mkit_config.yml - mkit server configuration file. 
mkit:
  my_network:
...
  clients:
    - id: client_1_id
    - id: client_2_id
    - ...
```

#### Variables of every pod

`mkit.pod.environment` has the variables that every pod gets, so they are not repeated in each service (for example
OpenTelemetry):

```
# /etc/mkit/mkit_config.yml
mkit:
  pod:
    environment:
      OTEL_EXPORTER_OTLP_ENDPOINT: http://otel-collector:4317
      OTEL_SERVICE_NAME: ${service.name}
      OTEL_RESOURCE_ATTRIBUTES: service.name=${service.name},service.version=${service.version},service.instance.id=${pod.name}
```

* The file is read when a container is created: no need to restart `mkitd`.
* A variable in the `environment` of the service wins over the one here.
* `${service.name}`, `${service.version}` and `${pod.name}` are replaced in these values (any other name is an error).
  The `environment` of a service is not expanded.
* The environment of a container is fixed when it is created, so a pod that is running keeps what it has (a restart does
  not change it). `mkit rollout <service>` replaces its pods by new ones, one at a time and without a cut.

### Client configuration

On `mkit` first call, default configuration will be copied to `$HOME/.mkit` with `local`default profile set.

You must call `mkit init` to initialize client configuration.

Client identification key (`my_id`) will be generated, printed out to console and saved to the client's configuration file.

You may edit the local configuration file to add more servers and change active profile with `$mkit profile set <profile_name>`, e.g. `$mkit profile set server_2`

```
# ~/.mkit/mkitc_config.yml
mkit:
  local: 
    server.uri: https://localhost:4567
  server_2:  # you can add more servers. change the client active profile with mkit profile command
    server.uri: https://192.168.29.232:4567
my_id: unique_id # this id is generated running mkit init
```

### Service

```
service:
  name: rabbitmq # unique. Available on internal DNS as 'rabbitmq'
  image: rabbitmq:3-management-alpine # image
  network: bridge # docker network - it will be created if it does not exists
  ingress:
    # ingress configuration
    # see https://docs.haproxy.org/3.1/configuration.html
    frontend: # frontend section
      - name: http-in-ssl # frontend name - must be unique
        options: # frontend global section options
          - option httpclose
          - option forwardfor
        bind:
          port: 443 # to define a range (e.g. 8000-8080), backend `port` must be blank
          ssl: true # ssl support - default is false
          mode: http # tcp|http
          cert: /etc/ssl/certs/server.crt # if empty uses mkit default crt file (mkit.pem)
          options: # frontend bind section options
            - accept-proxy
            - transparent
            - defer-accept
        default_backend: admin # backend to use - must point to a backend name
      - name: http-in
        bind:
          port: 80
          mode: http
        default_backend: admin
      - name: server-in
        bind:
          port: 5672
          mode: tcp
        default_backend: server
    backend: # backend section
      - name: admin # backend name - must be unique
        balance: round_robin # round_robin|least_conn - default is round_robin
        options: # backend global section options
          - option httpclose
          - option forwardfor
          - cookie JSESSIONID prefix
        bind:
          port: 15672 # if this backend is used by a frontend with a range port, this port must be blank
          mode: http
          options: # backend bind section options
            - cookie A
            - check
      - name: server
        balance: round_robin
        bind:
          port: 5672
          mode: tcp
  resources:
    min_replicas: 1 # default value. Pods will be available on internal DNS as '<service_name>.internal'
    max_replicas: 1 # default value
    limits:
      cpu: 250m # cpu limit - 1000m represents 1 cpu core. minimum 10m. default is empty
      memory: 250m # memory limit - default is empty
      memory_swap: 250m # memory + swap limit - default is empty
  volumes:
    - docker://mkit_rabbitmq_data:/var/lib/rabbitmq # a docker volume - it will be created if it does not exists
    - /var/log/rabbitmq/logs:/var/log/rabbitmq # a local volume
  environment:
    RABBITMQ_DEFAULT_USER: admin
    RABBITMQ_DEFAULT_PASS: admin
    RABBITMQ_DEFAULT_VHOST: mkit
```

## Running

The `mkitd server daemon` requires `root` user (due to `ip` and `haproxy`).
After installing the gem, server and client will be available on host.
```
# mkitd  --help
Usage: mkitd [options]
    -c config-dir                    set the config dir (default is /etc/mkit)
    -p port                          set the port (default is 4567)
    -b bind                          specify bind address (e.g. 0.0.0.0)
    -e env                           set the environment (default is development)
    -o addr                          alias for '-b' option
    --no-ssl                         disable ssl - use http for local server. (default is https)
    --ssl-key-file PATH              Path to private key (default mkit internal)
    --ssl-cert-file PATH             Path to certificate (default mkit internal)
```

There's also samples for [systemd](samples/systemd) and [daemontools](samples/daemontools) as well for some miscellaneous [spps](samples/apps).

### Accessing the API

A client is provided to interact with MKIt server.

Run `mkit help` for a list of current supported commands.

```
Usage: mkit <command> [options]

Micro k8s on Ruby - a simple tool to mimic a (very) minimalistic k8 cluster

Commands:

init         init mkit client
ps           show services status (alias for status)
status       show services status
start        start service
stop         stop service
restart      restart service
rollout      replace the pods of a service by new ones, one at a time, without a cut
create       create new service
update       update service
get          print service configuration
rm           remove service
migrate      migrate local service definition to the new schema version
exec         execute a command in a running pod
logs         view service logs
version      prints mkit client and server version
proxy        haproxy status and control
profile      mkit client configuration profile

Run ' mkit help <command>' for specific command information.
```

Example:

```
$ mkit ps
ID  NAME   ADDR           PORTS              STATUS   PODS
1   mongo  10.210.198.10  tcp/27017          RUNNING  1/1
      106e2b59cb11  RUNNING  ready  172.17.0.4  restarts=0  age=1h  up=1h
2   nexus  10.210.198.11  http/80,https/443  RUNNING  1/1
      68e239e5102a  RUNNING  ready  172.17.0.5  restarts=0  age=1h  up=1h
```
`PODS` is the number of ready pods over the total. Each service is followed by its pods: `age` is the time since the pod
was created, `up` the time since its container last started (`-` while it is not running). A pod that is waiting for a
restart or failed to be created shows it at the end of its line: `RESTARTING ... (restart in 12s)`,
`FAILED ... (<creation error>)`.

The service `mongo` is available on IP `10.210.198.10:27017`
The service `nexus` is available on IP `10.210.198.11:80` and on port `443` with ssl.

**Note:** Don't forget to call `mkit init` to initialize client configuration and to add the `client-id`
to the server authorized clients list.

## Web dashboard

`mkitd` serves a dashboard at `/ui/` (for example `https://<server>:4567/ui/`): the services with their pods and
phases (and start / stop / restart / roll out), the images, volumes and containers of the runtime and what they use, the cpu and
memory of the server, and the health of the daemon loops. It is read from the JSON API (`/api/v1`, see
[docs/api.md](docs/api.md)).

Images and volumes can be removed one by one or pruned ("Prune unused" lists what goes and asks first). The runtime
only knows containers, so the prune of mkit only takes what no container and no service of mkit needs: the volume of a
service is never removed, even a stopped one, and the image of a stopped service only by hand, after a confirmation.

The page asks for a client key once (the client id that `mkit init` made, the same one the
CLI uses) and keeps it in the browser; the page itself loads without it, the data does not.

## Development

* build the gem
  * `rake package`
* console
  * `rake console`
* tests
  * `make test`: the specs (fast, no Docker)
  * `make integration`: the Docker runtime against a real daemon (`docker:dind`, isolated from the host's)
  * `MKIT_SSH=user@host make system-test`: a real `mkitd` with its HAProxy and Docker, with requests going through
    the proxy while pods are replaced, stopped and updated (see [integration/system](integration/system/README.md))

# Contributing
 * Fork it
 * Create your feature branch (git checkout -b my-new-feature)
 * Commit your changes (git commit -am 'Add some feature')
 * Push to the branch (git push origin my-new-feature)
 * Create new Pull Request

# Thanks

For my kids. :) 
