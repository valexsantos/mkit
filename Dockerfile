# MKIt server: mkitd + HAProxy, supervised by daemontools (no systemd).
#
# Run it on the host network of a machine with a rootful container runtime: the daemon creates the `mkit0` interface and
# the services' addresses, and HAProxy binds them. See docs/container-image.md.
FROM docker.io/library/ruby:3.2-slim-bookworm

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      build-essential git libcap-dev libssl-dev libsqlite3-dev libyaml-dev iproute2 net-tools procps ca-certificates haproxy daemontools \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /opt/mkit
COPY . /opt/mkit
RUN bundle config set --local without 'development test' \
 && bundle install \
 && mkdir -p /etc/mkit /var/lib/mkit /var/log/mkit /etc/haproxy/haproxy.d /service \
 && cp -r docker/service/* /service/ \
 && chmod +x /service/*/run /service/*/log/run /opt/mkit/docker/entrypoint \
 && touch /service/haproxy/down

VOLUME ["/etc/mkit", "/var/lib/mkit", "/var/log/mkit", "/etc/haproxy/haproxy.d"]
EXPOSE 4567
# svscan keeps /service/mkitd and /service/haproxy running, and restarts them when they die; the entrypoint also stops
# them when the container is told to stop (svscan ignores SIGTERM)
ENTRYPOINT ["/opt/mkit/docker/entrypoint"]
