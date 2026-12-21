# frozen_string_literal: true

require 'spec_helper'
require 'yaml'

# The configuration the image starts with when nobody gives it one. The server ignores a client without an id, but the
# image should not start with a placeholder entry: the clients are given by whoever starts the container.
describe 'docker/mkit_config.yml' do
  let(:config) { YAML.load_file(File.expand_path('../docker/mkit_config.yml', __dir__)) }

  it 'has no client at all: the ones that may use it are given by whoever starts the container' do
    assert_equal [], config.dig('mkit', 'clients')
  end

  it 'has no client with an empty id' do
    ids = Array(config.dig('mkit', 'clients')).map { |client| client['id'] }

    assert ids.none? { |id| id.to_s.strip.empty? }, "the image should not have a client without an id: #{ids.inspect}"
  end
end

# mkitd warns about a configuration that other users can read (it may hold the ids of the clients)
describe 'docker/service/mkitd/run' do
  let(:script) { File.read(File.expand_path('../docker/service/mkitd/run', __dir__)) }

  it 'copies the configuration of the image readable only by its owner' do
    assert_match(%r{install -m 600 /opt/mkit/docker/mkit_config.yml /etc/mkit/mkit_config.yml}, script)
  end
end

# svscan does nothing with SIGTERM: without this, `podman stop` waits its timeout and kills the container
describe 'docker/entrypoint' do
  let(:path) { File.expand_path('../docker/entrypoint', __dir__) }
  let(:dockerfile) { File.read(File.expand_path('../Dockerfile', __dir__)) }

  it 'is the entrypoint of the image and is executable' do
    assert_match(%r{^ENTRYPOINT \["/opt/mkit/docker/entrypoint"\]$}, dockerfile)
    assert_match(/chmod \+x .*docker\/entrypoint/, dockerfile)
  end

  it 'stops the services when it is told to stop, and waits for them' do
    script = File.read(path)

    assert_match(/trap stop TERM INT/, script)
    assert_match(%r{svc -dx /service/\*}, script)
    assert_match(/svstat \/service\/\*/, script)
    assert_operator script.index('kill "$scan"'), :<, script.index('svc -dx'), 'svscan would start again what is stopped'
  end
end

# No syslog runs in the container: the traffic logs of HAProxy (`log /dev/log local0` in its default) would be lost.
# It logs to stdout, where `podman logs` shows them with the ones of mkitd.
describe 'docker/haproxy/0000_defaults.cfg' do
  let(:image_defaults) { File.read(File.expand_path('../docker/haproxy/0000_defaults.cfg', __dir__)) }
  let(:mkit_defaults) { File.read(File.expand_path('../lib/mkit/app/templates/haproxy/0000_defaults.cfg', __dir__)) }
  let(:run_script) { File.read(File.expand_path('../docker/service/mkitd/run', __dir__)) }

  it 'sends the logs of HAProxy to stdout' do
    assert_match(/^\s*log stdout format raw local0 info err$/, image_defaults)
    refute_match(%r{/dev/log}, image_defaults)
  end

  it 'is the default of MKIt, but for where it logs' do
    assert_equal mkit_defaults.sub(%r{log /dev/log local0 info err}, 'log stdout format raw local0 info err'), image_defaults
  end

  it 'is put in the configuration directory before mkitd starts, unless there is one' do
    install = run_script.index('docker/haproxy/0000_defaults.cfg /etc/haproxy/haproxy.d/0000_defaults.cfg')

    assert install, 'the run script does not install it'
    assert_operator install, :<, run_script.index('exec ./mkitd')
    assert_match(%r{grep -q 'defaults mkit-http' /etc/haproxy/haproxy.d/0000_defaults.cfg}, run_script)
  end
end

# daemontools keeps what each service prints in files (rotated, in a volume that outlives the container) and the output
# of the container keeps showing it, whole: the `e` action of multilog cuts a line at 200 bytes, so tee does the copy.
describe 'the logs of the services of the image' do
  def read(path)
    File.read(File.expand_path("../#{path}", __dir__))
  end

  %w[mkitd haproxy].each do |service|
    it "keeps the log of #{service} in /var/log/mkit/#{service}, 20 files of 100 kB, and in the output of the container" do
      script = read("docker/service/#{service}/log/run")

      assert_match(%r{LOGDIR=/var/log/mkit/#{service}$}, script)
      assert_match(%r{tee /dev/stderr \| setuidgid nobody multilog t s100000 n20 \$LOGDIR}, script)
    end
  end

  it 'makes the log scripts executable, and the directory of the logs a volume' do
    dockerfile = read('Dockerfile')

    assert_match(%r{chmod \+x .*/service/\*/log/run}, dockerfile)
    assert_match(%r{^VOLUME \[.*"/var/log/mkit"}, dockerfile)
  end

  it 'has the volume of the logs in the compose file' do
    compose = read('docker/compose.yml')

    assert_match(%r{- mkit-logs:/var/log/mkit}, compose)
    assert_match(/^  mkit-logs:$/, compose)
  end
end
